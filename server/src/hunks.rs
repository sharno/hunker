//! Hunks a reviewer can fold without reading: changes that only touch tests,
//! only touch imports, or only move code that is unchanged elsewhere.

use std::sync::LazyLock;

use regex::Regex;
use serde::Serialize;

use crate::{
    diff::HunkHeader,
    language::Language,
    semantic::{MoveMatch, MovedBlock, signals::Signal},
    types::{RelativePath, Side},
};

/// Inclusive one-based line ranges, sorted by start.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct LineSpans(Vec<(usize, usize)>);

impl LineSpans {
    fn from_unsorted(mut spans: Vec<(usize, usize)>) -> Self {
        spans.sort_unstable();
        Self(spans)
    }

    fn covers(&self, line: usize) -> bool {
        let candidates = self.0.partition_point(|(start, _)| *start <= line);
        self.0[..candidates].iter().any(|(_, end)| line <= *end)
    }
}

/// Test and import lines of one side of a file, read from its syntax tree.
#[derive(Debug, Clone, Default)]
pub struct Regions {
    tests: LineSpans,
    imports: LineSpans,
}

/// `#[cfg(test)]` (alone or inside `all(…)`) and test-harness attributes such
/// as `#[test]`, `#[tokio::test]`, `#[rstest]`, or `#[test_case(…)]`.
static RUST_TEST_ATTRIBUTE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r"^#!?\[\s*(?:cfg\s*\(\s*(?:all\s*\(\s*)?test\b|(?:\w+::)*(?:test|rstest|test_case)\b)",
    )
    .expect("test attribute expression is valid")
});

impl Regions {
    pub(crate) fn is_test(&self, line: usize) -> bool {
        self.tests.covers(line)
    }

    pub(crate) fn is_import(&self, line: usize) -> bool {
        self.imports.covers(line)
    }

    pub fn read(language: Language, tree: &tree_sitter::Tree, source: &str) -> Self {
        let root = tree.root_node();
        let whole_file = (1, source.lines().count().max(1));
        let file_is_test = language == Language::Rust && {
            let mut cursor = root.walk();
            root.children(&mut cursor).any(|child| {
                child.kind() == "inner_attribute_item" && is_test_attribute(child, source)
            })
        };
        let found = if file_is_test {
            Found {
                tests: vec![whole_file],
                imports: Vec::new(),
            }
        } else {
            let mut found = Found::default();
            collect(language, root, source, &mut found);
            found
        };
        Self {
            tests: LineSpans::from_unsorted(found.tests),
            imports: LineSpans::from_unsorted(found.imports),
        }
    }
}

fn is_import(language: Language, node: tree_sitter::Node<'_>) -> bool {
    match language {
        Language::Rust => match node.kind() {
            "use_declaration" | "extern_crate_declaration" => true,
            // `mod name;` declares a module the way `use` imports one.
            "mod_item" => node.child_by_field_name("body").is_none(),
            _ => false,
        },
        Language::TypeScript | Language::Tsx | Language::JavaScript => {
            node.kind() == "import_statement"
        }
        Language::Python => matches!(
            node.kind(),
            "import_statement" | "import_from_statement" | "future_import_statement"
        ),
        Language::Hcl => false,
    }
}

fn is_test_attribute(node: tree_sitter::Node<'_>, source: &str) -> bool {
    node.utf8_text(source.as_bytes())
        .is_ok_and(|text| RUST_TEST_ATTRIBUTE.is_match(text))
}

/// The first line of a Rust item including the attributes and doc comments
/// right above it, when one of those attributes marks it as test code.
fn rust_test_start(node: tree_sitter::Node<'_>, source: &str) -> Option<usize> {
    let above = std::iter::successors(node.prev_sibling(), tree_sitter::Node::prev_sibling)
        .take_while(|sibling| {
            matches!(
                sibling.kind(),
                "attribute_item" | "line_comment" | "block_comment"
            )
        })
        .collect::<Vec<_>>();
    above
        .iter()
        .any(|sibling| sibling.kind() == "attribute_item" && is_test_attribute(*sibling, source))
        .then(|| {
            above
                .last()
                .map_or(node, |first| *first)
                .start_position()
                .row
                + 1
        })
}

