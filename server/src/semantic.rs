pub mod definitions;
pub mod highlights;
pub mod navigation;
pub mod signals;
use std::{
    collections::{BTreeMap, HashMap, HashSet, VecDeque},
    sync::OnceLock,
};

use ast_grep_core::tree_sitter::StrDoc;
use ast_grep_core::{AstGrep, Doc, Node};
use ast_grep_language::SupportLang;
use regex::Regex;
use serde::Serialize;
use similar::TextDiff;

use crate::{
    file_role::FileRole,
    hunks::{self, FileSides, FunctionTarget, HunkKind, HunkNote, PatchHunk, Regions},
    language::{self, LanguageSpec, UnitKinds},
    semantic::signals::{Signal, Signals},
    source_presentation::{self, FilePresentation, FoldSeed, SourcePresentationResult},
    types::{FileChange, FilePair, RelativePath, Side, SourceRange},
};

#[derive(Debug, Clone)]
struct AstUnit {
    kind: String,
    label: String,
    owner: String,
    bytes: std::ops::Range<usize>,
    /// The unit's own node, without the annotations `bytes` includes.
    node: std::ops::Range<usize>,
    callable: bool,
    range: SourceRange,
    exact_fingerprint: String,
    label_fingerprint: String,
    shape_fingerprint: String,
    preview: String,
    byte_len: usize,
    order: usize,
    primary: bool,
}

impl AstUnit {
    fn qualified(&self) -> String {
        if self.owner.is_empty() {
            self.label.clone()
        } else {
            format!("{}::{}", self.owner, self.label)
        }
    }
}

/// Whether Tree-sitter recovered from syntax errors while parsing.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum TreeState {
    Complete,
    Incomplete,
}

#[derive(Debug)]
struct Parsed {
    state: TreeState,
    fingerprint: String,
    units: Vec<AstUnit>,
    language: &'static LanguageSpec,
    source: String,
    tree: tree_sitter::Tree,
    regions: Regions,
    definitions: OnceLock<definitions::Index>,
}

impl Parsed {
    fn functions(
        &self,
        side: Side,
        lines: &[usize],
        signals: impl Fn(&str) -> Vec<Signal>,
    ) -> Vec<FunctionTarget> {
        let Some((&first, rest)) = lines.split_first() else {
            return Vec::new();
        };
        let last = rest.last().copied().unwrap_or(first);
        self.units
            .iter()
            .take_while(|unit| unit.range.start_line <= last)
            .filter(|unit| unit.callable && unit.range.end_line >= first)
            .filter_map(|unit| {
                let index = lines.partition_point(|line| *line < unit.range.start_line);
                let line = *lines.get(index)?;
                (line <= unit.range.end_line).then(|| {
                    let label = unit.qualified();
                    FunctionTarget {
                        signals: signals(&label),
                        label,
                        side,
                        line,
                    }
                })
            })
            .collect()
    }

    /// Include context so a token crossing unchanged lines cannot look like
    /// whitespace. Keep literal and comment contents, and significant newlines.
    fn format_tokens(&self, start: usize, count: usize) -> Vec<(usize, u16, &str)> {
        let mut tokens = Vec::new();
        let mut cursor = self.tree.walk();
        let rows = start.saturating_sub(1)..start.saturating_sub(1) + count;
        loop {
            let node = cursor.node();
            let row = node.start_position().row;
            if row >= rows.end {
                break;
            }
            if node.end_position().row >= rows.start {
                let atomic = node.kind().contains("string")
                    || node.kind().contains("comment")
                    || matches!(
                        node.kind(),
                        "template_string" | "token_tree" | "regex" | "heredoc_template"
                    );
                if !atomic && cursor.goto_first_child() {
                    continue;
                }
                let position = if self.language.language == language::Language::Rust {
                    0
                } else {
                    row.saturating_sub(rows.start)
                };
                tokens.push((position, node.kind_id(), &self.source[node.byte_range()]));
            }
            while !cursor.goto_next_sibling() {
                if !cursor.goto_parent() {
                    return tokens;
                }
            }
        }
        tokens
    }

    fn presentation(&self) -> SourcePresentationResult {
        source_presentation::build(
            self.language,
            &self.source,
            &self.tree,
            self.units.iter().map(|unit| FoldSeed {
                kind: unit.kind.clone(),
                label: unit.label.clone(),
                start_line: unit.range.start_line,
                end_line: unit.range.end_line,
            }),
        )
    }
}

#[derive(Debug)]
enum PreparedFile {
    Unsupported {
        path: RelativePath,
    },
    Supported {
        path: RelativePath,
        role: FileRole,
        before: Box<Parsed>,
        after: Box<Parsed>,
    },
}

impl PreparedFile {
    fn new(file: &FilePair) -> Self {
        match LanguageSpec::for_path(file.path.as_str()) {
            None => Self::Unsupported {
                path: file.path.clone(),
            },
            Some(language) => Self::Supported {
                path: file.path.clone(),
                role: file.role,
                before: Box::new(parse_units(language, &file.old_text)),
                after: Box::new(parse_units(language, &file.new_text)),
            },
        }
    }

    fn path(&self) -> &RelativePath {
        match self {
            Self::Unsupported { path } | Self::Supported { path, .. } => path,
        }
    }

