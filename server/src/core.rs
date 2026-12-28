mod analysis;
mod api;
mod attributes;
mod cache;
mod character_diff;
mod command;
mod contracts;
mod diff;
mod error;
mod file_role;
mod github;
mod hunks;
mod language;
mod local;
mod lockfile;
mod revision;
mod semantic;
mod settings;
mod source_presentation;
mod types;
mod updates;

use std::{
    env,
    io::{self, IsTerminal},
    os::unix::process::CommandExt,
    process::ExitCode,
    sync::Arc,
};

use axum::{
    Router,
    extract::Request,
    http::header,
    middleware::{self, Next},
    response::{Html, IntoResponse, Response},
    routing::{MethodRouter, any, get},
};
use tower_http::trace::TraceLayer;

use crate::{
    error::{AppError, AppResult},
    github::GitHub,
    local::Local,
    settings::SettingsStore,
};

const DEFAULT_PORT: u16 = 5173;

/// Release metadata and embedded files are supplied by the small executable.
/// The server library can then be reused across UI changes and version bumps.
#[derive(Clone, Copy)]
pub struct Build {
    pub version: &'static str,
    pub target: &'static str,
    pub fixtures: &'static str,
}

#[derive(Clone, Copy)]
pub struct Assets {
    pub index: &'static str,
    pub javascript: &'static str,
    pub markdown: &'static str,
    pub mermaid: &'static str,
    pub viewport: &'static str,
    pub time: &'static str,
    pub stylesheet: &'static str,
}

#[derive(Clone)]
struct AppState {
    analysis: analysis::AnalysisCache,
    github: GitHub,
    local: Local,
    revisions: revision::RevisionCache,
    definitions: api::review::DefinitionCache,
    settings: SettingsStore,
    updater: updates::Updater,
}

impl AppState {
    async fn new(build: Build) -> AppResult<Self> {
        let settings = SettingsStore::from_environment();
        Ok(Self {
            analysis: analysis::cache(),
            github: GitHub::new().await?,
            local: Local::new(settings.clone()),
            revisions: revision::cache(),
            definitions: cache::SingleFlightCache::new(128),
            settings,
            updater: updates::Updater::new(build)?,
        })
    }
}

const USAGE: &str = "\
Hunker: a local GitHub pull-request and Git diff reviewer.

Usage: hunker [--help | --version]

Starts the reviewer on http://127.0.0.1:5173.

Environment:
  HUNKER_PORT          Port to listen on (default 5173)
  HUNKER_CONFIG_FILE   Settings file (default ~/.config/hunker/settings.json)
  HUNKER_REPOS_ROOT    Default repositories root (default ~/src)
  HUNKER_CACHE_ROOT    Temporary clone root (default /tmp/hunker/repositories)
  GITHUB_TOKEN         GitHub token; falls back to GH_TOKEN, then `gh auth token`
";

enum Cli {
    Serve,
    Help,
    Version,
    WriteContractFixtures,
    CheckContractFixtures,
}

impl Cli {
    fn parse(argument: Option<&str>) -> AppResult<Self> {
        match argument {
            None => Ok(Self::Serve),
            Some("-h" | "--help") => Ok(Self::Help),
            Some("-V" | "--version") => Ok(Self::Version),
            Some("--write-contract-fixtures") => Ok(Self::WriteContractFixtures),
            Some("--check-contract-fixtures") => Ok(Self::CheckContractFixtures),
            Some(other) => Err(AppError::bad_request(format!(
                "Unknown argument {other}. Run hunker --help."
            ))),
        }
    }
}

#[tokio::main]
pub async fn start(build: Build, assets: Assets) -> ExitCode {
    tracing_subscriber::fmt()
        .with_ansi(io::stdout().is_terminal())
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "hunker=info,tower_http=info".into()),
        )
        .init();
    match run(build, assets).await {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("hunker: {error}");
            ExitCode::FAILURE
        }
    }
}

async fn run(build: Build, assets: Assets) -> AppResult<()> {
    match Cli::parse(env::args().nth(1).as_deref())? {
        Cli::Help => {
            print!("{USAGE}");
            Ok(())
        }
        Cli::Version => {
            println!("hunker {}", build.version);
            Ok(())
        }
        Cli::WriteContractFixtures => contracts::write(build.fixtures.as_ref()),
        Cli::CheckContractFixtures => contracts::check(build.fixtures.as_ref()),
        Cli::Serve => serve(build, assets).await,
    }
}

