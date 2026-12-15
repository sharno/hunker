//! Facts about how a changed function differs from its earlier version: its
//! signature, its visibility, and how many constructs that deserve a closer
//! look (`unsafe`, `unwrap`, `catch`…) it holds. Counts compare whole function
//! trees, so moving or reformatting a construct inside a function reports
//! nothing. These are badges, never a score: they decorate a change and never
//! hide or reorder one.
use std::{
    collections::{BTreeMap, BTreeSet, HashMap},
    num::NonZeroUsize,
};

use serde::Serialize;

use super::{AstUnit, MoveMatch, MovedBlock, Parsed, PreparedFile, PreparedReview, TreeState};
use crate::{file_role::FileRole, language::Language, types::RelativePath};

/// A construct whose arrival or removal changes how a function can fail.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize)]
pub enum Construct {
    Unsafe,
    Panic,
    Unwrap,
    NonNull,
    Catch,
    Lock,
}

/// Who can call a function, as far as its declaration says.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub enum Visibility {
    Public,
    Restricted,
    Private,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "_tag")]
pub enum Signal {
    Added {
        construct: Construct,
        count: NonZeroUsize,
    },
    Removed {
        construct: Construct,
        count: NonZeroUsize,
    },
    VisibilityChanged {
        from: Visibility,
        to: Visibility,
    },
    SignatureChanged,
}

/// Signals of the changed functions in one file, by qualified label on the
/// new side.
type FileSignals = HashMap<String, Vec<Signal>>;

/// Signals of every changed function in a review.
#[derive(Debug, Default)]
pub struct Signals(HashMap<RelativePath, FileSignals>);

impl Signals {
    /// A function's signals on the new side; a deleted function has none.
    pub fn of(&self, path: &RelativePath, side: crate::types::Side, label: &str) -> Vec<Signal> {
        match side {
            crate::types::Side::Old => Vec::new(),
            crate::types::Side::New => self
                .0
                .get(path)
                .and_then(|file| file.get(label))
                .cloned()
                .unwrap_or_default(),
        }
    }
}

/// One side of a function: its unit and the file it was parsed from.
#[derive(Clone, Copy)]
struct Version<'a> {
    unit: &'a AstUnit,
    parsed: &'a Parsed,
}

impl PreparedReview {
    pub fn signals(&self, moves: &[MovedBlock]) -> Signals {
        let earlier = |path: &RelativePath, line: usize, kind: &str| {
            self.files
                .iter()
                .filter_map(complete)
                .find(|(candidate, _, _)| *candidate == path)
                .and_then(|(_, before, _)| {
                    before
                        .units
                        .iter()
                        .find(|unit| unit.range.start_line == line && unit.kind == kind)
                        .map(|unit| Version {
                            unit,
                            parsed: before,
                        })
                })
        };
        Signals(
            self.files
                .iter()
                .filter_map(complete)
                .map(|(path, before, after)| {
                    let file = file_signals(before, after, |unit| {
                        let block = moves.iter().find(|block| {
                            block.to_path == *path
                                && block.to_line == unit.range.start_line
                                && block.kind == unit.kind
                        })?;
                        match block.matched {
                            MoveMatch::Exact => Some(Earlier::Unchanged),
                            MoveMatch::Changed { .. } => {
                                earlier(&block.from_path, block.from_line, &unit.kind)
                                    .map(Earlier::Moved)
                            }
                        }
                    });
                    (path.clone(), file)
                })
                .filter(|(_, file)| !file.is_empty())
                .collect(),
        )
    }
}

/// A file whose functions get signals: reviewed code with complete trees.
pub(super) fn complete(file: &PreparedFile) -> Option<(&RelativePath, &Parsed, &Parsed)> {
    match file {
        PreparedFile::Supported {
            path,
            role,
            before,
            after,
        } if reviewed_role(*role)
            && before.state == TreeState::Complete
            && after.state == TreeState::Complete =>
        {
            Some((path, before.as_ref(), after.as_ref()))
        }
        PreparedFile::Supported { .. } | PreparedFile::Unsupported { .. } => None,
    }
}

/// Where a function the file did not have by name came from.
enum Earlier<'a> {
    Unchanged,
    Moved(Version<'a>),
}

/// Tests, fixtures and generated code are read differently: an `unwrap` in a
/// test is idiomatic and a generated signature is nobody's decision.
fn reviewed_role(role: FileRole) -> bool {
    match role {
        FileRole::Source | FileRole::Config => true,
        FileRole::Test
        | FileRole::Fixture
        | FileRole::Snapshot
        | FileRole::Lockfile
        | FileRole::Generated
        | FileRole::Vendored
        | FileRole::Docs => false,
    }
}