    fn presentation(&self) -> FilePresentation {
        match self {
            Self::Unsupported { .. } => FilePresentation {
                old: source_presentation::unsupported(),
                new: source_presentation::unsupported(),
            },
            Self::Supported { before, after, .. } => FilePresentation {
                old: before.presentation(),
                new: after.presentation(),
            },
        }
    }
}

/// Every file of one review parsed once; semantic results, syntax
/// presentation, and move detection all read this forest.
#[derive(Debug)]
pub struct PreparedReview {
    files: Vec<PreparedFile>,
}

impl PreparedReview {
    pub fn new(files: &[FilePair]) -> Self {
        Self {
            files: files.iter().map(PreparedFile::new).collect(),
        }
    }

    pub fn file_results(&self) -> Vec<(RelativePath, SemanticResult)> {
        self.files
            .iter()
            .map(|file| (file.path().clone(), analyze_prepared_file(file)))
            .collect()
    }

    pub fn moves(&self) -> Vec<MovedBlock> {
        analyze_prepared_review(&self.files)
    }

    /// Foldable hunks of every parsed file, read from the same forest and
    /// the review's moves.
    pub fn hunk_notes(
        &self,
        changes: &[FileChange],
        moves: &[MovedBlock],
        signals: &Signals,
        include: impl Fn(&hunks::HunkKind) -> bool,
    ) -> HashMap<RelativePath, Vec<HunkNote>> {
        let by_path = changes
            .iter()
            .map(|change| (&change.path, change))
            .collect::<HashMap<_, _>>();
        self.files
            .iter()
            .filter_map(|file| match file {
                PreparedFile::Supported {
                    path,
                    before,
                    after,
                    ..
                } => {
                    let change = by_path.get(path)?;
                    let sides = FileSides {
                        // Both endpoints navigate to the same panel for a renamed file.
                        old_path: change.path_on(Side::Old).map(|_| path),
                        new_path: change.path_on(Side::New),
                        old: &before.regions,
                        new: &after.regions,
                    };
                    if before.state == TreeState::Incomplete || after.state == TreeState::Incomplete
                    {
                        return None;
                    }
                    let notes = hunks::classify(&change.patch, &sides, moves)
                        .into_iter()
                        .filter_map(|(hunk, kind)| {
                            let header = hunk.header;
                            let functions = if include(&HunkKind::Code) {
                                changed_functions(before, after, &hunk, |side, label| {
                                    signals.of(path, side, label)
                                })
                            } else {
                                Vec::new()
                            };
                            let kind = if edited_move_touches(&hunk, &sides, moves) {
                                HunkKind::Code
                            } else if include(&HunkKind::Formatting)
                                && is_formatting(before, after, &hunk)
                            {
                                HunkKind::Formatting
                            } else if include(&kind) {
                                kind
                            } else {
                                HunkKind::Code
                            };
                            (kind != HunkKind::Code || !functions.is_empty()).then_some(HunkNote {
                                old_start: header.old_start,
                                new_start: header.new_start,
                                kind,
                                functions,
                            })
                        })
                        .collect();
                    Some((path.clone(), notes))
                }
                PreparedFile::Unsupported { .. } => None,
            })
            .collect()
    }

    pub fn file_presentations(&self) -> Vec<(RelativePath, FilePresentation)> {
        self.files
            .iter()
            .map(|file| (file.path().clone(), file.presentation()))
            .collect()
    }

    pub fn file_presentation(&self, path: &RelativePath) -> Option<FilePresentation> {
        self.files
            .iter()
            .find(|file| file.path() == path)
            .map(PreparedFile::presentation)
    }
}

fn changed_functions(
    before: &Parsed,
    after: &Parsed,
    hunk: &PatchHunk,
    signals: impl Fn(Side, &str) -> Vec<Signal>,
) -> Vec<FunctionTarget> {
    let new = after.functions(Side::New, &hunk.lines.added, |label| {
        signals(Side::New, label)
    });
    let names = new
        .iter()
        .map(|target| &target.label)
        .collect::<HashSet<_>>();
    let old = before.functions(Side::Old, &hunk.lines.removed, |label| {
        signals(Side::Old, label)
    });
    let deleted = old
        .into_iter()
        .filter(|target| !names.contains(&target.label));
    new.iter().cloned().chain(deleted).collect()
}

fn edited_move_touches(hunk: &PatchHunk, sides: &FileSides<'_>, moves: &[MovedBlock]) -> bool {
    let touches = |lines: &[usize], start, count| {
        lines
            .iter()
            .any(|line| (start..start + count).contains(line))
    };
    moves.iter().any(|block| {
        matches!(block.matched, MoveMatch::Changed { .. })
            && ((Some(&block.from_path) == sides.old_path
                && touches(&hunk.lines.removed, block.from_line, block.from_line_count))
                || (Some(&block.to_path) == sides.new_path
                    && touches(&hunk.lines.added, block.to_line, block.to_line_count)))
    })
}

fn is_formatting(before: &Parsed, after: &Parsed, hunk: &PatchHunk) -> bool {
    let header = hunk.header;
    // Python indentation can change scope even with identical leaf tokens.
    before.language.language != language::Language::Python
        && header.old_count > 0
        && header.new_count > 0
        && before.format_tokens(header.old_start, header.old_count)
            == after.format_tokens(header.new_start, header.new_count)
}

type SgNode<'a> = Node<'a, StrDoc<SupportLang>>;

