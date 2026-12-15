use std::{
    cmp::Reverse,
    collections::{BTreeMap, BTreeSet, HashMap},
    sync::LazyLock,
};

use ast_grep_core::tree_sitter::LanguageExt;
use serde::Serialize;
use tree_sitter::{Query, QueryCursor, StreamingIterator, Tree};

use crate::language::{LANGUAGES, Language, LanguageSpec};

const HCL_HIGHLIGHTS_QUERY: &str = r#"
(comment) @comment
(string_lit) @string
(numeric_lit) @number
(bool_lit) @constant.builtin
(identifier) @variable
[
  "for"
  "in"
  "if"
] @keyword
(attribute (identifier) @property)
(block (identifier) @type)
(function_call (identifier) @function)
(get_attr (identifier) @property)
(object_elem key: (expression (variable_expr (identifier) @property)))
(null_lit) @constant.builtin
[(template_literal) (quoted_template_start) (quoted_template_end) (heredoc_identifier)] @string
[(template_interpolation_start) (template_interpolation_end)] @punctuation.special
["=" "==" "!=" "=>" "&&" "||" "!" "?" ":" "+" "-" "*" "/" "%" "<" "<=" ">" ">="] @operator
"#;

const ECMASCRIPT_EXTRAS: &str = r"
[(shorthand_property_identifier) (shorthand_property_identifier_pattern)] @variable
(escape_sequence) @escape
(generator_function_declaration name: (identifier) @function)
(decorator (identifier) @attribute)
";

const TYPESCRIPT_EXTRAS: &str = r#"
(method_signature name: (property_identifier) @function.method)
(abstract_method_signature name: (property_identifier) @function.method)
(function_signature name: (identifier) @function)
(type_parameters ["<" ">"] @punctuation.bracket)
(template_literal_type) @string
(template_type ["${" "}"] @punctuation.special)
["infer" "is" "asserts"] @keyword
"#;

const RUST_EXTRAS: &str = r#"
(identifier) @variable
[(integer_literal) (float_literal)] @number
["=" "==" "!=" "=>" "->" "&&" "||" "!" "?" "+" "-" "/" "%" "<" "<=" ">" ">=" "|" "^"
 "+=" "-=" "*=" "/=" "%=" "&=" "|=" "^=" "<<" ">>" "<<=" ">>=" ".." "..="] @operator
