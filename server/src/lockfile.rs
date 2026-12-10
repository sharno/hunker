//! Dependency changes read from both sides of a lockfile. A reviewer needs
//! "serde 1.0.200 → 1.0.210", not thousands of hash lines.

use std::{
    collections::{BTreeMap, BTreeSet},
    sync::LazyLock,
};

use regex::Regex;
use serde::{Deserialize, Serialize};

/// Package name to every version the lockfile pins for it.
type Pins = BTreeMap<String, BTreeSet<String>>;

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "_tag")]
pub enum DependencyChange {
    Added {
        name: String,
        versions: Vec<String>,
    },
    Removed {
        name: String,
        versions: Vec<String>,
    },
    /// Versions only the old side pins, and versions only the new side pins.
    /// One list is empty when a package gained or lost an extra version.
    Updated {
        name: String,
        from: Vec<String>,
        to: Vec<String>,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Format {
    /// `[[package]]` tables with `name` and `version` keys: Cargo, uv, Poetry.
    PackageTables,
    Bun,
    Npm,
    Pnpm,
    Yarn,
    GoSum,
}

const FORMATS: &[(&str, Format)] = &[
    ("cargo.lock", Format::PackageTables),
    ("uv.lock", Format::PackageTables),
    ("poetry.lock", Format::PackageTables),
    ("bun.lock", Format::Bun),
    ("package-lock.json", Format::Npm),
    ("npm-shrinkwrap.json", Format::Npm),
    ("pnpm-lock.yaml", Format::Pnpm),
    ("yarn.lock", Format::Yarn),
    ("go.sum", Format::GoSum),
];

impl Format {
    fn for_path(path: &str) -> Option<Self> {
        let name = path.rsplit('/').next().unwrap_or(path).to_ascii_lowercase();
        FORMATS
            .iter()
            .find(|(file, _)| *file == name)
            .map(|(_, format)| *format)
    }

    /// `None` when the text is not in this format.
    fn pins(self, text: &str) -> Option<Pins> {
        match self {
            Self::PackageTables => Some(package_tables(text)),
            Self::Bun => Some(by_pattern(text, &BUN_ENTRY)),
            Self::Npm => npm(text),
            Self::Pnpm => Some(pnpm(text)),
            Self::Yarn => Some(yarn(text)),
            Self::GoSum => Some(go_sum(text)),
        }
    }
}

/// The dependency changes between two sides of a lockfile, or `None` when
/// Hunker cannot read this lockfile format.
pub fn changes(path: &str, old_text: &str, new_text: &str) -> Option<Vec<DependencyChange>> {
    let format = Format::for_path(path)?;
    let old = format.pins(old_text)?;
    let new = format.pins(new_text)?;
    let empty = BTreeSet::new();
    let names = old.keys().chain(new.keys()).collect::<BTreeSet<_>>();
    Some(
        names
            .into_iter()
            .filter_map(|name| {
                let before = old.get(name).unwrap_or(&empty);
                let after = new.get(name).unwrap_or(&empty);
                let listed = |versions: &BTreeSet<String>| versions.iter().cloned().collect();
                match (before.is_empty(), after.is_empty()) {
                    _ if before == after => None,
                    (true, _) => Some(DependencyChange::Added {
                        name: name.clone(),
                        versions: listed(after),
                    }),
                    (_, true) => Some(DependencyChange::Removed {
                        name: name.clone(),
                        versions: listed(before),
                    }),
                    (false, false) => Some(DependencyChange::Updated {
                        name: name.clone(),
                        from: before.difference(after).cloned().collect(),
                        to: after.difference(before).cloned().collect(),
                    }),
                }
            })
            .collect(),
    )
}

fn pin(mut pins: Pins, name: &str, version: &str) -> Pins {
    pins.entry(name.to_owned())
        .or_default()
        .insert(version.to_owned());
    pins
}

fn by_pattern(text: &str, pattern: &Regex) -> Pins {
    pattern
        .captures_iter(text)
        .fold(Pins::new(), |pins, captures| {
            pin(pins, &captures[1], &captures[2])
        })
}

static TABLE_KEY: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"^(name|version)\s*=\s*"([^"]*)""#).expect("table key expression is valid")
});

fn package_tables(text: &str) -> Pins {
    #[derive(Default)]
    struct Table {
        name: Option<String>,
        version: Option<String>,
    }
    fn flush(pins: Pins, table: Option<Table>) -> Pins {
        match table {
            Some(Table {
                name: Some(name),
                version,
            }) => pin(pins, &name, version.as_deref().unwrap_or("")),
            Some(Table { name: None, .. }) | None => pins,
        }
    }
    let (pins, last) = text
        .lines()
        .fold((Pins::new(), None::<Table>), |(pins, table), line| {
            let line = line.trim();
            if line == "[[package]]" {
                return (flush(pins, table), Some(Table::default()));
            }
            if line.starts_with('[') {
                return (flush(pins, table), None);
            }
            let table = table.map(|mut table| {
                if let Some(captures) = TABLE_KEY.captures(line) {
                    let value = Some(captures[2].to_owned());
                    match &captures[1] {
                        "name" => table.name = value,
                        _ => table.version = value,
                    }
                }
                table
            });
            (pins, table)
        });
    flush(pins, last)
}

/// `"key": ["name@version", …` entries of `bun.lock`'s `packages` object.
static BUN_ENTRY: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"(?m)^\s*"[^"]+":\s*\[\s*"((?:@[^@"/]+/)?[^@"]+)@([^"]*)""#)
        .expect("bun entry expression is valid")
});