fn identifier(kind: &str) -> bool {
    matches!(
        kind,
        "identifier"
            | "private_property_identifier"
            | "property_identifier"
            | "shorthand_property_identifier"
            | "type_identifier"
            | "field_identifier"
    )
}

fn leaf_tokens<D: Doc>(node: &Node<'_, D>, shape: bool, tokens: &mut Vec<String>) {
    let kind = node.kind().into_owned();
    if kind.contains("comment") {
        return;
    }
    let children = node.children().collect::<Vec<_>>();
    if children.is_empty() {
        static LITERAL_KIND: OnceLock<Regex> = OnceLock::new();
        let literal = LITERAL_KIND.get_or_init(|| {
            Regex::new(r"(?:bool|boolean|char|float|integer|number|numeric|string|template|regex|true|false|null|undefined)")
                .expect("literal-kind expression is valid")
        });
        let text = if shape && identifier(&kind) {
            "$identifier".to_owned()
        } else if shape && literal.is_match(&kind) {
            "$literal".to_owned()
        } else {
            node.text().into_owned()
        };
        tokens.push(format!("{kind}:{text}"));
    } else {
        for child in children {
            leaf_tokens(&child, shape, tokens);
        }
    }
}

fn node_label(node: &SgNode<'_>) -> String {
    if node.kind() == "block" {
        let labels = node
            .children()
            .filter(|child| matches!(child.kind().as_ref(), "identifier" | "string_lit"))
            .map(|child| child.text().trim_matches('"').to_owned())
            .collect::<Vec<_>>();
        if let Some((first, rest)) = labels.split_first() {
            return if rest.is_empty() {
                first.clone()
            } else {
                format!("{first} {}", rest.join("."))
            };
        }
    }
    if node.kind() == "decorated_definition"
        && let Some(definition) = node.children().find(|child| {
            matches!(
                child.kind().as_ref(),
                "class_definition" | "function_definition"
            )
        })
    {
        return node_label(&definition);
    }
    let mut queue = node.children().collect::<VecDeque<_>>();
    while let Some(current) = queue.pop_front() {
        if identifier(current.kind().as_ref()) {
            return current.text().into_owned();
        }
        queue.extend(current.children());
    }
    node.kind().replace('_', " ")
}

fn preview(node: SgNode<'_>) -> String {
    let preview_node = if node.kind() == "decorated_definition" {
        node.children()
            .find(|child| {
                matches!(
                    child.kind().as_ref(),
                    "class_definition" | "function_definition"
                )
            })
            .unwrap_or_else(|| node.clone())
    } else {
        node
    };
    preview_node
        .text()
        .lines()
        .find(|line| !line.trim().is_empty())
        .unwrap_or("")
        .trim()
        .chars()
        .take(100)
        .collect()
}

/// The source span from the start of `first` to the end of `last`.
fn source_range(first: &SgNode<'_>, last: &SgNode<'_>) -> SourceRange {
    let start = first.start_pos();
    let end = last.end_pos();
    SourceRange {
        start_line: start.line() + 1,
        end_line: end.line() + 1,
        start_column: start.column(first) + 1,
        end_column: end.column(last) + 1,
    }
}

fn collect_units(root: &SgNode<'_>, kinds: &UnitKinds) -> Vec<AstUnit> {
    /// `annotations` are the attribute or decorator siblings right before
    /// `node`; a unit spans and fingerprints them with its own node, so
    /// adding `#[derive(Clone)]` updates the struct instead of inserting an
    /// anonymous attribute, and a file of `#[test]` functions does not
    /// report one unpairable unit per identical attribute.
    fn visit<'a>(
        node: &SgNode<'a>,
        annotations: &[SgNode<'a>],
        owner: &str,
        kinds: &UnitKinds,
        units: &mut Vec<AstUnit>,
    ) {
        let kind = node.kind().into_owned();
        let inside_container = !owner.is_empty();
        if kinds.is_unit(&kind, inside_container) {
            let tokens = |shape: bool| {
                annotations
                    .iter()
                    .chain(std::iter::once(node))
                    .fold(Vec::new(), |mut tokens, part| {
                        leaf_tokens(part, shape, &mut tokens);
                        tokens
                    })
                    .join("|")
            };
            let label = node_label(node);
            let function_value = |binding: &SgNode<'_>| {
                binding.children().any(|child| {
                    matches!(
                        child.kind().as_ref(),
                        "arrow_function" | "function_expression"
                    )
                })
            };
            let callable = match kind.as_str() {
                "function_item"
                | "function_definition"
                | "function_declaration"
                | "generator_function_declaration"
                | "method_definition"
                | "method_signature"
                | "function_signature_item" => true,
                "decorated_definition" => {
                    node.children().any(|n| n.kind() == "function_definition")
                }
                "lexical_declaration" | "variable_declaration" => node
                    .children()
                    .filter(|n| n.kind() == "variable_declarator")
                    .any(|n| function_value(&n)),
                "public_field_definition" | "field_definition" => function_value(node),
                _ => false,
            };
            units.push(AstUnit {
                kind: kind.clone(),
                callable,
                owner: owner.to_owned(),
                bytes: annotations.first().unwrap_or(node).range().start..node.range().end,
                node: node.range(),
                label_fingerprint: format!("{kind}|{label}"),
                label,
                range: source_range(annotations.first().unwrap_or(node), node),
                exact_fingerprint: format!("{kind}|{}", tokens(false)),
                shape_fingerprint: format!("{kind}|{}", tokens(true)),
                preview: preview(node.clone()),
                byte_len: annotations
                    .iter()
                    .chain(std::iter::once(node))
                    .map(|part| part.text().len())
                    .sum(),
                order: units.len(),
                primary: !inside_container,
            });
            if !kinds.is_container(&kind) {
                return;
            }
        }
        let container = kinds.is_container(&kind).then(|| {
            let name = node_label(node);
            if owner.is_empty() {
                name
            } else {
                format!("{owner}::{name}")
            }
        });
        let inside = container.as_deref().unwrap_or(owner);
        // Comments may sit between an annotation and its item (`#[test]`
        // then `/// docs`); any other node ends the pending annotations.
        node.children().fold(Vec::new(), |mut pending, child| {
            let child_kind = child.kind();
            if kinds.is_annotation(&child_kind) {
                pending.push(child);
                pending
            } else if child_kind.contains("comment") {
                pending
            } else {
                visit(&child, &pending, inside, kinds, units);
                Vec::new()
            }
        });
    }
    let mut units = Vec::new();
    visit(root, &[], "", kinds, &mut units);
    units
}