fn span(start: usize, node: tree_sitter::Node<'_>) -> (usize, usize) {
    let end = node.end_position();
    // A node ending at column 0 stops before that row's first character.
    let end_row = if end.column == 0 && end.row > 0 {
        end.row - 1
    } else {
        end.row
    };
    (start, (end_row + 1).max(start))
}

/// Unsorted test and import spans gathered while walking a syntax tree.
#[derive(Default)]
struct Found {
    tests: Vec<(usize, usize)>,
    imports: Vec<(usize, usize)>,
}

fn collect(language: Language, node: tree_sitter::Node<'_>, source: &str, found: &mut Found) {
    let test_start = match language {
        Language::Rust
            if !matches!(
                node.kind(),
                "attribute_item" | "line_comment" | "block_comment"
            ) =>
        {
            rust_test_start(node, source)
        }
        Language::Rust
        | Language::TypeScript
        | Language::Tsx
        | Language::JavaScript
        | Language::Python
        | Language::Hcl => None,
    };
    if let Some(start) = test_start {
        found.tests.push(span(start, node));
        return;
    }
    if is_import(language, node) {
        found
            .imports
            .push(span(node.start_position().row + 1, node));
        return;
    }
    let mut cursor = node.walk();
    for child in node.children(&mut cursor) {
        collect(language, child, source, found);
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "_tag")]
pub enum HunkKind {
    Code,
    Formatting,
    /// Every changed line is inside test code.
    Tests,
    /// Every changed line is an import or module declaration.
    Imports {
        added: usize,
        removed: usize,
    },
    /// Every changed line belongs to a block moved unchanged; `path` is where
    /// the first such block came from or went.
    Moved {
        path: RelativePath,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct FunctionTarget {
    pub label: String,
    pub side: Side,
    pub line: usize,
    pub signals: Vec<Signal>,
}

/// A hunk with a fold reason or changed functions to navigate to.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HunkNote {
    pub old_start: usize,
    pub new_start: usize,
    pub kind: HunkKind,
    pub functions: Vec<FunctionTarget>,
}

/// The changed lines of one hunk, numbered on their own side. Blank lines
/// carry no meaning for these checks and are left out.
#[derive(Default)]
pub struct ChangedLines {
    pub removed: Vec<usize>,
    pub added: Vec<usize>,
}

pub struct PatchHunk {
    pub header: HunkHeader,
    pub lines: ChangedLines,
}

pub(crate) fn patch_hunks(patch: &str) -> Vec<PatchHunk> {
    struct Cursor {
        old: usize,
        new: usize,
    }
    let (hunks, _) = patch.lines().fold(
        (Vec::<PatchHunk>::new(), None::<Cursor>),
        |(mut hunks, cursor), line| {
            if let Some(header) = HunkHeader::parse(line) {
                hunks.push(PatchHunk {
                    header,
                    lines: ChangedLines::default(),
                });
                return (
                    hunks,
                    Some(Cursor {
                        old: header.old_start,
                        new: header.new_start,
                    }),
                );
            }
            let (Some(Cursor { old, new }), Some(hunk)) = (cursor, hunks.last_mut()) else {
                return (hunks, None);
            };
            let blank = line.get(1..).is_none_or(|text| text.trim().is_empty());
            let next = match line.as_bytes().first() {
                Some(b'+') => {
                    if !blank {
                        hunk.lines.added.push(new);
                    }
                    Cursor { old, new: new + 1 }
                }
                Some(b'-') => {
                    if !blank {
                        hunk.lines.removed.push(old);
                    }
                    Cursor { old: old + 1, new }
                }
                Some(b'\\') => Cursor { old, new },
                _ => Cursor {
                    old: old + 1,
                    new: new + 1,
                },
            };
            (hunks, Some(next))
        },
    );
    hunks
}

/// Where one file sits in the review's exact moves.
struct MoveSpans<'a> {
    /// Old-side lines that moved out, with where they went.
    outgoing: Vec<(usize, usize, &'a RelativePath)>,
    /// New-side lines that moved in, with where they came from.
    incoming: Vec<(usize, usize, &'a RelativePath)>,
}

impl<'a> MoveSpans<'a> {
    fn new(
        old_path: Option<&RelativePath>,
        new_path: Option<&RelativePath>,
        moves: &'a [MovedBlock],
    ) -> Self {
        let exact = || {
            moves
                .iter()
                .filter(|block| block.matched == MoveMatch::Exact)
        };
        let lines = |start: usize, count: usize| (start, start + count.saturating_sub(1));
        Self {
            outgoing: exact()
                .filter(|block| Some(&block.from_path) == old_path)
                .map(|block| {
                    let (start, end) = lines(block.from_line, block.from_line_count);
                    (start, end, &block.to_path)
                })
                .collect(),
            incoming: exact()
                .filter(|block| Some(&block.to_path) == new_path)
                .map(|block| {
                    let (start, end) = lines(block.to_line, block.to_line_count);
                    (start, end, &block.from_path)
                })
                .collect(),
        }
    }

    fn find(spans: &[(usize, usize, &'a RelativePath)], line: usize) -> Option<&'a RelativePath> {
        spans
            .iter()
            .find(|(start, end, _)| (*start..=*end).contains(&line))
            .map(|(_, _, path)| *path)
    }

    /// The other end of the first moved line, when every changed line moved.
    fn counterpart(&self, lines: &ChangedLines) -> Option<RelativePath> {
        let incoming = lines
            .added
            .iter()
            .map(|line| Self::find(&self.incoming, *line))
            .collect::<Option<Vec<_>>>()?;
        let outgoing = lines
            .removed
            .iter()
            .map(|line| Self::find(&self.outgoing, *line))
            .collect::<Option<Vec<_>>>()?;
        incoming.into_iter().chain(outgoing).next().cloned()
    }
}

/// One file's two sides, as hunk classification needs them.
pub struct FileSides<'a> {
    pub old_path: Option<&'a RelativePath>,
    pub new_path: Option<&'a RelativePath>,
    pub old: &'a Regions,
    pub new: &'a Regions,
}

/// Notes for the hunks of `patch` a reviewer can fold. A moved hunk wins over
/// a test hunk, and a test hunk over an import hunk.
pub fn classify(
    patch: &str,
    sides: &FileSides<'_>,
    moves: &[MovedBlock],
) -> Vec<(PatchHunk, HunkKind)> {
    let move_spans = MoveSpans::new(sides.old_path, sides.new_path, moves);
    let within = |lines: &ChangedLines, old: &LineSpans, new: &LineSpans| {
        lines.removed.iter().all(|line| old.covers(*line))
            && lines.added.iter().all(|line| new.covers(*line))
    };
    patch_hunks(patch)
        .into_iter()
        .map(|hunk| {
            if hunk.lines.removed.is_empty() && hunk.lines.added.is_empty() {
                return (hunk, HunkKind::Code);
            }
            let kind = move_spans
                .counterpart(&hunk.lines)
                .map(|path| HunkKind::Moved { path })
                .or_else(|| {
                    within(&hunk.lines, &sides.old.tests, &sides.new.tests)
                        .then_some(HunkKind::Tests)
                })
                .or_else(|| {
                    within(&hunk.lines, &sides.old.imports, &sides.new.imports).then_some(
                        HunkKind::Imports {
                            added: hunk.lines.added.len(),
                            removed: hunk.lines.removed.len(),
                        },
                    )
                })
                .unwrap_or(HunkKind::Code);
            (hunk, kind)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use ast_grep_core::tree_sitter::LanguageExt;

    use super::*;
    use crate::language::LanguageSpec;

    fn notes(patch: &str, sides: &FileSides<'_>, moves: &[MovedBlock]) -> Vec<HunkNote> {
        classify(patch, sides, moves)
            .into_iter()
            .filter(|(_, kind)| *kind != HunkKind::Code)
            .map(|(hunk, kind)| HunkNote {
                old_start: hunk.header.old_start,
                new_start: hunk.header.new_start,
                kind,
                functions: vec![],
            })
            .collect()
    }

    fn regions(path: &str, source: &str) -> Regions {
        let spec = LanguageSpec::for_path(path).unwrap();
        let mut parser = tree_sitter::Parser::new();
        parser
            .set_language(&spec.grammar.get_ts_language())
            .unwrap();
        let tree = parser.parse(source, None).unwrap();
        Regions::read(spec.language, &tree, source)
    }

    #[test]
    fn reads_rust_test_items_and_imports() {
        let source = "use std::fmt;\nuse crate::{\n    a,\n    b,\n};\nmod util;\n\nfn main() {}\n\n/// Docs\n#[cfg(test)]\nmod tests {\n    use super::*;\n\n    #[test]\n    fn works() {}\n}\n\n#[tokio::test]\nasync fn integration() {}\n";
        let found = regions("src/lib.rs", source);
        assert_eq!(found.imports, LineSpans(vec![(1, 1), (2, 5), (6, 6)]));
        assert_eq!(found.tests, LineSpans(vec![(10, 17), (19, 20)]));
        let inner = regions("src/tests.rs", "#![cfg(test)]\nfn a() {}\nfn b() {}\n");
        assert_eq!(inner.tests, LineSpans(vec![(1, 3)]));
        let not_test = regions("src/lib.rs", "#[cfg(not(test))]\nfn real() {}\n");
        assert_eq!(not_test.tests, LineSpans::default());
    }

    #[test]
    fn reads_typescript_and_python_imports() {
        let ts = regions(
            "src/a.ts",
            "import { a } from './a';\nimport type {\n  B,\n} from './b';\nexport const x = 1;\n",
        );
        assert_eq!(ts.imports, LineSpans(vec![(1, 1), (2, 4)]));
        let py = regions("a.py", "from os import path\nimport sys\n\nx = 1\n");
        assert_eq!(py.imports, LineSpans(vec![(1, 1), (2, 2)]));
    }

    fn sides<'a>(path: &'a RelativePath, old: &'a Regions, new: &'a Regions) -> FileSides<'a> {
        FileSides {
            old_path: Some(path),
            new_path: Some(path),
            old,
            new,
        }
    }

    #[test]
    fn classifies_test_import_and_mixed_hunks() {
        let path = RelativePath::parse("src/lib.rs").unwrap();
        let old = regions(
            "src/lib.rs",
            "use a;\nfn main() {}\n#[cfg(test)]\nmod tests {\n    fn t() {}\n}\n",
        );
        let new = regions(
            "src/lib.rs",
            "use a;\nuse b;\nfn main() { 1 }\n#[cfg(test)]\nmod tests {\n    fn t() { 2 }\n}\n",
        );
        let diff = "@@ -1 +1,2 @@\n use a;\n+use b;\n@@ -2 +3 @@\n-fn main() {}\n+fn main() { 1 }\n@@ -5 +6 @@\n-    fn t() {}\n+    fn t() { 2 }\n+\n";
        assert_eq!(
            notes(diff, &sides(&path, &old, &new), &[]),
            vec![
                HunkNote {
                    functions: vec![],
                    old_start: 1,
                    new_start: 1,
                    kind: HunkKind::Imports {
                        added: 1,
                        removed: 0
                    }
                },
                HunkNote {
                    functions: vec![],
                    old_start: 5,
                    new_start: 6,
                    kind: HunkKind::Tests
                },
            ]
        );
    }

    #[test]
    fn hunks_made_of_exact_moves_name_the_other_end() {
        let to = RelativePath::parse("src/b.rs").unwrap();
        let from = RelativePath::parse("src/a.rs").unwrap();
        let moved = MovedBlock {
            from_path: from.clone(),
            to_path: to.clone(),
            from_line: 1,
            to_line: 3,
            from_line_count: 3,
            to_line_count: 3,
            preview: "fn moved() {".to_owned(),
            kind: "function_item".to_owned(),
            label: "moved".to_owned(),
            matched: MoveMatch::Exact,
        };
        let empty = Regions::default();
        let incoming = FileSides {
            old_path: Some(&to),
            new_path: Some(&to),
            old: &empty,
            new: &empty,
        };
        assert_eq!(
            notes(
                "@@ -2,0 +3,4 @@\n+fn moved() {\n+    1\n+}\n+",
                &incoming,
                std::slice::from_ref(&moved)
            ),
            vec![HunkNote {
                functions: vec![],
                old_start: 2,
                new_start: 3,
                kind: HunkKind::Moved { path: from }
            }]
        );
        let changed = MovedBlock {
            matched: MoveMatch::Changed {
                patch: String::new(),
            },
            ..moved
        };
        assert_eq!(
            notes(
                "@@ -2,0 +3,3 @@\n+fn moved() {\n+    1\n+}",
                &incoming,
                &[changed]
            ),
            Vec::new()
        );
    }
}