#[derive(Deserialize)]
struct NpmLock {
    packages: BTreeMap<String, NpmPackage>,
}

#[derive(Deserialize)]
struct NpmPackage {
    version: Option<String>,
}

fn npm(text: &str) -> Option<Pins> {
    let lock = serde_json::from_str::<NpmLock>(text).ok()?;
    Some(
        lock.packages
            .into_iter()
            .filter_map(|(key, package)| {
                let (_, name) = key.rsplit_once("node_modules/")?;
                Some((name.to_owned(), package.version?))
            })
            .fold(Pins::new(), |pins, (name, version)| {
                pin(pins, &name, &version)
            }),
    )
}

/// `  name@version:` keys, optionally quoted or `/`-prefixed (lockfile v6),
/// in the top-level `packages:` section only.
static PNPM_ENTRY: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^  '?/?((?:@[^@/'\s]+/)?[^@'\s/]+)@([^:'(\s]+)")
        .expect("pnpm entry expression is valid")
});

fn pnpm(text: &str) -> Pins {
    text.lines()
        .scan(false, |in_packages, line| {
            if !line.starts_with(' ') && !line.is_empty() {
                *in_packages = line.trim_end() == "packages:";
            }
            Some((*in_packages).then_some(line))
        })
        .flatten()
        .filter_map(|line| PNPM_ENTRY.captures(line))
        .fold(Pins::new(), |pins, captures| {
            pin(pins, &captures[1], &captures[2])
        })
}

/// A spec such as `"@scope/name@^1.0.0"` or `name@npm:1.2.3` names the
/// package before its last `@`.
fn yarn_name(spec: &str) -> Option<&str> {
    let spec = spec.trim().trim_matches('"');
    let at = spec.get(1..)?.rfind('@')? + 1;
    spec.get(..at)
}

static YARN_VERSION: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"^  version:? "?([^"\s]+)"?"#).expect("yarn version expression is valid")
});

fn yarn(text: &str) -> Pins {
    let (pins, _) = text
        .lines()
        .fold((Pins::new(), None::<String>), |(pins, current), line| {
            if !line.starts_with(' ') && line.trim_end().ends_with(':') && !line.starts_with('#') {
                let name = line
                    .trim_end()
                    .trim_end_matches(':')
                    .split(", ")
                    .next()
                    .and_then(yarn_name)
                    .map(str::to_owned);
                return (pins, name);
            }
            match (&current, YARN_VERSION.captures(line)) {
                (Some(name), Some(captures)) => (pin(pins, name, &captures[1]), current),
                _ => (pins, current),
            }
        });
    pins
}