"#;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum HighlightKind {
    Attribute,
    Comment,
    Constant,
    Function,
    Keyword,
    Module,
    Number,
    Operator,
    Property,
    Punctuation,
    String,
    Tag,
    Type,
    Variable,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HighlightSpan {
    pub line: usize,
    pub start_character: usize,
    pub end_character: usize,
    pub kind: HighlightKind,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum FoldKind {
    Block,
    Class,
    Function,
    Implementation,
    Interface,
    Module,
    Trait,
    Type,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FoldRegion {
    pub id: String,
    pub kind: FoldKind,
    pub label: String,
    pub start_line: usize,
    pub end_line: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SourcePresentation {
    pub language: String,
    pub highlights: Vec<HighlightSpan>,
    pub folds: Vec<FoldRegion>,
}

impl SourcePresentation {
    pub fn restrict_to_lines(&self, lines: &BTreeSet<usize>) -> Self {
        Self {
            language: self.language.clone(),
            highlights: self
                .highlights
                .iter()
                .filter(|span| lines.contains(&span.line))
                .cloned()
                .collect(),
            folds: Vec::new(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "_tag")]
pub enum SourcePresentationResult {
    Unsupported { reason: String },
    Complete { value: SourcePresentation },
}

impl SourcePresentationResult {
    pub fn restrict_to_lines(&self, lines: &BTreeSet<usize>) -> Self {
        match self {
            Self::Unsupported { reason } => Self::Unsupported {
                reason: reason.clone(),
            },
            Self::Complete { value } => Self::Complete {
                value: value.restrict_to_lines(lines),
            },
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FilePresentation {
    pub old: SourcePresentationResult,
    pub new: SourcePresentationResult,
}

impl FilePresentation {
    pub fn restrict_to_lines(
        &self,
        old_lines: &BTreeSet<usize>,
        new_lines: &BTreeSet<usize>,
    ) -> Self {
        Self {
            old: self.old.restrict_to_lines(old_lines),
            new: self.new.restrict_to_lines(new_lines),
        }
    }
}

#[derive(Debug, Clone)]
pub(crate) struct FoldSeed {
    pub kind: String,
    pub label: String,
    pub start_line: usize,
    pub end_line: usize,
}

#[derive(Debug, Clone, Copy)]
struct RawSpan {
    start: usize,
    end: usize,
    kind: HighlightKind,
    priority: (Reverse<usize>, Specificity, usize),
}

pub(crate) fn unsupported() -> SourcePresentationResult {
    SourcePresentationResult::Unsupported {
        reason: "Syntax highlighting is unavailable for this language.".to_owned(),
    }
}

// On an identical range, a method call is more informative than the
// property or identifier capture that also names it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Specificity {
    Identifier,
    Syntax,
    Semantic,
}

fn specificity(name: &str) -> Specificity {
    match name {
        "variable" | "property" => Specificity::Identifier,
        "function"
        | "function.method"
        | "function.macro"
        | "constant"
        | "tag"
        | "attribute"
        | "punctuation.bracket" => Specificity::Semantic,
        _ => Specificity::Syntax,
    }
}

/// Highlight queries compile once per language; compiling per file side
/// dominated presentation time.
static QUERIES: LazyLock<HashMap<Language, Result<Query, String>>> = LazyLock::new(|| {
    LANGUAGES
        .iter()
        .map(|spec| {
            let query = Query::new(
                &spec.grammar.get_ts_language(),
                &highlight_queries(spec.language).join("\n"),
            )
            .map_err(|error| error.to_string());
            (spec.language, query)
        })
        .collect()
});

pub(crate) fn build(
    language: &LanguageSpec,
    source: &str,
    tree: &Tree,
    fold_seeds: impl IntoIterator<Item = FoldSeed>,
) -> SourcePresentationResult {
    let query = match QUERIES.get(&language.language) {
        Some(Ok(query)) => query,
        Some(Err(error)) => {
            return SourcePresentationResult::Unsupported {
                reason: format!("The bundled syntax query could not be prepared: {error}"),
            };
        }
        None => return unsupported(),
    };
    SourcePresentationResult::Complete {
        value: SourcePresentation {
            language: language.name.to_owned(),
            highlights: highlights(query, source, tree),
            folds: fold_seeds.into_iter().filter_map(fold_region).collect(),
        },
    }
}

// TypeScript ships only its additions to JavaScript. JSX has its own
// query, which the plain TypeScript grammar does not accept.
fn highlight_queries(language: Language) -> &'static [&'static str] {
    use tree_sitter_javascript::{HIGHLIGHT_QUERY as JS, JSX_HIGHLIGHT_QUERY as JSX};
    use tree_sitter_typescript::HIGHLIGHTS_QUERY as TS;
    match language {
        Language::JavaScript => &[JS, ECMASCRIPT_EXTRAS, JSX],
        Language::TypeScript => &[JS, ECMASCRIPT_EXTRAS, TS, TYPESCRIPT_EXTRAS],
        Language::Tsx => &[JS, ECMASCRIPT_EXTRAS, TS, TYPESCRIPT_EXTRAS, JSX],
        Language::Python => &[tree_sitter_python::HIGHLIGHTS_QUERY],
        Language::Rust => &[tree_sitter_rust::HIGHLIGHTS_QUERY, RUST_EXTRAS],
        Language::Hcl => &[HCL_HIGHLIGHTS_QUERY],
    }
}

fn highlights(query: &Query, source: &str, tree: &Tree) -> Vec<HighlightSpan> {
    let line_starts = line_starts(source);
    let styles = query
        .capture_names()
        .iter()
        .map(|name| highlight_kind(name).map(|kind| (kind, specificity(name))))
        .collect::<Vec<_>>();
    let mut by_line = BTreeMap::<(usize, usize), Vec<RawSpan>>::new();
    let mut cursor = QueryCursor::new();
    let mut captures = cursor.captures(query, tree.root_node(), source.as_bytes());
    while let Some((matched, capture_index)) = captures.next() {
        let capture = matched.captures[*capture_index];
        let Some((kind, rank)) = styles.get(capture.index as usize).copied().flatten() else {
            continue;
        };
        let node = capture.node;
        // Use the unclipped width so embedded expressions beat their enclosing
        // multiline string even on a line entirely inside the interpolation.
        let priority = (
            Reverse(node.byte_range().len()),
            rank,
            matched.pattern_index,
        );
        for row in node.start_position().row..=node.end_position().row {
            let Some(line_start) = line_starts.get(row).copied() else {
                continue;
            };
            let line_end = line_starts
                .get(row + 1)
                .copied()
                .map_or(source.len(), |next| next.saturating_sub(1));
            let start_byte = node.start_byte().max(line_start).min(line_end);
            let end_byte = node.end_byte().max(start_byte).min(line_end);
            if start_byte == end_byte {
                continue;
            }
            by_line
                .entry((row + 1, line_start))
                .or_default()
                .push(RawSpan {
                    start: start_byte,
                    end: end_byte,
                    kind,
                    priority,
                });
        }
    }
    by_line
        .into_iter()
        .flat_map(|((line, start), spans)| normalize_line(line, source, start, spans))
        .collect()
}

// Walk sorted byte boundaries once. Only nested captures are active at
// each boundary, even on long lines with hundreds of independent tokens.
fn normalize_line(
    line: usize,
    source: &str,
    line_start: usize,
    mut spans: Vec<RawSpan>,
) -> Vec<HighlightSpan> {
    spans.sort_unstable_by_key(|span| span.start);
    let boundaries = spans
        .iter()
        .flat_map(|span| [span.start, span.end])
        .collect::<BTreeSet<_>>();
    let mut pending = spans.into_iter().peekable();
    let mut active = Vec::<RawSpan>::new();
    let mut normalized: Vec<HighlightSpan> = Vec::new();
    let mut byte = line_start;
    let mut column = 0;
    for boundary in boundaries {
        active.retain(|span| span.end > byte);
        while let Some(span) = pending.next_if(|span| span.start <= byte) {
            active.push(span);
        }
        let start = column;
        let end = start + source[byte..boundary].chars().count();
        column = end;
        byte = boundary;
        if start == end {
            continue;
        }
        let selected = active.iter().max_by_key(|span| span.priority);
        let Some(selected) = selected else {
            continue;
        };
        if let Some(previous) = normalized.last_mut()
            && previous.end_character == start
            && previous.kind == selected.kind
        {
            previous.end_character = end;
        } else {
            normalized.push(HighlightSpan {
                line,
                start_character: start,
                end_character: end,
                kind: selected.kind,
            });
        }
    }
    normalized
}

fn line_starts(source: &str) -> Vec<usize> {
    std::iter::once(0)
        .chain(
            source
                .bytes()
                .enumerate()
                .filter_map(|(index, byte)| (byte == b'\n').then_some(index + 1)),
        )
        .collect()
}

fn highlight_kind(capture: &str) -> Option<HighlightKind> {
    match capture {
        "punctuation.special" => return Some(HighlightKind::Operator),
        "variable.builtin" => return Some(HighlightKind::Constant),
        "escape" => return Some(HighlightKind::Attribute),
        _ => {}
    }
    match capture.split('.').next()? {
        "attribute" => Some(HighlightKind::Attribute),
        "comment" => Some(HighlightKind::Comment),
        "constant" | "constructor" => Some(HighlightKind::Constant),
        "function" | "method" => Some(HighlightKind::Function),
        "keyword" => Some(HighlightKind::Keyword),
        "module" | "namespace" => Some(HighlightKind::Module),
        "number" | "float" => Some(HighlightKind::Number),
        "operator" => Some(HighlightKind::Operator),
        "property" | "field" => Some(HighlightKind::Property),
        "punctuation" => Some(HighlightKind::Punctuation),
        "string" | "character" => Some(HighlightKind::String),
        "tag" => Some(HighlightKind::Tag),
        "type" => Some(HighlightKind::Type),
        "variable" => Some(HighlightKind::Variable),
        _ => None,
    }
}

fn fold_region(seed: FoldSeed) -> Option<FoldRegion> {
    if seed.end_line <= seed.start_line {
        return None;
    }
    let kind = match seed.kind.as_str() {
        "function_declaration" | "function_definition" | "function_item" | "method_definition" => {
            FoldKind::Function
        }
        "class_declaration" | "class_definition" => FoldKind::Class,
        "interface_declaration" => FoldKind::Interface,
        "impl_item" => FoldKind::Implementation,
        "mod_item" => FoldKind::Module,
        "trait_item" => FoldKind::Trait,
        "enum_declaration" | "enum_item" | "struct_item" | "union_item" => FoldKind::Type,
        "block" => FoldKind::Block,
        _ => return None,
    };
    Some(FoldRegion {
        id: format!(
            "{}:{}:{}:{}",
            seed.kind, seed.start_line, seed.end_line, seed.label
        ),
        kind,
        label: seed.label,
        start_line: seed.start_line,
        end_line: seed.end_line,
    })
}

#[cfg(test)]
mod tests {
    use ast_grep_core::tree_sitter::StrDoc;
    use ast_grep_language::SupportLang;

    use super::*;

    fn spec(language: Language) -> &'static LanguageSpec {
        LANGUAGES
            .iter()
            .find(|spec| spec.language == language)
            .unwrap()
    }

    #[test]
    fn every_bundled_highlight_query_compiles() {
        for (language, query) in QUERIES.iter() {
            if let Err(error) = query {
                panic!("{language:?}: {error}");
            }
        }
    }

    fn assert_tokens(language: Language, source: &str, expected: &[(&str, HighlightKind)]) {
        let spec = spec(language);
        let document = StrDoc::new(source, spec.grammar);
        let SourcePresentationResult::Complete { value } =
            build(spec, source, &document.tree, std::iter::empty())
        else {
            panic!("{language:?} presentation unavailable");
        };
        let tokens = value
            .highlights
            .iter()
            .map(|span| {
                let token = source
                    .lines()
                    .nth(span.line - 1)
                    .unwrap()
                    .chars()
                    .skip(span.start_character)
                    .take(span.end_character - span.start_character)
                    .collect::<String>();
                (token, span.kind)
            })
            .collect::<Vec<_>>();
        for &(text, kind) in expected {
            assert!(
                tokens
                    .iter()
                    .any(|(token, actual)| token == text && *actual == kind),
                "{language:?}: missing {kind:?} {text:?} in {tokens:?}"
            );
        }
    }

    #[test]
    fn typescript_composes_base_syntax_and_preserves_nested_expressions() {
        use HighlightKind::*;
        assert_tokens(
            Language::TypeScript,
            "async function greet(user: Person): Promise<string> {\n  const label = `👋 ${user.name.trim()}!`; // welcome\n  return label.repeat(2);\n}",
            &[
                ("async", Keyword),
                ("function", Keyword),
                ("greet", Function),
                ("Person", Type),
                ("const", Keyword),
                ("=", Operator),
                ("`👋 ", String),
                ("user", Variable),
                ("name", Property),
                ("trim", Function),
                ("!`", String),
                ("// welcome", Comment),
                ("return", Keyword),
                ("repeat", Function),
                ("2", Number),
            ],
        );
    }

    #[test]
    fn multiline_templates_keep_their_inner_expressions() {
        use HighlightKind::*;
        assert_tokens(
            Language::TypeScript,
            "type Key<T extends string> = `key:${T}`;\nconst info = `summary: ${\nread()\n}`;",
            &[
                ("`key:", String),
                ("read", Function),
                ("`summary: ", String),
            ],
        );
    }

    #[test]
    fn jsx_and_tsx_distinguish_tags_attributes_and_calls() {
        use HighlightKind::*;
        for language in [Language::Tsx, Language::JavaScript] {
            assert_tokens(
                language,
                r#"const item = <button title="Save" disabled={busy}>{save()}</button>;"#,
                &[
                    ("button", Tag),
                    ("title", Attribute),
                    ("\"Save\"", String),
                    ("busy", Variable),
                    ("save", Function),
                ],
            );
        }
    }

    #[test]
    fn specific_captures_win_over_enclosing_strings_and_plain_properties() {
        use HighlightKind::*;
        assert_tokens(
            Language::Python,
            r#"return f"Hello {user.name.upper()}!""#,
            &[("user", Variable), ("name", Property), ("upper", Function)],
        );
        assert_tokens(
            Language::Hcl,
            "locals {\n  url = \"https://${lower(var.host)}\"\n}",
            &[
                ("url", Property),
                ("lower", Function),
                ("host", Property),
                ("=", Operator),
            ],
        );
        assert_tokens(
            Language::Rust,
            "fn ready(n: usize) -> bool { n >= 10 && n != LIMIT }",
            &[
                ("ready", Function),
                ("usize", Type),
                (">=", Operator),
                ("10", Number),
                ("LIMIT", Constant),
            ],
        );
    }

    #[test]
    fn highlights_unicode_with_character_offsets_and_builds_folds() {
        let source = "fn café(value: &str) {\n    println!(\"{value}\");\n}\n";
        let document = StrDoc::new(source, SupportLang::Rust);
        let result = build(
            spec(Language::Rust),
            source,
            &document.tree,
            [FoldSeed {
                kind: "function_item".to_owned(),
                label: "café".to_owned(),
                start_line: 1,
                end_line: 3,
            }],
        );
        let SourcePresentationResult::Complete { value } = result else {
            panic!("Rust presentation should be available");
        };
        assert!(value.highlights.iter().any(|span| {
            span.line == 1 && span.kind == HighlightKind::Function && span.end_character <= 22
        }));
        assert_eq!(value.folds.len(), 1);
        assert_eq!(value.folds[0].start_line, 1);
        assert_eq!(value.folds[0].end_line, 3);
    }

    #[test]
    fn prepares_hcl_with_the_bundled_query() {
        let source = "resource \"aws_s3_bucket\" \"logs\" {\n  force_destroy = true\n}\n";
        let document = StrDoc::new(source, SupportLang::Hcl);
        let result = build(
            spec(Language::Hcl),
            source,
            &document.tree,
            std::iter::empty(),
        );
        let SourcePresentationResult::Complete { value } = result else {
            panic!("HCL presentation should be available: {result:?}");
        };
        assert!(
            value
                .highlights
                .iter()
                .any(|span| span.kind == HighlightKind::Type)
        );
        assert!(
            value
                .highlights
                .iter()
                .any(|span| span.kind == HighlightKind::Property)
        );
    }
}