fn parse_units(language: &'static LanguageSpec, source: &str) -> Parsed {
    let document = StrDoc::new(source, language.grammar);
    let tree = document.tree.clone();
    let source = document.src.clone();
    let grep = AstGrep::doc(document);
    let root = grep.root();
    let state = if root
        .dfs()
        .any(|node| node.is_error() || node.kind() == "ERROR")
    {
        TreeState::Incomplete
    } else {
        TreeState::Complete
    };
    let mut fingerprint = Vec::new();
    leaf_tokens(&root, false, &mut fingerprint);
    let regions = Regions::read(language.language, &tree, &source);
    Parsed {
        state,
        fingerprint: fingerprint.join("|"),
        units: collect_units(&root, &language.units),
        language,
        source,
        tree,
        regions,
        definitions: OnceLock::new(),
    }
}

#[derive(Debug)]
pub struct SourceFile(Option<Parsed>);

impl SourceFile {
    pub fn new(path: &str, source: &str) -> Self {
        Self(LanguageSpec::for_path(path).map(|language| parse_units(language, source)))
    }

    pub fn presentation(&self) -> SourcePresentationResult {
        self.0
            .as_ref()
            .map_or_else(source_presentation::unsupported, Parsed::presentation)
    }
}

/// The result of pairing items whose key is unique on both sides.
struct Pairing<T> {
    pairs: Vec<(T, T)>,
    old_rest: Vec<T>,
    new_rest: Vec<T>,
}

/// Pairs old and new items that share a key occurring exactly once on each
/// side. Pairs keep old-side order so results are deterministic.
fn pair_unique<'k, T: Copy>(old: &[T], new: &[T], key: impl Fn(T) -> &'k str) -> Pairing<T> {
    fn unique<'k, T: Copy>(
        items: &[T],
        key: &impl Fn(T) -> &'k str,
    ) -> HashMap<&'k str, Option<usize>> {
        items
            .iter()
            .enumerate()
            .fold(HashMap::new(), |mut keys, (index, item)| {
                keys.entry(key(*item))
                    .and_modify(|slot| *slot = None)
                    .or_insert(Some(index));
                keys
            })
    }
    let new_keys = unique(new, &key);
    let matches = unique(old, &key)
        .into_iter()
        .filter_map(|(value, old_index)| Some((old_index?, (*new_keys.get(value)?)?)))
        .collect::<BTreeMap<_, _>>();
    let paired_new = matches.values().copied().collect::<HashSet<_>>();
    Pairing {
        pairs: matches
            .iter()
            .map(|(old_index, new_index)| (old[*old_index], new[*new_index]))
            .collect(),
        old_rest: old
            .iter()
            .enumerate()
            .filter(|(index, _)| !matches.contains_key(index))
            .map(|(_, item)| *item)
            .collect(),
        new_rest: new
            .iter()
            .enumerate()
            .filter(|(index, _)| !paired_new.contains(index))
            .map(|(_, item)| *item)
            .collect(),
    }
}

#[cfg(test)]
pub fn analyze_file(file: &FilePair) -> SemanticResult {
    analyze_prepared_file(&PreparedFile::new(file))
}

fn primary(parsed: &Parsed) -> Vec<&AstUnit> {
    parsed.units.iter().filter(|unit| unit.primary).collect()
}