fn file_signals<'a>(
    before: &'a Parsed,
    after: &'a Parsed,
    moved_from: impl Fn(&AstUnit) -> Option<Earlier<'a>>,
) -> FileSignals {
    let callables = |parsed: &'a Parsed| {
        parsed
            .units
            .iter()
            .filter(|unit| unit.callable && !parsed.regions.is_test(unit.range.start_line))
            .map(|unit| (unit.qualified(), unit))
            .collect::<Vec<_>>()
    };
    let old = callables(before);
    let new = callables(after);
    let old_by_label = unique_labels(&old);
    let new_by_label = unique_labels(&new);
    new.iter()
        .filter_map(|(label, unit)| {
            let current = Version {
                unit,
                parsed: after,
            };
            let unique_on_both = new_by_label
                .get(label.as_str())
                .copied()
                .flatten()
                .is_some();
            let previous = old_by_label
                .get(label.as_str())
                .copied()
                .flatten()
                .filter(|_| unique_on_both);
            let signals = match previous {
                Some(previous) => compare(
                    Version {
                        unit: previous,
                        parsed: before,
                    },
                    current,
                ),
                None => match moved_from(unit) {
                    Some(Earlier::Unchanged) => Vec::new(),
                    Some(Earlier::Moved(previous)) => compare(previous, current),
                    None => inserted(current),
                },
            };
            (!signals.is_empty()).then(|| (label.clone(), signals))
        })
        .collect()
}

