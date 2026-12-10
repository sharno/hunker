//! Linguist attributes from `.gitattributes`, the switch repositories already
//! use to tell GitHub which files are generated, vendored, or documentation.
//! Git evaluates the patterns, so nested files and macros behave as in Git.

use std::collections::HashMap;

use crate::{
    command::Git,
    error::{AppError, AppResult},
    types::{Oid, RelativePath},
};

const ATTRIBUTES: [&str; 3] = [
    "linguist-generated",
    "linguist-vendored",
    "linguist-documentation",
];

/// One attribute's state for a path: `attr`/`attr=true`, `-attr`/`attr=false`,
/// or no matching line.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Mark {
    #[default]
    Unspecified,
    Set,
    Unset,
}

impl Mark {
    fn decode(info: &str) -> Self {
        match info {
            "unspecified" => Self::Unspecified,
            "unset" | "false" => Self::Unset,
            // `set`, `true`, and any other value turn the flag on, as in
            // GitHub Linguist.
            _ => Self::Set,
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Linguist {
    pub generated: Mark,
    pub vendored: Mark,
    pub documentation: Mark,
}

/// Linguist attributes for the paths of one revision. Paths without any
/// attribute line are absent and read as all `Unspecified`.
#[derive(Debug, Clone, Default)]
pub struct Attributes(HashMap<RelativePath, Linguist>);

impl Attributes {
    pub fn get(&self, path: &RelativePath) -> Linguist {
        self.0.get(path).copied().unwrap_or_default()
    }

    /// Decodes `git check-attr -z` output: `<path>\0<attribute>\0<info>\0`.
    fn decode(output: &str) -> AppResult<Self> {
        // Every field ends in NUL, so the text after the last one is empty.
        let fields = match output.strip_suffix('\0') {
            Some(body) => body.split('\0').collect::<Vec<_>>(),
            None if output.is_empty() => Vec::new(),
            None => vec![output],
        };
        let (records, rest) = fields.as_chunks::<3>();
        if !rest.is_empty() {
            return Err(AppError::upstream(
                "git check-attr returned an incomplete record.",
            ));
        }
        records
            .iter()
            .try_fold(HashMap::new(), |mut paths, &[path, attribute, info]| {
                let path = RelativePath::parse(path).map_err(AppError::upstream)?;
                let mark = Mark::decode(info);
                let linguist: &mut Linguist = paths.entry(path).or_default();
                match attribute {
                    "linguist-generated" => linguist.generated = mark,
                    "linguist-vendored" => linguist.vendored = mark,
                    "linguist-documentation" => linguist.documentation = mark,
                    other => {
                        return Err(AppError::upstream(format!(
                            "git check-attr returned an unrequested attribute: {other}"
                        )));
                    }
                }
                Ok(paths)
            })
            .map(Self)
    }
}

/// Every `.gitattributes` file of the `head` tree, evaluated by Git.
pub async fn at_revision(
    git: Git<'_>,
    head: &Oid,
    paths: &[&RelativePath],
) -> AppResult<Attributes> {
    if paths.is_empty() {
        return Ok(Attributes::default());
    }
    let source = format!("--source={head}");
    let args = ["check-attr", "-z", "--stdin", source.as_str()]
        .into_iter()
        .chain(ATTRIBUTES)
        .collect::<Vec<_>>();
    Attributes::decode(&git.ok_with_input(&args, &stdin(paths)).await?)
}

/// The root `.gitattributes` a GitHub-backed review fetched, evaluated by Git
/// in a scratch repository so its patterns mean what they mean in Git.
pub async fn from_root_file(text: &str, paths: &[&RelativePath]) -> AppResult<Attributes> {
    if paths.is_empty() {
        return Ok(Attributes::default());
    }
    let scratch = tempfile::tempdir().map_err(|error| {
        AppError::internal(format!("Could not create a scratch repository: {error}"))
    })?;
    let git = Git::at(scratch.path());
    git.ok(&["init", "--quiet"]).await?;
    tokio::fs::write(scratch.path().join(".gitattributes"), text)
        .await
        .map_err(|error| AppError::internal(format!("Could not stage .gitattributes: {error}")))?;
    let args = ["check-attr", "-z", "--stdin"]
        .into_iter()
        .chain(ATTRIBUTES)
        .collect::<Vec<_>>();
    Attributes::decode(&git.ok_with_input(&args, &stdin(paths)).await?)
}

fn stdin(paths: &[&RelativePath]) -> Vec<u8> {
    paths
        .iter()
        .flat_map(|path| path.as_str().bytes().chain([0]))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn decodes_check_attr_records_into_marks() {
        let attributes = Attributes::decode(
            "gen.ts\0linguist-generated\0set\0gen.ts\0linguist-vendored\0unspecified\0Cargo.lock\0linguist-generated\0false\0docs/a.rs\0linguist-documentation\0true\0",
        )
        .unwrap();
        let path = |value: &str| RelativePath::parse(value).unwrap();
        assert_eq!(attributes.get(&path("gen.ts")).generated, Mark::Set);
        assert_eq!(attributes.get(&path("gen.ts")).vendored, Mark::Unspecified);
        assert_eq!(attributes.get(&path("Cargo.lock")).generated, Mark::Unset);
        assert_eq!(attributes.get(&path("docs/a.rs")).documentation, Mark::Set);
        assert_eq!(attributes.get(&path("other.rs")), Linguist::default());
        assert!(Attributes::decode("gen.ts\0linguist-generated\0").is_err());
    }

    #[tokio::test]
    async fn git_evaluates_root_attribute_patterns() {
        let paths = ["gen/api.ts", "src/main.rs", "Cargo.lock", "vendor/x/y.js"]
            .map(|path| RelativePath::parse(path).unwrap());
        let attributes = from_root_file(
            "gen/** linguist-generated\nCargo.lock -linguist-generated\nvendor/** linguist-vendored=true\n",
            &paths.iter().collect::<Vec<_>>(),
        )
        .await
        .unwrap();
        assert_eq!(attributes.get(&paths[0]).generated, Mark::Set);
        assert_eq!(attributes.get(&paths[1]), Linguist::default());
        assert_eq!(attributes.get(&paths[2]).generated, Mark::Unset);
        assert_eq!(attributes.get(&paths[3]).vendored, Mark::Set);
    }
}
