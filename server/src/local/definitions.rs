//! Search only on a miss in the review forest. Git narrows the immutable
//! tree to files containing this name before we read or parse any blobs.
use super::{catalog::tree_files, objects::cat_file_batch};
use crate::{
    command::Git,
    error::{AppError, AppResult},
    language::LanguageSpec,
    semantic::definitions::{Lookup, Target},
    types::{Contents, LocalGitRepository, Oid, RelativePath},
};
use std::collections::HashSet;

pub async fn search(
    repo: &LocalGitRepository,
    oid: &Oid,
    lookup: &Lookup,
    excluded: &HashSet<&RelativePath>,
) -> AppResult<Vec<Target>> {
    let git = Git::at(&repo.path);
    let args = [
        "grep",
        "-z",
        "-l",
        "-I",
        "-F",
        "-w",
        "-e",
        &lookup.name,
        oid.as_str(),
        "--",
    ];
    let (matches, tree) = tokio::try_join!(git.optional(&args), tree_files(&repo.path, oid))?;
    let Some(matches) = matches else {
        return Ok(Vec::new());
    };
    let prefix = format!("{oid}:");
    let paths = matches
        .split_terminator('\0')
        .filter_map(|record| record.strip_prefix(&prefix))
        .collect::<HashSet<_>>();
    // Bound work on common names and exclude files the repository viewer
    // would truncate. Guesses are displayed as candidates.
    let files = tree
        .into_iter()
        .filter(|file| file.size <= 500_000 && paths.contains(file.path.as_str()))
        .filter_map(|file| RelativePath::parse(file.path).ok())
        .filter(|path| {
            !excluded.contains(path)
                && lookup.matches_path(path)
                && LanguageSpec::for_path(path.as_str())
                    .is_some_and(|spec| lookup.compatible(spec.language))
        })
        .take(32)
        .collect::<Vec<_>>();
    let blobs = cat_file_batch(
        &repo.path,
        files.iter().map(|path| format!("{oid}:{path}")).collect(),
    )
    .await?;
    let lookup = lookup.clone();
    tokio::task::spawn_blocking(move || {
        files
            .into_iter()
            .zip(blobs)
            .flat_map(|(path, contents)| match contents {
                Contents::Text(source) => lookup.in_blob(&path, &source),
                Contents::NotText => Vec::new(),
            })
            .take(30)
            .collect()
    })
    .await
    .map_err(|e| AppError::internal(format!("Definition search stopped: {e}")))
}