fn analyze_prepared_file(file: &PreparedFile) -> SemanticResult {
    let PreparedFile::Supported { before, after, .. } = file else {
        return SemanticResult::Unsupported {
            reason: format!(
                "ast-grep semantic analysis currently supports {}.",
                language::supported_names()
            ),
        };
    };
    let language = before.language.name.to_owned();
    if before.state == TreeState::Incomplete || after.state == TreeState::Incomplete {
        return SemanticResult::ParseFailed {
            language,
            reason: "ast-grep found an incomplete syntax tree, so the regular patch is shown."
                .to_owned(),
        };
    }
    let identical = pair_unique(&primary(before), &primary(after), |unit| {
        unit.exact_fingerprint.as_str()
    });
    let updated = pair_unique(&identical.old_rest, &identical.new_rest, |unit| {
        unit.label_fingerprint.as_str()
    });
    let renamed = pair_unique(&updated.old_rest, &updated.new_rest, |unit| {
        unit.shape_fingerprint.as_str()
    });
    let changes = updated
        .pairs
        .into_iter()
        .map(|(old, new)| SemanticChange::Updated {
            kind: old.kind.clone(),
            label: old.label.clone(),
            old_range: old.range.clone(),
            new_range: new.range.clone(),
        })
        .chain(
            renamed
                .pairs
                .into_iter()
                .map(|(old, new)| SemanticChange::Renamed {
                    kind: old.kind.clone(),
                    old_label: old.label.clone(),
                    new_label: new.label.clone(),
                    old_range: old.range.clone(),
                    new_range: new.range.clone(),
                }),
        )
        .chain(
            renamed
                .old_rest
                .into_iter()
                .map(|unit| SemanticChange::Deleted {
                    kind: unit.kind.clone(),
                    label: unit.label.clone(),
                    old_range: unit.range.clone(),
                }),
        )
        .chain(
            renamed
                .new_rest
                .into_iter()
                .map(|unit| SemanticChange::Inserted {
                    kind: unit.kind.clone(),
                    label: unit.label.clone(),
                    new_range: unit.range.clone(),
                }),
        )
        .collect();
    SemanticResult::Parsed {
        language,
        semantic_equal: before.fingerprint == after.fingerprint,
        changes,
    }
}

#[derive(Debug, Clone, Copy)]
struct LocatedUnit<'a> {
    unit: &'a AstUnit,
    source: &'a str,
    path: &'a RelativePath,
    file_index: usize,
}

fn located_units(files: &[PreparedFile], side: Side) -> Vec<LocatedUnit<'_>> {
    files
        .iter()
        .enumerate()
        .filter_map(|(file_index, file)| match file {
            PreparedFile::Supported {
                path,
                role,
                before,
                after,
            } if !matches!(
                role,
                FileRole::Generated | FileRole::Lockfile | FileRole::Vendored
            ) =>
            {
                let parsed = match side {
                    Side::Old => before,
                    Side::New => after,
                };
                (before.state == TreeState::Complete && after.state == TreeState::Complete)
                    .then_some((file_index, path, parsed))
            }
            PreparedFile::Supported { .. } | PreparedFile::Unsupported { .. } => None,
        })
        .flat_map(|(file_index, path, parsed)| {
            parsed.units.iter().map(move |unit| LocatedUnit {
                unit,
                // Folds hide whole lines. Include adjacent modifiers, trailing
                // comments and any other code sharing the boundary lines.
                source: declaration_lines(&parsed.source, &unit.bytes),
                path,
                file_index,
            })
        })
        .collect()
}

fn declaration_lines<'a>(source: &'a str, bytes: &std::ops::Range<usize>) -> &'a str {
    let start = source[..bytes.start].rfind('\n').map_or(0, |i| i + 1);
    let end = source[bytes.end..]
        .find('\n')
        .map_or(source.len(), |i| bytes.end + i);
    source[start..end].trim()
}

#[cfg(test)]
pub fn analyze_review(files: &[FilePair]) -> Vec<MovedBlock> {
    PreparedReview::new(files).moves()
}

/// Only byte-identical declarations are safe to fold. A match by name or
/// shape is a navigation hint and always carries the reviewable edits.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "match", rename_all = "lowercase")]
pub enum MoveMatch {
    Exact,
    Changed { patch: String },
}

fn analyze_prepared_review(files: &[PreparedFile]) -> Vec<MovedBlock> {
    let exact = pair_unique(
        &located_units(files, Side::Old),
        &located_units(files, Side::New),
        |located| located.source,
    );
    let named = pair_unique(&exact.old_rest, &exact.new_rest, |item| {
        &item.unit.label_fingerprint
    });
    let shaped = pair_unique(&named.old_rest, &named.new_rest, |item| {
        &item.unit.shape_fingerprint
    });
    let stable = stable_in_file(&exact.pairs);
    let relocated = |old: LocatedUnit<'_>, new: LocatedUnit<'_>| {
        old.file_index != new.file_index || old.unit.owner != new.unit.owner
    };
    let unchanged = exact
        .pairs
        .iter()
        .copied()
        .enumerate()
        .filter(|(index, (old, new))| relocated(*old, *new) || !stable.contains(index))
        .map(|(_, pair)| pair);
    // An edited method may move between two impl blocks without changing
    // ordinal position. Within one owner, require crossing a stable sibling.
    let edited = named
        .pairs
        .into_iter()
        .chain(shaped.pairs)
        .filter(|(old, new)| {
            relocated(*old, *new)
                || exact.pairs.iter().enumerate().any(|(index, (a, b))| {
                    stable.contains(&index)
                        && a.file_index == old.file_index
                        && a.unit.owner == old.unit.owner
                        && b.unit.owner == new.unit.owner
                        && (a.unit.order < old.unit.order) != (b.unit.order < new.unit.order)
                })
        });
    let mut candidates = unchanged.chain(edited).collect::<Vec<_>>();
    candidates.sort_by_key(|(old, _)| std::cmp::Reverse(old.unit.byte_len));
    candidates
        .into_iter()
        .filter(|(old, new)| old.unit.kind == new.unit.kind)
        .fold(Vec::<MovedBlock>::new(), |mut moves, (old, new)| {
            if !moves.iter().any(|movement| movement.contains(old, new))
                && let Some(matched) = compare_move(old, new)
            {
                moves.push(MovedBlock::new(matched, old, new));
            }
            moves
        })
}

