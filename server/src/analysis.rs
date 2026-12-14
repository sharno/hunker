use std::{
    collections::{HashMap, HashSet},
    sync::Arc,
};

use futures::{StreamExt, TryStreamExt, stream};
use serde::{Deserialize, Serialize};

use crate::{
    cache::SingleFlightCache,
    character_diff::{self, WordChanges},
    diff,
    error::{AppError, AppResult},
    file_role::FileRole,
    hunks::{HunkKind, HunkNote},
    lockfile::{self, DependencyChange},
    revision::{Backing, FilePairs, RevisionKey, RevisionSnapshot},
    semantic::{
        MovedBlock, PreparedReview, SemanticResult, navigation::Navigation, signals::Signals,
    },
    source_presentation::FilePresentation,
    types::{FileChange, RelativePath},
};

const SNAPSHOT_CACHE_SIZE: usize = 16;
const FILE_ANALYSIS_CONCURRENCY: usize = 6;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum InlineDiff {
    Off,
    Token,
    Character,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum WhitespaceMode {
    Ignore,
    Show,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Toggle {
    Enabled,
    Disabled,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct AnalysisOptions {
    pub whitespace: WhitespaceMode,
    pub semantic: Toggle,
    pub test_hunks: Toggle,
    pub import_hunks: Toggle,
    pub formatting: Toggle,
    pub move_hunks: Toggle,
    pub syntax: Toggle,
    pub inline_diff: InlineDiff,
}

impl AnalysisOptions {
    fn hunks(self) -> Toggle {
        if [
            self.semantic,
            self.test_hunks,
            self.import_hunks,
            self.formatting,
            self.move_hunks,
        ]
        .contains(&Toggle::Enabled)
        {
            Toggle::Enabled
        } else {
            Toggle::Disabled
        }
    }

    fn includes(self, kind: &HunkKind) -> bool {
        match kind {
            HunkKind::Tests => self.test_hunks == Toggle::Enabled,
            HunkKind::Imports { .. } => self.import_hunks == Toggle::Enabled,
            HunkKind::Formatting => self.formatting == Toggle::Enabled,
            HunkKind::Moved { .. } => self.move_hunks == Toggle::Enabled,
            HunkKind::Code => self.semantic == Toggle::Enabled,
        }
    }

    fn requests_nothing(self) -> bool {
        self.hunks() == Toggle::Disabled
            && self.syntax == Toggle::Disabled
            && self.inline_diff == InlineDiff::Off
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct AnalysisSnapshotKey {
    pub revision: RevisionKey,
    pub options: AnalysisOptions,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FileAnalysis {
    pub path: RelativePath,
    pub semantic: AnalysisFeature<SemanticResult>,
    pub syntax: AnalysisFeature<FilePresentation>,
    pub word_diff: AnalysisFeature<WordChanges>,
    pub hunks: AnalysisFeature<Vec<HunkNote>>,
    pub dependencies: AnalysisFeature<Vec<DependencyChange>>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "_tag")]
pub enum AnalysisFeature<T> {
    Disabled,
    Skipped { reason: String },
    Complete { value: T },
}

/// Whether a changed file's two sides could be read as text.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Readability {
    Text,
    NotText,
}

impl<T: Clone> AnalysisFeature<T> {
    fn from_lookup(
        toggle: Toggle,
        readability: Readability,
        value: Option<&T>,
        skipped: &str,
    ) -> Self {
        match (toggle, readability, value) {
            (Toggle::Disabled, _, _) => Self::Disabled,
            (Toggle::Enabled, Readability::NotText, _) => Self::Skipped {
                reason: "This file is not UTF-8 text.".to_owned(),
            },
            (Toggle::Enabled, Readability::Text, Some(value)) => Self::Complete {
                value: value.clone(),
            },
            (Toggle::Enabled, Readability::Text, None) => Self::Skipped {
                reason: skipped.to_owned(),
            },
        }
    }
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AnalysisSnapshot {
    pub navigation: Navigation,
    pub files: Vec<FileAnalysis>,
    pub moves: Vec<MovedBlock>,
}

pub type AnalysisCache = SingleFlightCache<AnalysisSnapshotKey, AnalysisSnapshot>;

pub fn cache() -> AnalysisCache {
    SingleFlightCache::new(SNAPSHOT_CACHE_SIZE)
}

/// Results of the syntax forest, already restricted to what each option asks
/// for.
#[derive(Default)]
struct SyntaxResults {
    navigation: Navigation,
    semantic: HashMap<RelativePath, SemanticResult>,
    presentations: HashMap<RelativePath, FilePresentation>,
    moves: Vec<MovedBlock>,
    hunks: HashMap<RelativePath, Vec<HunkNote>>,
}

pub async fn build(
    backing: Backing<'_>,
    revision: Arc<RevisionSnapshot>,
    options: AnalysisOptions,
) -> AppResult<AnalysisSnapshot> {
    let (syntax, words, dependencies, not_text) = if options.requests_nothing() {
        (
            SyntaxResults::default(),
            HashMap::new(),
            HashMap::new(),
            HashSet::new(),
        )
    } else {
        let pairs = revision.file_pairs(backing).await?;
        let (syntax, words) = tokio::try_join!(
            syntax_analysis(backing, &revision, options),
            word_analysis(Arc::clone(&pairs), options),
        )?;
        let dependencies = dependency_analysis(&pairs, options.semantic);
        (syntax, words, dependencies, pairs.not_text.clone())
    };
    let inline_toggle = match options.inline_diff {
        InlineDiff::Off => Toggle::Disabled,
        InlineDiff::Token | InlineDiff::Character => Toggle::Enabled,
    };
    Ok(AnalysisSnapshot {
        files: revision
            .files
            .iter()
            .map(|file| {
                let lines = diff::patch_lines(&file.patch);
                let readability = if not_text.contains(&file.path) {
                    Readability::NotText
                } else {
                    Readability::Text
                };
                let visible = syntax
                    .presentations
                    .get(&file.path)
                    .map(|presentation| presentation.restrict_to_lines(&lines.old, &lines.new));
                FileAnalysis {
                    semantic: AnalysisFeature::from_lookup(
                        options.semantic,
                        readability,
                        syntax.semantic.get(&file.path),
                        "This file has no analyzable textual hunk.",
                    ),
                    syntax: AnalysisFeature::from_lookup(
                        options.syntax,
                        readability,
                        visible.as_ref(),
                        "This file has no presentable textual hunk.",
                    ),
                    word_diff: AnalysisFeature::from_lookup(
                        inline_toggle,
                        readability,
                        words.get(&file.path),
                        "This file has no textual hunk to compare.",
                    ),
                    hunks: AnalysisFeature::from_lookup(
                        options.hunks(),
                        readability,
                        syntax.hunks.get(&file.path),
                        "This file has no syntax tree to fold hunks with.",
                    ),
                    dependencies: AnalysisFeature::from_lookup(
                        options.semantic,
                        readability,
                        dependencies.get(&file.path),
                        "This file is not a lockfile Hunker can read.",
                    ),
                    path: file.path.clone(),
                }
            })
            .collect(),
        navigation: syntax.navigation,
        moves: syntax.moves,
    })
}

async fn syntax_analysis(
    backing: Backing<'_>,
    revision: &RevisionSnapshot,
    options: AnalysisOptions,
) -> AppResult<SyntaxResults> {
    if options.hunks() == Toggle::Disabled && options.syntax == Toggle::Disabled {
        return Ok(SyntaxResults::default());
    }
    let prepared = revision.prepared(backing).await?;
    let changes = Arc::clone(&revision.files);
    tokio::task::spawn_blocking(move || syntax_results(&prepared, &changes, options))
        .await
        .map_err(|error| AppError::internal(format!("Syntax analysis stopped: {error}")))
}

fn syntax_results(
    prepared: &PreparedReview,
    changes: &[FileChange],
    options: AnalysisOptions,
) -> SyntaxResults {
    let semantic = match options.semantic {
        Toggle::Enabled => prepared.file_results().into_iter().collect(),
        Toggle::Disabled => HashMap::new(),
    };
    let moves = if options.semantic == Toggle::Enabled || options.move_hunks == Toggle::Enabled {
        prepared.moves()
    } else {
        Vec::new()
    };
    let signals = match options.semantic {
        Toggle::Enabled => prepared.signals(&moves),
        Toggle::Disabled => Signals::default(),
    };
    let hunks = match options.hunks() {
        Toggle::Enabled => {
            prepared.hunk_notes(changes, &moves, &signals, |kind| options.includes(kind))
        }
        Toggle::Disabled => HashMap::new(),
    };
    SyntaxResults {
        navigation: match options.semantic {
            Toggle::Enabled => prepared.navigation(changes, &signals),
            Toggle::Disabled => Navigation::default(),
        },
        semantic,
        moves,
        hunks,
        presentations: presentations(prepared, options.syntax),
    }
}

/// Dependency changes of every readable lockfile. They are part of semantic
/// analysis: what changed, rather than how the text changed.
fn dependency_analysis(
    pairs: &FilePairs,
    semantic: Toggle,
) -> HashMap<RelativePath, Vec<DependencyChange>> {
    match semantic {
        Toggle::Disabled => HashMap::new(),
        Toggle::Enabled => pairs
            .text
            .iter()
            .filter(|pair| pair.role == FileRole::Lockfile)
            .filter_map(|pair| {
                let changes =
                    lockfile::changes(pair.path.as_str(), &pair.old_text, &pair.new_text)?;
                Some((pair.path.clone(), changes))
            })
            .collect(),
    }
}

fn presentations(
    prepared: &PreparedReview,
    syntax: Toggle,
) -> HashMap<RelativePath, FilePresentation> {
    match syntax {
        Toggle::Enabled => prepared.file_presentations().into_iter().collect(),
        Toggle::Disabled => HashMap::new(),
    }
}

async fn word_analysis(
    pairs: Arc<FilePairs>,
    options: AnalysisOptions,
) -> AppResult<HashMap<RelativePath, WordChanges>> {
    let Some(granularity) = character_diff::Granularity::for_inline(options.inline_diff) else {
        return Ok(HashMap::new());
    };
    stream::iter(0..pairs.text.len())
        .map(|index| {
            let pairs = Arc::clone(&pairs);
            async move {
                let pair = &pairs.text[index];
                character_diff::analyze(
                    pair.path.as_str(),
                    &pair.old_text,
                    &pair.new_text,
                    options.whitespace,
                    granularity,
                )
                .await
                .map(|rows| (pair.path.clone(), rows))
            }
        })
        .buffered(FILE_ANALYSIS_CONCURRENCY)
        .try_collect()
        .await
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::{FilePair, FileStatus};

    #[test]
    fn test_folding_is_independent_of_semantic_analysis() {
        use Toggle::{Disabled, Enabled};

        let file = FilePair {
            path: RelativePath::parse("src/lib.rs").unwrap(),
            role: FileRole::Source,
            old_text: "use a;\n#[test]\nfn t() {}\n".into(),
            new_text: "use b;\n#[test]\nfn t() { check(); }\n".into(),
        };
        let change = FileChange {
            path: file.path.clone(),
            status: FileStatus::Modified,
            role: file.role,
            additions: 2,
            deletions: 2,
            patch: "@@ -1 +1 @@\n-use a;\n+use b;\n@@ -3 +3 @@\n-fn t() {}\n+fn t() { check(); }"
                .into(),
        };
        let prepared = PreparedReview::new(&[file]);
        for (semantic, test_hunks, expected) in [
            (Disabled, Disabled, vec![]),
            (Disabled, Enabled, vec![3]),
            (Enabled, Disabled, vec![]),
            (Enabled, Enabled, vec![3]),
        ] {
            let options = AnalysisOptions {
                semantic,
                test_hunks,
                import_hunks: Disabled,
                formatting: Disabled,
                move_hunks: Disabled,
                syntax: Disabled,
                inline_diff: InlineDiff::Off,
                whitespace: WhitespaceMode::Ignore,
            };
            let results = syntax_results(&prepared, std::slice::from_ref(&change), options);
            assert_eq!(
                options.requests_nothing(),
                semantic == Disabled && test_hunks == Disabled
            );
            assert_eq!(results.semantic.is_empty(), semantic == Disabled);
            assert_eq!(
                results
                    .hunks
                    .values()
                    .flatten()
                    .filter(|note| note.kind != HunkKind::Code)
                    .map(|note| note.new_start)
                    .collect::<Vec<_>>(),
                expected,
            );
        }
    }

    #[test]
    fn each_folding_option_requests_only_its_own_kind() {
        use Toggle::{Disabled, Enabled};
        let off = AnalysisOptions {
            semantic: Disabled,
            test_hunks: Disabled,
            import_hunks: Disabled,
            formatting: Disabled,
            move_hunks: Disabled,
            syntax: Disabled,
            inline_diff: InlineDiff::Off,
            whitespace: WhitespaceMode::Show,
        };
        let cases = [
            (
                AnalysisOptions {
                    test_hunks: Enabled,
                    ..off
                },
                HunkKind::Tests,
            ),
            (
                AnalysisOptions {
                    formatting: Enabled,
                    ..off
                },
                HunkKind::Formatting,
            ),
            (
                AnalysisOptions {
                    import_hunks: Enabled,
                    ..off
                },
                HunkKind::Imports {
                    added: 1,
                    removed: 0,
                },
            ),
            (
                AnalysisOptions {
                    move_hunks: Enabled,
                    ..off
                },
                HunkKind::Moved {
                    path: RelativePath::parse("a.rs").unwrap(),
                },
            ),
            (
                AnalysisOptions {
                    semantic: Enabled,
                    ..off
                },
                HunkKind::Code,
            ),
        ];
        for (options, expected) in &cases {
            assert!(!options.requests_nothing());
            for (_, kind) in &cases {
                assert_eq!(options.includes(kind), kind == expected);
            }
        }
    }

    #[test]
    fn analysis_options_decode_as_closed_types() {
        assert_eq!(
            serde_json::from_str::<WhitespaceMode>(r#""ignore""#).unwrap(),
            WhitespaceMode::Ignore
        );
        assert!(serde_json::from_str::<WhitespaceMode>(r#""trim""#).is_err());
        assert_eq!(
            serde_json::from_str::<InlineDiff>(r#""token""#).unwrap(),
            InlineDiff::Token
        );
        assert!(serde_json::from_str::<InlineDiff>(r#""line""#).is_err());
        assert_eq!(
            serde_json::from_str::<Toggle>(r#""enabled""#).unwrap(),
            Toggle::Enabled
        );
        assert!(serde_json::from_str::<Toggle>("true").is_err());
    }

    #[test]
    fn skips_every_enabled_feature_of_a_file_that_is_not_text() {
        let skipped = AnalysisFeature::<usize>::from_lookup(
            Toggle::Enabled,
            Readability::NotText,
            Some(&1),
            "unused",
        );
        assert!(matches!(
            skipped,
            AnalysisFeature::Skipped { reason } if reason == "This file is not UTF-8 text."
        ));
        assert!(matches!(
            AnalysisFeature::<usize>::from_lookup(
                Toggle::Disabled,
                Readability::NotText,
                None,
                "unused"
            ),
            AnalysisFeature::Disabled
        ));
    }
}