fn go_sum(text: &str) -> Pins {
    text.lines()
        .filter_map(|line| {
            let mut fields = line.split_whitespace();
            let module = fields.next()?;
            let version = fields.next()?.trim_end_matches("/go.mod");
            Some((module, version))
        })
        .fold(Pins::new(), |pins, (module, version)| {
            pin(pins, module, version)
        })
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    fn names(changes: &[DependencyChange]) -> Vec<String> {
        changes
            .iter()
            .map(|change| match change {
                DependencyChange::Added { name, versions } => {
                    format!("+{name} {}", versions.join(","))
                }
                DependencyChange::Removed { name, versions } => {
                    format!("-{name} {}", versions.join(","))
                }
                DependencyChange::Updated { name, from, to } => {
                    format!("~{name} {}→{}", from.join(","), to.join(","))
                }
            })
            .collect()
    }

    #[test]
    fn diffs_cargo_lock_packages() {
        let old = "version = 4\n\n[[package]]\nname = \"serde\"\nversion = \"1.0.200\"\n\n[[package]]\nname = \"old\"\nversion = \"0.1.0\"\n\n[[package]]\nname = \"syn\"\nversion = \"1.0.0\"\ndependencies = [\n \"quote\",\n]\n";
        let new = "version = 4\n\n[[package]]\nname = \"serde\"\nversion = \"1.0.210\"\n\n[[package]]\nname = \"syn\"\nversion = \"1.0.0\"\n\n[[package]]\nname = \"syn\"\nversion = \"2.0.0\"\n\n[[package]]\nname = \"tokio-util\"\nversion = \"0.7.0\"\n";
        assert_eq!(
            names(&changes("Cargo.lock", old, new).unwrap()),
            vec![
                "-old 0.1.0",
                "~serde 1.0.200→1.0.210",
                "~syn →2.0.0",
                "+tokio-util 0.7.0"
            ]
        );
    }

    #[test]
    fn diffs_javascript_lockfiles() {
        let bun_old = "{\n  \"packages\": {\n    \"react\": [\"react@18.2.0\", \"\", {}, \"sha512-a\"],\n    \"@types/node\": [\"@types/node@22.0.0\", \"\", {}, \"sha512-b\"],\n  }\n}\n";
        let bun_new = "{\n  \"packages\": {\n    \"react\": [\"react@19.0.0\", \"\", {}, \"sha512-c\"],\n    \"@types/node\": [\"@types/node@22.0.0\", \"\", {}, \"sha512-b\"],\n  }\n}\n";
        assert_eq!(
            names(&changes("web/bun.lock", bun_old, bun_new).unwrap()),
            vec!["~react 18.2.0→19.0.0"]
        );
        let npm_old = r#"{"packages":{"":{"name":"app"},"node_modules/a":{"version":"1.0.0"},"node_modules/a/node_modules/@s/b":{"version":"2.0.0"}}}"#;
        let npm_new = r#"{"packages":{"":{"name":"app"},"node_modules/a":{"version":"1.1.0"}}}"#;
        assert_eq!(
            names(&changes("package-lock.json", npm_old, npm_new).unwrap()),
            vec!["-@s/b 2.0.0", "~a 1.0.0→1.1.0"]
        );
        assert!(changes("package-lock.json", "not json", npm_new).is_none());
        let pnpm_old = "lockfileVersion: '9.0'\n\npackages:\n\n  '@babel/core@7.24.0':\n    resolution: {integrity: x}\n\n  left-pad@1.0.0:\n    resolution: {integrity: y}\n\nsnapshots:\n\n  ignored@9.9.9:\n    dependencies: {}\n";
        let pnpm_new = "lockfileVersion: '9.0'\n\npackages:\n\n  '@babel/core@7.25.0':\n    resolution: {integrity: x}\n";
        assert_eq!(
            names(&changes("pnpm-lock.yaml", pnpm_old, pnpm_new).unwrap()),
            vec!["~@babel/core 7.24.0→7.25.0", "-left-pad 1.0.0"]
        );
        let yarn_old = "# yarn lockfile v1\n\n\"@scope/a@^1.0.0\", \"@scope/a@^1.1.0\":\n  version \"1.1.0\"\n  resolved \"x\"\n\nb@npm:^2.0.0:\n  version: 2.0.0\n";
        let yarn_new = "# yarn lockfile v1\n\n\"@scope/a@^1.0.0\":\n  version \"1.2.0\"\n";
        assert_eq!(
            names(&changes("yarn.lock", yarn_old, yarn_new).unwrap()),
            vec!["~@scope/a 1.1.0→1.2.0", "-b 2.0.0"]
        );
    }

    #[test]
    fn diffs_go_sum_and_ignores_other_files() {
        let old = "golang.org/x/net v0.1.0 h1:a=\ngolang.org/x/net v0.1.0/go.mod h1:b=\n";
        let new = "golang.org/x/net v0.2.0 h1:c=\ngolang.org/x/net v0.2.0/go.mod h1:d=\n";
        assert_eq!(
            names(&changes("go.sum", old, new).unwrap()),
            vec!["~golang.org/x/net v0.1.0→v0.2.0"]
        );
        assert!(changes("src/lib.rs", "", "").is_none());
    }
}