fn compare_move(old: LocatedUnit<'_>, new: LocatedUnit<'_>) -> Option<MoveMatch> {
    if old.source == new.source {
        return Some(MoveMatch::Exact);
    }
    // Avoid diffing unrelated declarations that happen to share a common
    // name, or spending quadratic work on a rewritten generated-size unit.
    if old.source.len().max(new.source.len()) > 64 * 1024
        || TextDiff::from_words(old.source, new.source).ratio() < 0.6
    {
        return None;
    }
    let patch = TextDiff::from_lines(old.source, new.source)
        .unified_diff()
        .context_radius(2)
        .missing_newline_hint(false)
        .to_string();
    Some(MoveMatch::Changed { patch })
}

/// Indexes of same-file pairs that keep their relative order: the longest
/// increasing subsequence of new positions. Only the others were reordered.
fn stable_in_file(pairs: &[(LocatedUnit<'_>, LocatedUnit<'_>)]) -> HashSet<usize> {
    pairs
        .iter()
        .enumerate()
        .filter(|(_, (old, new))| old.file_index == new.file_index)
        .fold(
            BTreeMap::<usize, Vec<(usize, usize, usize)>>::new(),
            |mut by_file, (index, (old, new))| {
                by_file.entry(old.file_index).or_default().push((
                    index,
                    old.unit.order,
                    new.unit.order,
                ));
                by_file
            },
        )
        .into_values()
        .flat_map(|mut file_pairs| {
            file_pairs.sort_by_key(|(_, old_order, _)| *old_order);
            let new_orders = file_pairs
                .iter()
                .map(|(_, _, new_order)| *new_order)
                .collect::<Vec<_>>();
            longest_increasing(&new_orders)
                .into_iter()
                .map(move |position| file_pairs[position].0)
        })
        .collect()
}

fn longest_increasing(values: &[usize]) -> HashSet<usize> {
    let mut tails = Vec::new();
    let mut previous = vec![None; values.len()];
    for (index, value) in values.iter().copied().enumerate() {
        let position = tails.partition_point(|tail_index| values[*tail_index] < value);
        previous[index] = position
            .checked_sub(1)
            .and_then(|previous_position| tails.get(previous_position).copied());
        if position == tails.len() {
            tails.push(index);
        } else {
            tails[position] = index;
        }
    }
    std::iter::successors(tails.last().copied(), |index| previous[*index]).collect()
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "_tag")]
pub enum SemanticResult {
    Parsed {
        language: String,
        #[serde(rename = "semanticEqual")]
        semantic_equal: bool,
        changes: Vec<SemanticChange>,
    },
    Unsupported {
        reason: String,
    },
    ParseFailed {
        language: String,
        reason: String,
    },
}

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "_tag")]
pub enum SemanticChange {
    Inserted {
        kind: String,
        label: String,
        #[serde(rename = "newRange")]
        new_range: SourceRange,
    },
    Deleted {
        kind: String,
        label: String,
        #[serde(rename = "oldRange")]
        old_range: SourceRange,
    },
    Updated {
        kind: String,
        label: String,
        #[serde(rename = "oldRange")]
        old_range: SourceRange,
        #[serde(rename = "newRange")]
        new_range: SourceRange,
    },
    Renamed {
        kind: String,
        #[serde(rename = "oldLabel")]
        old_label: String,
        #[serde(rename = "newLabel")]
        new_label: String,
        #[serde(rename = "oldRange")]
        old_range: SourceRange,
        #[serde(rename = "newRange")]
        new_range: SourceRange,
    },
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MovedBlock {
    pub from_path: RelativePath,
    pub to_path: RelativePath,
    pub from_line: usize,
    pub to_line: usize,
    pub from_line_count: usize,
    pub to_line_count: usize,
    pub preview: String,
    pub kind: String,
    pub label: String,
    #[serde(flatten)]
    pub matched: MoveMatch,
}

impl MovedBlock {
    fn new(matched: MoveMatch, old: LocatedUnit<'_>, new: LocatedUnit<'_>) -> Self {
        Self {
            from_path: old.path.clone(),
            to_path: new.path.clone(),
            from_line: old.unit.range.start_line,
            to_line: new.unit.range.start_line,
            from_line_count: old.unit.range.line_count(),
            to_line_count: new.unit.range.line_count(),
            preview: old.unit.preview.clone(),
            kind: old.unit.kind.clone(),
            label: if old.unit.qualified() == new.unit.qualified() {
                old.unit.qualified()
            } else {
                format!("{} → {}", old.unit.qualified(), new.unit.qualified())
            },
            matched,
        }
    }

