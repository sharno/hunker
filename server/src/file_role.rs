//! What a changed file is for, so a review can show code first and fold the
//! files a reviewer rarely reads line by line.

use std::sync::LazyLock;

use regex::Regex;
use serde::{Deserialize, Serialize};

use crate::{
    attributes::{Linguist, Mark},
    diff::HunkHeader,
    types::{FileStatus, RelativePath, Side},
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum FileRole {
    Source,
    Config,
    Test,
    Fixture,
    Snapshot,
    Lockfile,
    Generated,
    Vendored,
    Docs,
}

impl FileRole {
    pub const ALL: [Self; 9] = [
        Self::Source,
        Self::Config,
        Self::Test,
        Self::Fixture,
        Self::Snapshot,
        Self::Lockfile,
        Self::Generated,
        Self::Vendored,
        Self::Docs,
    ];

    /// Roles a reviewer usually skims; they start collapsed until the user
    /// changes the setting.
    pub fn collapsed_by_default(self) -> bool {
        match self {
            Self::Test
            | Self::Fixture
            | Self::Snapshot
            | Self::Lockfile
            | Self::Generated
            | Self::Vendored => true,
            Self::Source | Self::Config | Self::Docs => false,
        }
    }
}

/// How a path rule recognizes a file. Names and extensions compare
/// case-insensitively; directories match any segment above the file.
#[derive(Debug, Clone, Copy)]
enum Matcher {
    Name(&'static str),
    NamePrefix(&'static str),
    NameSuffix(&'static str),
    Extension(&'static str),
    Directory(&'static str),
    DirectoryPattern(&'static LazyLock<Regex>),
    Root(&'static str),
}

impl Matcher {
    fn matches(self, path: &PathParts) -> bool {
        match self {
            Self::Name(name) => path.name == name,
            Self::NamePrefix(prefix) => path.name.starts_with(prefix),
            Self::NameSuffix(suffix) => path.name.ends_with(suffix),
            Self::Extension(extension) => path.extension.as_deref() == Some(extension),
            Self::Directory(directory) => {
                path.directories.iter().any(|segment| segment == directory)
            }
            Self::DirectoryPattern(pattern) => path
                .directories
                .iter()
                .any(|segment| pattern.is_match(segment)),
            Self::Root(directory) => path
                .directories
                .first()
                .is_some_and(|first| first == directory),
        }
    }
}

struct PathParts {
    name: String,
    extension: Option<String>,
    directories: Vec<String>,
}

impl PathParts {
    fn new(path: &str) -> Self {
        let (directories, name) = path.rsplit_once('/').unwrap_or(("", path));
        Self {
            name: name.to_ascii_lowercase(),
            extension: name
                .rsplit_once('.')
                .map(|(_, extension)| extension.to_ascii_lowercase()),
            directories: directories
                .split('/')
                .filter(|segment| !segment.is_empty())
                .map(str::to_ascii_lowercase)
                .collect(),
        }
    }
}

// A parallel test suite can live in testV2/ or tests-v3/. Match the whole
// lowercased directory so production modules such as testValues/ stay visible.
static TEST_DIRECTORY: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"^tests?(?:[-_]?v[0-9]+)?$").expect("test directory expression is valid")
});

/// Path rules, first match wins. More specific roles come first, so a
/// fixture under `tests/` is a fixture and a lockfile is never config.
const RULES: &[(Matcher, FileRole)] = {
    use FileRole::{Config, Docs, Fixture, Generated, Lockfile, Snapshot, Test, Vendored};
    use Matcher::{Directory, DirectoryPattern, Extension, Name, NamePrefix, NameSuffix, Root};
    &[
        (Name("cargo.lock"), Lockfile),
        (Name("bun.lock"), Lockfile),
        (Name("bun.lockb"), Lockfile),
        (Name("package-lock.json"), Lockfile),
        (Name("npm-shrinkwrap.json"), Lockfile),
        (Name("pnpm-lock.yaml"), Lockfile),
        (Name("yarn.lock"), Lockfile),
        (Name("uv.lock"), Lockfile),
        (Name("poetry.lock"), Lockfile),
        (Name("pipfile.lock"), Lockfile),
        (Name("gemfile.lock"), Lockfile),
        (Name("composer.lock"), Lockfile),
        (Name("go.sum"), Lockfile),
        (Name("flake.lock"), Lockfile),
        (Name("mix.lock"), Lockfile),
        (Name(".terraform.lock.hcl"), Lockfile),
        (Extension("snap"), Snapshot),
        (NameSuffix(".snap.new"), Snapshot),
        (NameSuffix(".pending-snap"), Snapshot),
        (Directory("__snapshots__"), Snapshot),
        (Directory("vendor"), Vendored),
        (Directory("third_party"), Vendored),
        (Directory("third-party"), Vendored),
        (Directory("node_modules"), Vendored),
        (Directory("generated"), Generated),
        (Directory("__generated__"), Generated),
        (NameSuffix(".min.js"), Generated),
        (NameSuffix(".min.css"), Generated),
        (NameSuffix(".pb.go"), Generated),
        (NameSuffix("_pb2.py"), Generated),
        (NameSuffix(".generated.ts"), Generated),
        (Directory("fixtures"), Fixture),
        (Directory("__fixtures__"), Fixture),
        (Directory("testdata"), Fixture),
        (Directory("test-data"), Fixture),
        (Directory("__mocks__"), Fixture),
        (NameSuffix(".test.ts"), Test),
        (NameSuffix(".test.tsx"), Test),
        (NameSuffix(".test.mts"), Test),
        (NameSuffix(".test.js"), Test),
        (NameSuffix(".test.jsx"), Test),
        (NameSuffix(".spec.ts"), Test),
        (NameSuffix(".spec.tsx"), Test),
        (NameSuffix(".spec.js"), Test),
        (NameSuffix(".spec.jsx"), Test),
        (NameSuffix(".e2e.ts"), Test),
        (NameSuffix("_test.rs"), Test),
        (NameSuffix("_tests.rs"), Test),
        (Name("tests.rs"), Test),
        (NameSuffix("_test.go"), Test),
        (NameSuffix("_test.py"), Test),
        (NamePrefix("test_"), Test),
        (DirectoryPattern(&TEST_DIRECTORY), Test),
        (Directory("__tests__"), Test),
        (Directory("e2e"), Test),
        (Directory("benches"), Test),
        (Directory("spec"), Test),
        (Extension("md"), Docs),
        (Extension("mdx"), Docs),
        (Extension("rst"), Docs),
        (Extension("adoc"), Docs),
        (Name("license"), Docs),
        (Name("notice"), Docs),
        (Root("docs"), Docs),
        (Root("doc"), Docs),
        (Root(".github"), Config),
        (Root(".circleci"), Config),
        (Name("cargo.toml"), Config),
        (Name("package.json"), Config),
        (Name("makefile"), Config),
        (Name("justfile"), Config),
        (NamePrefix("dockerfile"), Config),
        (NamePrefix("docker-compose"), Config),
        (NamePrefix("tsconfig"), Config),
        (NamePrefix(".env"), Config),
        (Name(".gitignore"), Config),
        (Name(".gitattributes"), Config),
        (Name(".editorconfig"), Config),
        (Name(".npmrc"), Config),
        (Extension("toml"), Config),
        (Extension("yaml"), Config),
        (Extension("yml"), Config),
        (Extension("json"), Config),
        (Extension("jsonc"), Config),
        (Extension("ini"), Config),
        (Extension("cfg"), Config),
        (Extension("conf"), Config),
        (Extension("nix"), Config),
        (Extension("tf"), Config),
        (Extension("tfvars"), Config),
        (Extension("hcl"), Config),
    ]
};

/// The well-known "do not edit" headers code generators write.
static GENERATED_MARKER: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"(?i)@generated\b|code generated .* do not edit|this file (?:is|was) (?:automatically |auto-?)generated|auto-?generated by",
    )
    .expect("generated marker expression is valid")
});

/// Generators put their marker in the first lines of a file.
const MARKER_LINES: usize = 5;

/// Classifies one changed file. Repository attributes win, then a generated
/// header the patch shows, then the path table. An attribute that explicitly
/// unsets a linguist flag (`-linguist-generated`) disables the matching rule.
pub fn classify(
    path: &RelativePath,
    status: &FileStatus,
    diff: &str,
    linguist: Linguist,
) -> FileRole {
    let attribute_role = [
        (linguist.generated, FileRole::Generated),
        (linguist.vendored, FileRole::Vendored),
        (linguist.documentation, FileRole::Docs),
    ]
    .into_iter()
    .find_map(|(mark, role)| (mark == Mark::Set).then_some(role));
    if let Some(role) = attribute_role {
        return role;
    }
    if linguist.generated != Mark::Unset && has_generated_marker(status, diff) {
        return FileRole::Generated;
    }
    let parts = PathParts::new(path.as_str());
    RULES
        .iter()
        .filter(|(_, role)| permitted(*role, linguist))
        .find(|(matcher, _)| matcher.matches(&parts))
        .map_or(FileRole::Source, |(_, role)| *role)
}

/// A rule is disabled when the repository explicitly says the file is not
/// that kind of file.
fn permitted(role: FileRole, linguist: Linguist) -> bool {
    match role {
        FileRole::Generated | FileRole::Lockfile => linguist.generated != Mark::Unset,
        FileRole::Vendored => linguist.vendored != Mark::Unset,
        FileRole::Docs => linguist.documentation != Mark::Unset,
        FileRole::Source
        | FileRole::Config
        | FileRole::Test
        | FileRole::Fixture
        | FileRole::Snapshot => true,
    }
}

/// Whether a marker sits in the first lines of the side the review keeps:
/// the new file, or the old one when the file was deleted.
fn has_generated_marker(status: &FileStatus, patch: &str) -> bool {
    let (side, marker) = match status {
        FileStatus::Deleted => (Side::Old, b'-'),
        FileStatus::Modified | FileStatus::Added | FileStatus::Renamed { .. } => (Side::New, b'+'),
    };
    patch
        .lines()
        .scan(None::<usize>, |next_line, line| {
            if let Some(header) = HunkHeader::parse(line) {
                *next_line = Some(match side {
                    Side::Old => header.old_start,
                    Side::New => header.new_start,
                });
                return Some(None);
            }
            let on_side =
                matches!(line.as_bytes().first(), Some(byte) if *byte == marker || *byte == b' ');
            let current = next_line.filter(|_| on_side);
            if on_side {
                *next_line = next_line.map(|number| number + 1);
            }
            Some(current.map(|number| (number, line)))
        })
        .flatten()
        .take_while(|(number, _)| *number <= MARKER_LINES)
        .any(|(_, line)| GENERATED_MARKER.is_match(line))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn role(path: &str) -> FileRole {
        classify(
            &RelativePath::parse(path).unwrap(),
            &FileStatus::Modified,
            "",
            Linguist::default(),
        )
    }

    #[test]
    fn path_rules_classify_rust_and_typescript_layouts() {
        let cases = [
            ("server/src/diff.rs", FileRole::Source),
            ("server/src/diff_tests.rs", FileRole::Test),
            ("server/src/local/tests.rs", FileRole::Test),
            ("server/tests/api.rs", FileRole::Test),
            ("server/benches/diff.rs", FileRole::Test),
            ("src/app.test.tsx", FileRole::Test),
            ("src/__tests__/app.ts", FileRole::Test),
            ("tests/e2e/fixture.ts", FileRole::Test),
            ("testV2/helpers/client.ts", FileRole::Test),
            ("server/tests-v12/helpers/setup.ts", FileRole::Test),
            ("server/test_v3/helpers/setup.ts", FileRole::Test),
            ("server/test_v3/fixtures/input.json", FileRole::Fixture),
            ("src/testValues/client.ts", FileRole::Source),
            ("src/testV2Extra/client.ts", FileRole::Source),
            ("src/testV2.ts", FileRole::Source),
            ("tests/fixtures/review.json", FileRole::Fixture),
            ("src/__snapshots__/app.test.ts.snap", FileRole::Snapshot),
            ("server/src/snapshots/diff__parses.snap", FileRole::Snapshot),
            ("Cargo.lock", FileRole::Lockfile),
            ("web/bun.lock", FileRole::Lockfile),
            ("infra/.terraform.lock.hcl", FileRole::Lockfile),
            ("vendor/github.com/x/y.go", FileRole::Vendored),
            (
                "elm/src/Hunker/Generated/ContractFixtures.elm",
                FileRole::Generated,
            ),
            ("README.md", FileRole::Docs),
            ("docs/setup.txt", FileRole::Docs),
            ("server/Cargo.toml", FileRole::Config),
            (".github/workflows/ci.yml", FileRole::Config),
            ("tsconfig.build.json", FileRole::Config),
            ("infra/main.tf", FileRole::Config),
        ];
        for (path, expected) in cases {
            assert_eq!(role(path), expected, "{path}");
        }
    }

    #[test]
    fn repository_attributes_override_the_path_table() {
        let path = RelativePath::parse("src/schema.ts").unwrap();
        let generated = Linguist {
            generated: Mark::Set,
            ..Linguist::default()
        };
        assert_eq!(
            classify(&path, &FileStatus::Modified, "", generated),
            FileRole::Generated
        );
        let lock = RelativePath::parse("Cargo.lock").unwrap();
        let shown = Linguist {
            generated: Mark::Unset,
            ..Linguist::default()
        };
        assert_eq!(
            classify(&lock, &FileStatus::Modified, "", shown),
            FileRole::Source
        );
    }

    #[test]
    fn generated_headers_in_the_first_lines_mark_a_file() {
        let path = RelativePath::parse("api/client.go").unwrap();
        let added =
            "@@ -0,0 +1,3 @@\n+// Code generated by protoc-gen-go. DO NOT EDIT.\n+package api\n+";
        assert_eq!(
            classify(&path, &FileStatus::Added, added, Linguist::default()),
            FileRole::Generated
        );
        let deep = "@@ -40,2 +40,2 @@\n-x\n+// @generated is mentioned here\n context";
        assert_eq!(
            classify(&path, &FileStatus::Modified, deep, Linguist::default()),
            FileRole::Source
        );
        let deleted = "@@ -1,2 +0,0 @@\n-// @generated\n-x";
        assert_eq!(
            classify(&path, &FileStatus::Deleted, deleted, Linguist::default()),
            FileRole::Generated
        );
    }
}