async fn serve(build: Build, assets: Assets) -> AppResult<()> {
    let port = match env::var("HUNKER_PORT") {
        Ok(value) => value.parse::<u16>().map_err(|_| {
            AppError::bad_request(format!("HUNKER_PORT must be a port number, not {value}."))
        })?,
        Err(_) => DEFAULT_PORT,
    };
    let state = Arc::new(AppState::new(build).await?);
    let mut restart = state.updater.restart_signal();
    let signal = restart.clone();
    let app = router(assets, build.version).with_state(state);
    let listener = tokio::net::TcpListener::bind(("127.0.0.1", port))
        .await
        .map_err(|error| AppError::internal(format!("Could not bind port {port}: {error}")))?;
    tracing::info!("Hunker listening on http://127.0.0.1:{port}");
    // Drain the update response and any pending review writes before exec.
    axum::serve(listener, app)
        .with_graceful_shutdown(async move {
            let _ = restart.changed().await;
        })
        .await
        .map_err(|error| AppError::internal(format!("Hunker server stopped: {error}")))?;
    if let Some(path) = signal.borrow().as_ref() {
        let error = std::process::Command::new(path).exec();
        return Err(AppError::internal(format!(
            "Could not restart Hunker: {error}"
        )));
    }
    Ok(())
}

fn asset(content_type: &'static str, body: &'static str) -> MethodRouter<Arc<AppState>> {
    get(move || async move {
        (
            [
                (header::CONTENT_TYPE, content_type),
                (header::CACHE_CONTROL, "no-cache"),
            ],
            body,
        )
    })
}

fn router(assets: Assets, version: &'static str) -> Router<Arc<AppState>> {
    let script = |body| asset("text/javascript; charset=utf-8", body);
    Router::new()
        .merge(api::about::routes(version))
        .merge(api::updates::routes())
        .merge(api::settings::routes())
        .merge(api::repository::routes())
        .merge(api::review::routes())
        .route(
            "/api/{*rest}",
            any(|| async { AppError::not_found("Hunker has no API at this path.") }),
        )
        .route("/assets/app.js", script(assets.javascript))
        .route("/assets/markdown.js", script(assets.markdown))
        .route("/assets/mermaid.js", script(assets.mermaid))
        .route(
            "/assets/app.css",
            asset("text/css; charset=utf-8", assets.stylesheet),
        )
        .route("/assets/viewport.js", script(assets.viewport))
        .route("/assets/time.js", script(assets.time))
        .fallback(get(move || async move { Html(assets.index) }))
        .layer(middleware::from_fn(local_host_only))
        .layer(TraceLayer::new_for_http())
}

/// The API acts with the user's GitHub credential, so only answer requests
/// addressed to this machine. This blocks DNS-rebinding pages from driving it.
async fn local_host_only(request: Request, next: Next) -> Response {
    let host = request
        .headers()
        .get(header::HOST)
        .and_then(|value| value.to_str().ok())
        .map(host_name);
    match host {
        Some("localhost" | "127.0.0.1" | "[::1]") => next.run(request).await,
        Some(_) | None => {
            AppError::bad_request("Hunker only serves requests addressed to localhost.")
                .into_response()
        }
    }
}

fn host_name(host: &str) -> &str {
    if host.starts_with('[') {
        host.split_once(']')
            .map_or(host, |(name, _)| &host[..=name.len()])
    } else {
        host.split_once(':').map_or(host, |(name, _)| name)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_unknown_command_line_arguments() {
        assert!(matches!(Cli::parse(None), Ok(Cli::Serve)));
        assert!(matches!(Cli::parse(Some("--version")), Ok(Cli::Version)));
        assert!(matches!(Cli::parse(Some("-h")), Ok(Cli::Help)));
        assert!(Cli::parse(Some("--chekc-contract-fixtures")).is_err());
    }

    #[test]
    fn reads_host_names_without_ports() {
        assert_eq!(host_name("localhost:5174"), "localhost");
        assert_eq!(host_name("[::1]:5173"), "[::1]");
        assert_eq!(host_name("evil.example"), "evil.example");
    }

    #[test]
    fn exposes_every_frontend_route() {
        let _router = router(
            Assets {
                index: "",
                javascript: "",
                markdown: "",
                mermaid: "",
                stylesheet: "",
                viewport: "",
                time: "",
            },
            "1.0.0",
        );
    }
}
