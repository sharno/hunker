//! Only the public Hunker release feed chooses a download. The browser
//! supplies the expected version to prevent installing a different release.
use std::{
    env, fs,
    io::{self, Write},
    os::unix::fs::PermissionsExt,
    path::{Path, PathBuf},
    sync::Arc,
    time::{Duration, Instant},
};

use flate2::read::GzDecoder;
use semver::Version;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tokio::{
    process::Command,
    sync::{Mutex, watch},
};

use crate::{
    Build,
    error::{AppError, AppResult},
};

#[derive(Deserialize)]
struct Release {
    tag_name: String,
    assets: Vec<Asset>,
}

#[derive(Deserialize)]
struct Asset {
    name: String,
    digest: Option<String>,
}

#[derive(Serialize, Clone, Debug, PartialEq, Eq)]
#[serde(tag = "status", rename_all = "camelCase")]
pub enum Report {
    Current {
        current: &'static str,
    },
    Available {
        current: &'static str,
        latest: Version,
        method: Method,
    },
    Restarting {
        latest: Version,
    },
}

#[derive(Serialize, Clone, Copy, Debug, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum Method {
    Binary,
    Homebrew,
    Manual,
}

enum Installation {
    Binary(PathBuf),
    Homebrew(PathBuf),
    Manual,
}

impl Installation {
    fn detect(exe: &Path, target: &str) -> Self {
        if let Some(prefix) = exe.ancestors().nth(5)
            && exe.starts_with(prefix.join("Cellar/hunker"))
        {
            return Self::Homebrew(prefix.to_owned());
        }
        // Never replace Cargo's build outputs, even when run with --release.
        if exe.file_name().is_some_and(|name| name == "hunker")
            && !exe.ancestors().any(|dir| dir.ends_with("target"))
            && matches!(
                target,
                "aarch64-apple-darwin"
                    | "x86_64-apple-darwin"
                    | "aarch64-unknown-linux-gnu"
                    | "x86_64-unknown-linux-gnu"
            )
        {
            Self::Binary(exe.to_owned())
        } else {
            Self::Manual
        }
    }

    fn method(&self) -> Method {
        match self {
            Self::Binary(_) => Method::Binary,
            Self::Homebrew(_) => Method::Homebrew,
            Self::Manual => Method::Manual,
        }
    }
}

#[derive(Clone)]
pub struct Updater {
    build: Build,
    client: reqwest::Client,
    installation: Arc<Installation>,
    cache: Arc<Mutex<Option<(Instant, Report)>>>,
    restart: watch::Sender<Option<PathBuf>>,
}

impl Updater {
    pub fn new(build: Build) -> AppResult<Self> {
        let client = reqwest::Client::builder()
            .user_agent(format!("hunker/{}", build.version))
            .https_only(true)
            .timeout(Duration::from_secs(120))
            .build()
            .map_err(upstream)?;
        // Resolve opt/bin symlinks before deciding who owns the executable.
        let exe = env::current_exe()
            .and_then(fs::canonicalize)
            .map_err(local)?;
        Ok(Self {
            build,
            client,
            installation: Arc::new(Installation::detect(&exe, build.target)),
            cache: Arc::default(),
            restart: watch::Sender::new(None),
        })
    }

    pub fn restart_signal(&self) -> watch::Receiver<Option<PathBuf>> {
        self.restart.subscribe()
    }

    async fn release(&self) -> AppResult<Release> {
        self.client
            .get("https://api.github.com/repos/sharno/hunker/releases/latest")
            .timeout(Duration::from_secs(12))
            .send()
            .await
            .map_err(upstream)?
            .error_for_status()
            .map_err(upstream)?
            .json()
            .await
            .map_err(upstream)
    }

    pub async fn check(&self, refresh: bool) -> AppResult<Report> {
        let mut cache = self.cache.lock().await;
        if let Some((when, report)) = &*cache
            && (!refresh && when.elapsed() < Duration::from_secs(3600)
                || matches!(report, Report::Restarting { .. }))
        {
            return Ok(report.clone());
        }
        let report = report(
            self.build.version,
            &self.release().await?.tag_name,
            self.installation.method(),
        )?;
        *cache = Some((Instant::now(), report.clone()));
        Ok(report)
    }

    pub async fn install(&self, expected: Version) -> AppResult<Report> {
        let mut cache = self
            .cache
            .try_lock()
            .map_err(|_| AppError::conflict("An update is already in progress."))?;
        if self.restart.borrow().is_some() {
            return Err(AppError::conflict("Hunker is restarting."));
        }
        let release = self.release().await?;
        let Report::Available { latest, .. } = report(
            self.build.version,
            &release.tag_name,
            self.installation.method(),
        )?
        else {
            return Err(stale());
        };
        if latest != expected {
            return Err(stale());
        }
        let executable = match self.installation.as_ref() {
            Installation::Manual => {
                return Err(AppError::conflict(
                    "Update this development build from source.",
                ));
            }
            Installation::Homebrew(prefix) => {
                let status = Command::new(prefix.join("bin/brew"))
                    // A just-published release can be newer than the tap's
                    // normal auto-update interval.
                    .env("HOMEBREW_AUTO_UPDATE_SECS", "0")
                    .args(["upgrade", "sharno/tap/hunker"])
                    .status()
                    .await
                    .map_err(local)?;
                if !status.success() {
                    return Err(AppError::conflict(
                        "Homebrew could not upgrade Hunker. Check the tap and try again.",
                    ));
                }
                let path = prefix.join("opt/hunker/bin/hunker");
                verify_version(&path, &latest).await?;
                path
            }
            Installation::Binary(path) => {
                let name = format!("hunker-v{latest}-{}.tar.gz", self.build.target);
                let digest = release
                    .assets
                    .iter()
                    .find(|asset| asset.name == name)
                    .and_then(|asset| asset.digest.as_deref())
                    .ok_or_else(|| {
                        AppError::upstream(
                            "The verified archive for this platform is not available yet.",
                        )
                    })?;
                let bytes = self
                    .client
                    .get(format!(
                        "https://github.com/sharno/hunker/releases/download/v{latest}/{name}"
                    ))
                    .send()
                    .await
                    .map_err(upstream)?
                    .error_for_status()
                    .map_err(upstream)?
                    .bytes()
                    .await
                    .map_err(upstream)?;
                let staged = stage(path, &bytes, digest)?;
                verify_version(&staged, &latest).await?;
                staged.persist(path).map_err(|error| local(error.error))?;
                path.clone()
            }
        };
        let result = Report::Restarting { latest };
        *cache = Some((Instant::now(), result.clone()));
        self.restart.send_replace(Some(executable));
        Ok(result)
    }
}