/// Labels that name exactly one callable on their side.
fn unique_labels<'a>(units: &'a [(String, &'a AstUnit)]) -> HashMap<&'a str, Option<&'a AstUnit>> {
    units
        .iter()
        .fold(HashMap::new(), |mut labels, (label, unit)| {
            labels
                .entry(label.as_str())
                .and_modify(|slot| *slot = None)
                .or_insert(Some(*unit));
            labels
        })
}

fn compare(old: Version<'_>, new: Version<'_>) -> Vec<Signal> {
    if old.unit.exact_fingerprint == new.unit.exact_fingerprint {
        return Vec::new();
    }
    let (Some(old_node), Some(new_node)) = (old.node(), new.node()) else {
        return Vec::new();
    };
    let constructs = construct_changes(&old.constructs(old_node), &new.constructs(new_node));
    let visibility = match (old.visibility(old_node), new.visibility(new_node)) {
        (Some(from), Some(to)) if from != to => Some(Signal::VisibilityChanged { from, to }),
        _ => None,
    };
    // A renamed function's signature differs by its name; the rename is the
    // fact to report, and the move or rename note already shows it.
    let signature = (old.unit.label == new.unit.label
        && old.signature(old_node) != new.signature(new_node))
    .then_some(Signal::SignatureChanged);
    constructs
        .into_iter()
        .chain(visibility)
        .chain(signature)
        .collect()
}

fn inserted(new: Version<'_>) -> Vec<Signal> {
    new.node().map_or_else(Vec::new, |node| {
        construct_changes(&BTreeMap::new(), &new.constructs(node))
    })
}

fn construct_changes(
    old: &BTreeMap<Construct, usize>,
    new: &BTreeMap<Construct, usize>,
) -> Vec<Signal> {
    let count = |counts: &BTreeMap<Construct, usize>, construct| {
        counts.get(&construct).copied().unwrap_or(0)
    };
    old.keys()
        .chain(new.keys())
        .copied()
        .collect::<BTreeSet<_>>()
        .into_iter()
        .filter_map(|construct| {
            let (before, after) = (count(old, construct), count(new, construct));
            after
                .checked_sub(before)
                .and_then(NonZeroUsize::new)
                .map(|count| Signal::Added { construct, count })
                .or_else(|| {
                    before
                        .checked_sub(after)
                        .and_then(NonZeroUsize::new)
                        .map(|count| Signal::Removed { construct, count })
                })
        })
        .collect()
}

/// Keep type layouts visible, but never copy method implementations into
/// an outline. An arrow function can have an expression as its entire body.
pub(super) fn declaration(parsed: &Parsed, unit: &AstUnit) -> Option<String> {
    let version = Version { unit, parsed };
    let node = version.node()?;
    if unit.callable
        || matches!(
            unit.kind.as_str(),
            "class_definition"
                | "class_declaration"
                | "abstract_class_declaration"
                | "decorated_definition"
                | "trait_item"
        )
    {
        let end = Version::body_start(node).unwrap_or(unit.node.end);
        return parsed
            .source
            .get(unit.node.start..end)
            .map(|s| s.trim().to_owned());
    }

    // A type's fields are part of its public shape. Leave documentation
    // for the expanded view, using grammar spans so literals stay intact.
    let source = &parsed.source;
    let (tail, mut layout) = preorder(node)
        .into_iter()
        .filter(|n| n.kind().contains("comment"))
        .fold(
            (unit.node.start, String::new()),
            |(start, mut text), comment| {
                if comment.start_byte() < start {
                    return (start, text);
                }
                text.push_str(&source[start..comment.start_byte()]);
                text.push(' ');
                (comment.end_byte(), text)
            },
        );
    layout.push_str(&source[tail..unit.node.end]);
    Some(
        layout
            .lines()
            .map(str::trim)
            .filter(|line| !line.is_empty())
            .collect::<Vec<_>>()
            .join(" "),
    )
}

impl<'a> Version<'a> {
    /// The unit's own node; its attributes are siblings outside it.
    fn node(self) -> Option<tree_sitter::Node<'a>> {
        let bytes = &self.unit.node;
        let found = self
            .parsed
            .tree
            .root_node()
            .descendant_for_byte_range(bytes.start, bytes.end)?;
        std::iter::successors(Some(found), tree_sitter::Node::parent)
            .take_while(|node| node.start_byte() == bytes.start && node.end_byte() == bytes.end)
            .find(|node| node.kind() == self.unit.kind)
    }

    fn text(self, node: tree_sitter::Node<'_>) -> &'a str {
        &self.parsed.source[node.byte_range()]
    }

    fn language(self) -> Language {
        self.parsed.language.language
    }

    fn constructs(self, node: tree_sitter::Node<'a>) -> BTreeMap<Construct, usize> {
        preorder(node)
            .into_iter()
            .filter_map(|descendant| self.construct(descendant))
            .fold(BTreeMap::new(), |mut counts, construct| {
                *counts.entry(construct).or_insert(0) += 1;
                counts
            })
    }

    /// The table of constructs each grammar can show. Method names are
    /// matched by name, as `navigation` matches calls: `x.lock()` counts
    /// whatever `x` is.
    fn construct(self, node: tree_sitter::Node<'_>) -> Option<Construct> {
        match (self.language(), node.kind()) {
            (Language::Rust, "unsafe_block") => Some(Construct::Unsafe),
            (Language::Rust, "call_expression") => {
                let callee = node.child_by_field_name("function")?;
                let method = (callee.kind() == "field_expression")
                    .then(|| callee.child_by_field_name("field"))??;
                match self.text(method) {
                    "unwrap" | "expect" => Some(Construct::Unwrap),
                    "lock" | "try_lock" => Some(Construct::Lock),
                    _ => None,
                }
            }
            (Language::Rust, "macro_invocation") => {
                let name = self.text(node.child_by_field_name("macro")?);
                match name.rsplit("::").next()? {
                    "panic" | "todo" | "unimplemented" | "unreachable" => Some(Construct::Panic),
                    _ => None,
                }
            }
            (Language::TypeScript | Language::Tsx, "non_null_expression") => {
                Some(Construct::NonNull)
            }
            (Language::TypeScript | Language::Tsx | Language::JavaScript, "catch_clause")
            | (Language::Python, "except_clause") => Some(Construct::Catch),
            _ => None,
        }
    }

    /// `None` where the grammar has no declared visibility to compare.
    fn visibility(self, node: tree_sitter::Node<'_>) -> Option<Visibility> {
        let modifier = |kind: &str| {
            let mut cursor = node.walk();
            node.children(&mut cursor)
                .find(|child| child.kind() == kind)
                .map(|child| self.text(child))
        };
        match self.language() {
            Language::Rust => Some(match modifier("visibility_modifier") {
                None => Visibility::Private,
                Some("pub") => Visibility::Public,
                Some(_) => Visibility::Restricted,
            }),
            Language::TypeScript | Language::Tsx | Language::JavaScript => {
                if matches!(
                    node.kind(),
                    "method_definition" | "public_field_definition" | "field_definition"
                ) {
                    Some(match modifier("accessibility_modifier") {
                        None | Some("public") => Visibility::Public,
                        Some("protected") => Visibility::Restricted,
                        Some(_) => Visibility::Private,
                    })
                } else if self.unit.owner.is_empty() {
                    let exported = node
                        .parent()
                        .is_some_and(|parent| parent.kind() == "export_statement");
                    Some(if exported {
                        Visibility::Public
                    } else {
                        Visibility::Private
                    })
                } else {
                    None
                }
            }
            Language::Python | Language::Hcl => None,
        }
    }

    fn body_start(node: tree_sitter::Node<'a>) -> Option<usize> {
        let definition = if node.kind() == "decorated_definition" {
            node.child_by_field_name("definition")?
        } else {
            node
        };
        let body = match definition.kind() {
            "lexical_declaration"
            | "variable_declaration"
            | "public_field_definition"
            | "field_definition" => preorder(definition)
                .into_iter()
                .filter(|candidate| {
                    matches!(candidate.kind(), "arrow_function" | "function_expression")
                })
                .find_map(|candidate| candidate.child_by_field_name("body")),
            _ => definition.child_by_field_name("body"),
        };
        body.map(|body| body.start_byte())
    }

    /// The declaration's tokens before its body, without comments or the
    /// visibility that `visibility` reports on its own.
    fn signature(self, node: tree_sitter::Node<'a>) -> Vec<&'a str> {
        let definition = if node.kind() == "decorated_definition" {
            node.child_by_field_name("definition").unwrap_or(node)
        } else {
            node
        };
        let body = Self::body_start(definition).unwrap_or(definition.end_byte());
        preorder(definition)
            .into_iter()
            .filter(|leaf| leaf.child_count() == 0 && leaf.end_byte() <= body)
            .filter(|leaf| {
                !std::iter::successors(Some(*leaf), tree_sitter::Node::parent)
                    .take_while(|ancestor| *ancestor != definition)
                    .any(|ancestor| {
                        ancestor.kind().contains("comment")
                            || matches!(
                                ancestor.kind(),
                                "visibility_modifier" | "accessibility_modifier"
                            )
                    })
            })
            .map(|leaf| self.text(leaf))
            .collect()
    }
}

/// Every node of a subtree in document order. A cursor walk, because deep
/// expression trees would exhaust the stack in a recursive one.
fn preorder(root: tree_sitter::Node<'_>) -> Vec<tree_sitter::Node<'_>> {
    let mut cursor = root.walk();
    let mut nodes = Vec::new();
    loop {
        nodes.push(cursor.node());
        if cursor.goto_first_child() {
            continue;
        }
        while !cursor.goto_next_sibling() {
            if !cursor.goto_parent() {
                return nodes;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::FilePair;

    fn signals(path: &str, old: &str, new: &str) -> FileSignals {
        let file = FilePair {
            path: RelativePath::parse(path).unwrap(),
            role: FileRole::Source,
            old_text: old.to_owned(),
            new_text: new.to_owned(),
        };
        let path = file.path.clone();
        let prepared = PreparedReview::new(&[file]);
        prepared
            .signals(&prepared.moves())
            .0
            .remove(&path)
            .unwrap_or_default()
    }

    fn added(construct: Construct, count: usize) -> Signal {
        Signal::Added {
            construct,
            count: NonZeroUsize::new(count).unwrap(),
        }
    }

    fn removed(construct: Construct, count: usize) -> Signal {
        Signal::Removed {
            construct,
            count: NonZeroUsize::new(count).unwrap(),
        }
    }

    #[test]
    fn counts_constructs_across_the_whole_function() {
        let old = "fn load(path: &str) -> Data {\n    let data = read(path)?;\n    data\n}\n";
        let new = "fn load(path: &str) -> Data {\n    let data = read(path).unwrap();\n    unsafe { touch(&data) };\n    data\n}\n";
        assert_eq!(
            signals("src/lib.rs", old, new),
            [(
                "load".to_owned(),
                vec![added(Construct::Unsafe, 1), added(Construct::Unwrap, 1)]
            )]
            .into()
        );
    }

    #[test]
    fn moving_or_reformatting_a_construct_inside_a_function_reports_nothing() {
        let old = "fn run() {\n    unsafe { a() };\n    b();\n}\n";
        let new = "fn run() {\n    b();\n    unsafe {\n        a()\n    };\n}\n";
        assert!(signals("src/lib.rs", old, new).is_empty());
    }

    #[test]
    fn reports_visibility_and_signature_apart() {
        let old = "pub fn run(a: u8) -> u8 { a }\nfn keep(a: u8) { a; }\n";
        let new = "pub(crate) fn run(a: u8) -> u8 { a + 1 }\nfn keep(a: u16) { a; }\n";
        assert_eq!(
            signals("src/lib.rs", old, new),
            [
                (
                    "run".to_owned(),
                    vec![Signal::VisibilityChanged {
                        from: Visibility::Public,
                        to: Visibility::Restricted,
                    }]
                ),
                ("keep".to_owned(), vec![Signal::SignatureChanged]),
            ]
            .into()
        );
    }

    #[test]
    fn a_body_or_comment_edit_keeps_the_signature() {
        let old = "/// Old.\nfn run(a: u8) { a; }\n";
        let new = "/// New.\nfn run(a: u8) { a + 1; }\n";
        assert!(signals("src/lib.rs", old, new).is_empty());
    }

    #[test]
    fn test_code_reports_nothing() {
        let old = "fn run() {}\n#[cfg(test)]\nmod tests {\n    #[test]\n    fn t() { f(); }\n}\n";
        let new = "fn run() {}\n#[cfg(test)]\nmod tests {\n    #[test]\n    fn t() { f().unwrap(); }\n}\n";
        assert!(signals("src/lib.rs", old, new).is_empty());
    }

    #[test]
    fn a_new_function_reports_what_it_adds() {
        assert_eq!(
            signals("src/lib.rs", "", "fn halt() { panic!(\"no\") }\n"),
            [("halt".to_owned(), vec![added(Construct::Panic, 1)])].into()
        );
    }

    #[test]
    fn a_moved_function_compares_with_where_it_came_from() {
        let old = "impl A {\n    fn get(&self) -> u8 { self.0.lock().x }\n}\nimpl B {\n}\n";
        let new =
            "impl A {\n}\nimpl B {\n    fn get(&self) -> u8 { self.0.lock().unwrap().x }\n}\n";
        assert_eq!(
            signals("src/lib.rs", old, new),
            [("B::get".to_owned(), vec![added(Construct::Unwrap, 1)])].into()
        );
    }

    #[test]
    fn hunk_notes_and_symbols_carry_the_signals() {
        let file = FilePair {
            path: RelativePath::parse("src/lib.rs").unwrap(),
            role: FileRole::Source,
            old_text: "fn run() {\n    a();\n}\n".to_owned(),
            new_text: "fn run() {\n    a().unwrap();\n}\n".to_owned(),
        };
        let change = crate::types::FileChange {
            path: file.path.clone(),
            status: crate::types::FileStatus::Modified,
            role: file.role,
            additions: 1,
            deletions: 1,
            patch: "@@ -2 +2 @@\n-    a();\n+    a().unwrap();".into(),
        };
        let prepared = PreparedReview::new(&[file]);
        let moves = prepared.moves();
        let signals = prepared.signals(&moves);
        let changes = std::slice::from_ref(&change);
        let notes = prepared.hunk_notes(changes, &moves, &signals, |_| true);
        let expected = vec![added(Construct::Unwrap, 1)];
        assert_eq!(notes[&change.path][0].functions[0].signals, expected);
        let navigation = prepared.navigation(changes, &signals);
        assert_eq!(navigation.symbols[0].signals, expected);
    }

    #[test]
    fn typescript_reports_removed_catch_non_null_and_export() {
        let old = "export function load() {\n  try { read(); } catch (e) { log(e); }\n}\nclass A {\n  private run() { return this.x; }\n}\n";
        let new = "function load() {\n  read();\n}\nclass A {\n  run() { return this.x!; }\n}\n";
        assert_eq!(
            signals("src/a.ts", old, new),
            [
                (
                    "load".to_owned(),
                    vec![
                        removed(Construct::Catch, 1),
                        Signal::VisibilityChanged {
                            from: Visibility::Public,
                            to: Visibility::Private,
                        },
                    ]
                ),
                (
                    "A::run".to_owned(),
                    vec![
                        added(Construct::NonNull, 1),
                        Signal::VisibilityChanged {
                            from: Visibility::Private,
                            to: Visibility::Public,
                        },
                    ]
                ),
            ]
            .into()
        );
    }

    #[test]
    fn python_reports_a_removed_except() {
        let old = "def load():\n    try:\n        read()\n    except OSError:\n        pass\n";
        let new = "def load():\n    read()\n";
        assert_eq!(
            signals("src/a.py", old, new),
            [("load".to_owned(), vec![removed(Construct::Catch, 1)])].into()
        );
    }
}