    fn contains(&self, old: LocatedUnit<'_>, new: LocatedUnit<'_>) -> bool {
        self.from_path == *old.path
            && self.to_path == *new.path
            && old.unit.range.start_line >= self.from_line
            && old.unit.range.end_line < self.from_line + self.from_line_count
            && new.unit.range.start_line >= self.to_line
            && new.unit.range.end_line < self.to_line + self.to_line_count
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::FileStatus;
    fn pair(path: &str, old: &str, new: &str) -> FilePair {
        FilePair {
            path: RelativePath::parse(path).unwrap(),
            role: FileRole::Source,
            old_text: old.to_owned(),
            new_text: new.to_owned(),
        }
    }
    #[test]
    fn reports_a_typescript_rename() {
        let result = analyze_file(&pair(
            "src/a.ts",
            "export const before = 1;",
            "export const after = 1;",
        ));
        assert!(
            matches!(result, SemanticResult::Parsed { changes, .. } if matches!(changes.first(), Some(SemanticChange::Renamed { .. })))
        );
    }
    #[test]
    fn detects_a_cross_file_move() {
        let files = [
            pair("src/a.rs", "fn moved() {}", ""),
            pair("src/b.rs", "", "fn moved() {}"),
        ];
        let moves = analyze_review(&files);
        assert_eq!(moves.len(), 1);
        assert_eq!(moves[0].to_path.as_str(), "src/b.rs");
        assert_eq!(moves[0].matched, MoveMatch::Exact);
    }

    #[test]
    fn compares_method_edits_across_owners_and_keeps_both_hunks_open() {
        let old = "impl Original {\n    fn uses_cache(&self) -> bool { self.cached }\n}\nimpl Next {\n}\n";
        let new = "impl Original {\n}\nimpl Next {\n    fn uses_cache(&self) -> bool { self.query.cached }\n}\n";
        let file = pair("src/query.rs", old, new);
        let change = FileChange {
            path: file.path.clone(),
            status: FileStatus::Modified,
            role: file.role,
            additions: 1,
            deletions: 1,
            patch: "@@ -2 +1,0 @@\n-    fn uses_cache(&self) -> bool { self.cached }\n@@ -4,0 +4 @@\n+    fn uses_cache(&self) -> bool { self.query.cached }".into(),
        };
        let prepared = PreparedReview::new(&[file]);
        let moves = prepared.moves();
        let [method] = moves.as_slice() else {
            panic!("expected one method move: {moves:?}")
        };
        assert_eq!(method.label, "Original::uses_cache → Next::uses_cache");
        let MoveMatch::Changed { patch } = &method.matched else {
            panic!("expected edits")
        };
        assert!(patch.contains("-fn uses_cache(&self) -> bool { self.cached }"));
        assert!(patch.contains("+fn uses_cache(&self) -> bool { self.query.cached }"));
        let notes = prepared.hunk_notes(
            std::slice::from_ref(&change),
            &moves,
            &Signals::default(),
            |_| true,
        );
        let targets = notes[&change.path]
            .iter()
            .flat_map(|note| {
                assert_eq!(note.kind, HunkKind::Code);
                note.functions
                    .iter()
                    .map(|f| (f.label.as_str(), f.side, f.line))
            })
            .collect::<Vec<_>>();
        assert_eq!(
            targets,
            [
                ("Original::uses_cache", Side::Old, 2),
                ("Next::uses_cache", Side::New, 4)
            ]
        );
    }

    #[test]
    fn skips_ambiguous_copies_and_in_place_edits() {
        let source = "fn shared() { log(123); }";
        assert!(
            analyze_review(&[
                pair("a.rs", source, ""),
                pair("b.rs", source, ""),
                pair("c.rs", "", source),
            ])
            .is_empty()
        );
        assert!(analyze_review(&[pair("a.rs", source, "fn shared() { log(456); }")]).is_empty());
    }

    #[test]
    fn changed_trailing_comments_are_not_exact_moves() {
        let moves = analyze_review(&[
            pair("a.rs", "fn shared() { log(123); } // first", ""),
            pair("b.rs", "", "fn shared() { log(123); } // second"),
        ]);
        assert!(matches!(
            moves.as_slice(),
            [MovedBlock {
                matched: MoveMatch::Changed { .. },
                ..
            }]
        ));
    }

    #[test]
    fn formatting_preserves_literal_contents_comments_and_significant_whitespace() {
        let cases = [
            ("a.rs", "fn f(){call();}", "fn f() { call(); }", true),
            (
                "a.rs",
                "fn f(){call(\"a b\");}",
                "fn f(){call(\"a  b\");}",
                false,
            ),
            ("a.rs", "fn f() {} // old", "fn f() {} // new", false),
            ("a.rs", "fn f() {", "fn f( ) {", false),
            (
                "a.py",
                "if x:\n    run()\nstop()",
                "if x:\n    run()\n    stop()",
                false,
            ),
            (
                "a.ts",
                "function f(){return x;\n}",
                "function f(){return\nx;}",
                false,
            ),
        ];
        for (path, old, new, expected) in cases {
            let file = pair(path, old, new);
            let patch = format!(
                "@@ -1,{} +1,{} @@\n-{}\n+{}",
                old.lines().count(),
                new.lines().count(),
                old.replace('\n', "\n-"),
                new.replace('\n', "\n+")
            );
            let change = FileChange {
                path: file.path.clone(),
                status: FileStatus::Modified,
                role: file.role,
                additions: new.lines().count(),
                deletions: old.lines().count(),
                patch,
            };
            let notes = PreparedReview::new(&[file]).hunk_notes(
                &[change],
                &[],
                &Signals::default(),
                |kind| kind == &HunkKind::Formatting,
            );
            assert_eq!(
                notes
                    .values()
                    .flatten()
                    .any(|note| note.kind == HunkKind::Formatting),
                expected,
                "{path} {old}"
            );
        }
    }

    #[test]
    fn reports_semantic_changes_in_a_deterministic_order() {
        let old = "fn a() { 1 }\nfn b() { 2 }\nfn c() { 3 }\nfn d() { 4 }\n";
        let new = "fn a() { 10 }\nfn b() { 20 }\nfn c() { 30 }\nfn d() { 40 }\n";
        let labels = |result: SemanticResult| match result {
            SemanticResult::Parsed { changes, .. } => changes
                .into_iter()
                .map(|change| match change {
                    SemanticChange::Updated { label, .. } => label,
                    other => panic!("expected an update, got {other:?}"),
                })
                .collect::<Vec<_>>(),
            other => panic!("expected a parsed result, got {other:?}"),
        };
        assert_eq!(
            labels(analyze_file(&pair("src/lib.rs", old, new))),
            vec!["a", "b", "c", "d"]
        );
    }

    fn change_labels(result: SemanticResult) -> Vec<String> {
        match result {
            SemanticResult::Parsed { changes, .. } => changes
                .into_iter()
                .map(|change| match change {
                    SemanticChange::Inserted { kind, label, .. } => format!("+ {kind} {label}"),
                    SemanticChange::Deleted { kind, label, .. } => format!("- {kind} {label}"),
                    SemanticChange::Updated { kind, label, .. } => format!("~ {kind} {label}"),
                    SemanticChange::Renamed {
                        kind,
                        old_label,
                        new_label,
                        ..
                    } => format!("{kind} {old_label} → {new_label}"),
                })
                .collect(),
            other => panic!("expected a parsed result, got {other:?}"),
        }
    }

    fn unit_kinds(path: &str, source: &str) -> Vec<String> {
        let language = LanguageSpec::for_path(path).unwrap();
        parse_units(language, source)
            .units
            .into_iter()
            .map(|unit| format!("{} {}", unit.kind, unit.label))
            .collect()
    }

    #[test]
    fn rust_attributes_belong_to_the_item_they_annotate() {
        let old = "#[test]\nfn a() { 1 }\n\n#[test]\nfn b() { 2 }\n";
        let new = "#[test]\nfn a() { 1 }\n\n#[test]\nfn b() { 20 }\n\n#[test]\nfn c() { 3 }\n";
        assert_eq!(
            change_labels(analyze_file(&pair("tests/it.rs", old, new))),
            vec!["~ function_item b", "+ function_item c"]
        );
    }

    #[test]
    fn a_changed_attribute_updates_its_item() {
        let result = analyze_file(&pair(
            "src/lib.rs",
            "struct Point { x: i32 }\n",
            "#[derive(Clone)]\nstruct Point { x: i32 }\n",
        ));
        assert_eq!(change_labels(result), vec!["~ struct_item Point"]);
    }

    #[test]
    fn rust_units_start_at_their_attributes() {
        let language = LanguageSpec::for_path("src/lib.rs").unwrap();
        let parsed = parse_units(
            language,
            "#[cfg(test)]\n/// Tests.\nmod tests {\n    #[test]\n    fn works() {}\n}\n",
        );
        let ranges = parsed
            .units
            .iter()
            .map(|unit| (unit.label.as_str(), unit.range.start_line))
            .collect::<Vec<_>>();
        assert_eq!(ranges, vec![("tests", 1), ("works", 4)]);
    }

    #[test]
    fn python_attribute_access_is_not_a_member() {
        assert_eq!(
            unit_kinds(
                "app.py",
                "class Service:\n    retries = 3\n\n    def run(self):\n        self.value = 1\n\n    @property\n    def ready(self):\n        return self.value\n"
            ),
            vec![
                "class_definition Service",
                "assignment retries",
                "function_definition run",
                "decorated_definition ready",
            ]
        );
    }

    #[test]
    fn typescript_decorators_belong_to_their_member() {
        let language = LanguageSpec::for_path("src/a.ts").unwrap();
        let parsed = parse_units(language, "class Api {\n  @Get()\n  find() {}\n}\n");
        let ranges = parsed
            .units
            .iter()
            .map(|unit| (unit.kind.as_str(), unit.range.start_line))
            .collect::<Vec<_>>();
        assert_eq!(
            ranges,
            vec![("class_declaration", 1), ("method_definition", 2)]
        );
    }

    #[test]
    fn opentofu_blocks_and_attributes_stay_units() {
        assert_eq!(
            unit_kinds(
                "main.tf",
                "resource \"aws_s3_bucket\" \"logs\" {\n  bucket = \"logs\"\n}\n"
            ),
            vec!["block resource aws_s3_bucket.logs", "attribute bucket"]
        );
    }

    #[test]
    fn parses_python_and_opentofu_with_native_grammars() {
        for (path, old, new) in [
            (
                "service.py",
                "def before(value):\n    return value\n",
                "def after(value):\n    return value\n",
            ),
            (
                "main.tf",
                "resource \"aws_s3_bucket\" \"before\" {}\n",
                "resource \"aws_s3_bucket\" \"after\" {}\n",
            ),
        ] {
            assert!(matches!(
                analyze_file(&pair(path, old, new)),
                SemanticResult::Parsed { .. }
            ));
        }
    }
}