fn report(current: &'static str, tag: &str, method: Method) -> AppResult<Report> {
    let latest = tag
        .strip_prefix('v')
        .and_then(|value| Version::parse(value).ok())
        .filter(|version| version.pre.is_empty() && version.build.is_empty())
        .ok_or_else(|| AppError::upstream("Invalid Hunker release version."))?;
    if latest
        > Version::parse(current)
            .map_err(|_| AppError::internal("Invalid Hunker build version."))?
    {
        Ok(Report::Available {
            current,
            latest,
            method,
        })
    } else {
        Ok(Report::Current { current })
    }
}

fn stage(path: &Path, bytes: &[u8], digest: &str) -> AppResult<tempfile::TempPath> {
    if format!("sha256:{:x}", Sha256::digest(bytes)) != digest {
        return Err(AppError::upstream(
            "The update checksum did not match. Nothing was installed.",
        ));
    }
    // Copy only the regular executable into a sibling for an atomic rename.
    // Never unpack archive paths or permissions into the installation.
    let mut archive = tar::Archive::new(GzDecoder::new(bytes));
    for entry in archive.entries().map_err(local)? {
        let mut entry = entry.map_err(local)?;
        if entry.header().entry_type().is_file()
            && entry.path().map_err(local)?.as_ref() == Path::new("hunker")
        {
            let mut file =
                tempfile::NamedTempFile::new_in(path.parent().ok_or_else(stale)?).map_err(local)?;
            io::copy(&mut entry, &mut file).map_err(local)?;
            file.flush().map_err(local)?;
            file.as_file()
                .set_permissions(fs::Permissions::from_mode(0o755))
                .map_err(local)?;
            file.as_file().sync_all().map_err(local)?;
            return Ok(file.into_temp_path());
        }
    }
    Err(AppError::upstream("The release archive is missing Hunker."))
}

async fn verify_version(path: &Path, version: &Version) -> AppResult<()> {
    let output = Command::new(path)
        .arg("--version")
        .output()
        .await
        .map_err(local)?;
    if output.status.success() && output.stdout == format!("hunker {version}\n").as_bytes() {
        Ok(())
    } else {
        Err(AppError::conflict(
            "The installed version could not be verified. Check for updates again.",
        ))
    }
}

fn upstream(error: reqwest::Error) -> AppError {
    AppError::upstream(format!(
        "Could not fetch the Hunker release: {}",
        error.without_url()
    ))
}

fn local(error: impl std::fmt::Display) -> AppError {
    AppError::internal(format!("Could not install Hunker: {error}"))
}

fn stale() -> AppError {
    AppError::conflict("The release changed. Check for updates again.")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stable_upgrades_only() {
        for tag in ["v0.0.1", "v1.0.0"] {
            assert!(matches!(
                report("1.0.0", tag, Method::Binary),
                Ok(Report::Current { .. })
            ));
        }
        assert!(matches!(
            report("1.0.0", "v100.0.0", Method::Binary),
            Ok(Report::Available { .. })
        ));
        for tag in ["v1.0.0-rc", "v9.9.9/extra", "latest"] {
            assert!(report("1.0.0", tag, Method::Binary).is_err());
        }
    }

    #[test]
    fn installation_methods() {
        for (path, method) in [
            (
                "/opt/homebrew/Cellar/hunker/1.2.3/bin/hunker",
                Method::Homebrew,
            ),
            ("/Users/me/.local/bin/hunker", Method::Binary),
            ("/src/hunker/target/release/hunker", Method::Manual),
        ] {
            assert_eq!(
                Installation::detect(Path::new(path), "aarch64-apple-darwin").method(),
                method
            );
        }
    }

    #[test]
    fn stages_only_a_verified_binary() {
        use flate2::{Compression, write::GzEncoder};
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("hunker");
        fs::write(&path, "old").unwrap();
        let mut archive = tar::Builder::new(GzEncoder::new(Vec::new(), Compression::fast()));
        for name in ["extension/file", "hunker"] {
            let mut header = tar::Header::new_gnu();
            header.set_size(3);
            header.set_cksum();
            archive.append_data(&mut header, name, &b"new"[..]).unwrap();
        }
        let bytes = archive.into_inner().unwrap().finish().unwrap();
        assert!(stage(&path, &bytes, "bad").is_err());
        let staged = stage(
            &path,
            &bytes,
            &format!("sha256:{:x}", Sha256::digest(&bytes)),
        )
        .unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"old");
        assert!(!dir.path().join("extension").exists());
        staged.persist(&path).unwrap();
        assert_eq!(fs::read(&path).unwrap(), b"new");
    }
}
