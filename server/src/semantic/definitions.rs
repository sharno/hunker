//! Syntactic, revision-local navigation. Only a visible binding or explicit
//! owner/import can justify a direct jump. Other matches are suggestions.
use std::{collections::HashMap, num::NonZeroUsize, ops::Range};

use ast_grep_core::tree_sitter::StrDoc;
use serde::Serialize;
use tree_sitter::{Node, Point, Tree};

use super::{Parsed, PreparedFile, PreparedReview, identifier};
use crate::{
    language::{Language, LanguageSpec},
    types::{RelativePath, Side},
};

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Target {
    pub path: RelativePath,
    pub line: usize,
    pub signature: String,
}

#[derive(Debug, Serialize)]
#[serde(tag = "_tag")]
pub enum Resolution {
    Jump { target: Target },
    Candidates { name: String, targets: Vec<Target> },
}

#[derive(Debug)]
struct Binding {
    line: usize,
    signature: String,
    visibility: Visibility,
}

#[derive(Debug)]
enum Visibility {
    Local(Range<usize>),
    Module,
    Member(String),
}

#[derive(Debug, Default)]
pub(super) struct Index {
    names: HashMap<String, Vec<Binding>>,
    imports: HashMap<String, (String, String)>,
}

fn parents(node: Node<'_>) -> impl Iterator<Item = Node<'_>> {
    std::iter::successors(node.parent(), Node::parent)
}

fn field<'a>(node: Node<'_>, key: &str, source: &'a str) -> Option<&'a str> {
    source.get(node.child_by_field_name(key)?.byte_range())
}

fn owner<'a>(node: Node<'_>, source: &'a str) -> Option<&'a str> {
    parents(node).find_map(|outer| match outer.kind() {
        "impl_item" => field(outer, "type", source)?.split('<').next(),
        "class_declaration"
        | "class_definition"
        | "trait_item"
        | "interface_declaration"
        | "struct_item" => field(outer, "name", source),
        _ => None,
    })
}

fn scope(node: Node<'_>, language: Language) -> Option<Node<'_>> {
    parents(node).find(|outer| match outer.kind() {
        "block" | "statement_block" => language != Language::Python,
        "function_item"
        | "function_definition"
        | "function_declaration"
        | "method_definition"
        | "function_expression"
        | "arrow_function"
        | "closure_expression"
        | "lambda"
        | "for_statement"
        | "for_in_statement"
        | "for_expression"
        | "catch_clause"
        | "match_arm" => true,
        _ => false,
    })
}

fn binding(node: Node<'_>, spec: &LanguageSpec, source: &str) -> Option<Binding> {
    let mut pattern = node;
    let mut parent = node.parent()?;
    while matches!(
        parent.kind(),
        "tuple_pattern"
            | "slice_pattern"
            | "array_pattern"
            | "object_pattern"
            | "mut_pattern"
            | "reference_pattern"
            | "tuple"
            | "pattern_list"
    ) {
        pattern = parent;
        parent = parent.parent()?;
    }
    let is = |key| parent.child_by_field_name(key) == Some(pattern);
    let outer = scope(parent, spec.language);
    let visibility = match parent.kind() {
        "let_declaration" if is("pattern") => {
            Visibility::Local(parent.end_byte()..outer?.end_byte())
        }
        "variable_declarator" | "assignment" if is("name") || is("left") => outer
            .map_or(Visibility::Module, |scope| {
                Visibility::Local(parent.end_byte()..scope.end_byte())
            }),
        "for_expression" | "for_in_statement" | "for_statement" if is("pattern") || is("left") => {
            Visibility::Local(parent.child_by_field_name("body")?.byte_range())
        }
        "parameters" | "formal_parameters" | "closure_parameters" | "lambda_parameters" => {
            Visibility::Local(pattern.end_byte()..outer?.end_byte())
        }
        "parameter"
        | "optional_parameter"
        | "required_parameter"
        | "default_parameter"
        | "typed_default_parameter"
        | "catch_clause"
        | "arrow_function"
            if is("pattern") || is("name") || is("parameter") =>
        {
            Visibility::Local(pattern.end_byte()..scope(pattern, spec.language)?.end_byte())
        }
        "typed_parameter" if parent.named_child(0) == Some(pattern) => {
            Visibility::Local(pattern.end_byte()..outer?.end_byte())
        }
        "field_declaration" | "public_field_definition" if is("name") => {
            Visibility::Member(owner(parent, source)?.to_owned())
        }
        kind if spec.units.is_unit(kind, true) && is("name") => {
            if let Some(scope) = outer {
                Visibility::Local(scope.byte_range())
            } else if let Some(owner) = owner(parent, source) {
                Visibility::Member(owner.to_owned())
            } else {
                Visibility::Module
            }
        }
        _ => return None,
    };
    let start = source
        .get(..node.start_byte())?
        .rfind('\n')
        .map_or(0, |i| i + 1);
    Some(Binding {
        line: node.start_position().row + 1,
        signature: source
            .get(start..)?
            .lines()
            .next()?
            .trim()
            .chars()
            .take(160)
            .collect(),
        visibility,
    })
}

fn import(node: Node<'_>, source: &str) -> Option<(String, String, String)> {
    let (module, name, alias) = match node.kind() {
        "import_specifier" => {
            let import = parents(node).find(|p| p.kind() == "import_statement")?;
            (
                field(import, "source", source)?.trim_matches(['\'', '"']),
                field(node, "name", source)?,
                field(node, "alias", source),
            )
        }
        "aliased_import" | "dotted_name" if node.parent()?.kind() == "import_from_statement" => {
            let parent = node.parent()?;
            if parent.child_by_field_name("module_name") == Some(node) {
                return None;
            }
            (
                field(parent, "module_name", source)?,
                field(node, "name", source).unwrap_or(&source[node.byte_range()]),
                field(node, "alias", source),
            )
        }
        "identifier" | "use_as_clause" if node.parent()?.kind() == "use_list" => {
            let list = node.parent()?;
            let path = list.parent()?.child_by_field_name("path")?;
            let name = if node.kind() == "use_as_clause" {
                field(node, "path", source)?
            } else {
                source.get(node.byte_range())?
            };
            (
                source.get(path.byte_range())?,
                name,
                field(node, "alias", source),
            )
        }
        "use_declaration" => {
            let path = field(node, "argument", source)?;
            if path.contains('{') {
                return None;
            }
            let (full, alias) = path
                .split_once(" as ")
                .map_or((path, None), |(name, alias)| (name, Some(alias)));
            let (module, name) = full.rsplit_once("::")?;
            (module, name, alias)
        }
        _ => return None,
    };
    let module = match node.kind() {
        "import_specifier" => module.to_owned(),
        "aliased_import" | "dotted_name" => module.trim_start_matches('.').replace('.', "/"),
        _ => module.trim_start_matches("crate::").replace("::", "/"),
    };
    Some((alias.unwrap_or(name).to_owned(), name.to_owned(), module))
}

impl Index {
    fn build(tree: &Tree, source: &str, spec: &LanguageSpec) -> Self {
        let mut index = Self::default();
        let mut cursor = tree.walk();
        loop {
            let node = cursor.node();
            if identifier(node.kind())
                && let Some(binding) = binding(node, spec, source)
            {
                index
                    .names
                    .entry(source[node.byte_range()].to_owned())
                    .or_default()
                    .push(binding);
            }
            if let Some((alias, name, module)) = import(node, source) {
                index.imports.insert(alias, (name, module));
            }
            if cursor.goto_first_child() {
                continue;
            }
            while !cursor.goto_next_sibling() {
                if !cursor.goto_parent() {
                    return index;
                }
            }
        }
    }

    fn bindings(&self, name: &str) -> impl Iterator<Item = &Binding> {
        self.names.get(name).into_iter().flatten()
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
enum Module {
    Relative(String),
    Named(String),
}

impl Module {
    fn from_import(path: &RelativePath, module: &str) -> Self {
        if !module.starts_with("./") && !module.starts_with("../") {
            return Self::Named(module.to_owned());
        }
        let base = path.as_str().rsplit_once('/').map_or("", |(dir, _)| dir);
        let parts = base
            .split('/')
            .chain(module.split('/'))
            .fold(Vec::new(), |mut parts, part| {
                match part {
                    "" | "." => {}
                    ".." => {
                        parts.pop();
                    }
                    _ => parts.push(part),
                }
                parts
            });
        let joined = parts.join("/");
        let stem = if LanguageSpec::for_path(&joined).is_some() {
            joined
                .rsplit_once('.')
                .map_or(joined.as_str(), |(stem, _)| stem)
        } else {
            &joined
        };
        Self::Relative(stem.to_owned())
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
enum Access {
    Plain,
    Imported(Module),
    Qualified(String),
    UnknownReceiver,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct Lookup {
    pub name: String,
    pub language: Language,
    access: Access,
}

impl Lookup {
    pub fn compatible(&self, language: Language) -> bool {
        use Language::{JavaScript, Tsx, TypeScript};
        self.language == language
            || matches!(
                (self.language, language),
                (JavaScript | Tsx | TypeScript, JavaScript | Tsx | TypeScript)
            )
    }

    pub fn matches_path(&self, path: &RelativePath) -> bool {
        match &self.access {
            Access::Imported(module) => {
                let stem = path
                    .as_str()
                    .rsplit_once('.')
                    .map_or(path.as_str(), |(stem, _)| stem);
                let matches = |candidate: &str| match module {
                    Module::Relative(path) => candidate == path,
                    Module::Named(name) => {
                        candidate == name
                            || candidate
                                .strip_suffix(name)
                                .is_some_and(|prefix| prefix.ends_with('/'))
                    }
                };
                matches(stem)
                    || stem
                        .strip_suffix("/index")
                        .or_else(|| stem.strip_suffix("/mod"))
                        .is_some_and(matches)
            }
            Access::Plain | Access::Qualified(_) | Access::UnknownReceiver => true,
        }
    }

    fn targets(&self, path: &RelativePath, index: &Index) -> Vec<Target> {
        index
            .bindings(&self.name)
            .filter(|binding| match (&self.access, &binding.visibility) {
                (Access::Plain | Access::Imported(_), Visibility::Module)
                | (Access::UnknownReceiver, Visibility::Member(_)) => true,
                (Access::Qualified(want), Visibility::Member(actual)) => want == actual,
                _ => false,
            })
            .map(|binding| binding.target(path))
            .collect()
    }

    pub fn finish(self, targets: Vec<Target>) -> Resolution {
        if let [only] = targets.as_slice()
            && matches!(self.access, Access::Imported(_) | Access::Qualified(_))
        {
            Resolution::Jump {
                target: only.clone(),
            }
        } else {
            Resolution::Candidates {
                name: self.name,
                targets,
            }
        }
    }

    pub fn in_blob(&self, path: &RelativePath, source: &str) -> Vec<Target> {
        let Some(spec) = LanguageSpec::for_path(path.as_str()) else {
            return Vec::new();
        };
        let doc = StrDoc::new(source, spec.grammar);
        self.targets(path, &Index::build(&doc.tree, source, spec))
    }
}

impl Binding {
    fn target(&self, path: &RelativePath) -> Target {
        Target {
            path: path.clone(),
            line: self.line,
            signature: self.signature.clone(),
        }
    }
}

impl Parsed {
    fn index(&self) -> &Index {
        self.definitions
            .get_or_init(|| Index::build(&self.tree, &self.source, self.language))
    }

    fn token(&self, line: NonZeroUsize, column: usize) -> Option<Node<'_>> {
        let row = line.get() - 1;
        let text = self.source.lines().nth(row)?;
        let byte = text.char_indices().nth(column)?.0;
        let point = Point::new(row, byte);
        let node = self
            .tree
            .root_node()
            .descendant_for_point_range(point, point)?;
        identifier(node.kind()).then_some(node)
    }
}

fn access(node: Node<'_>, source: &str) -> Option<Access> {
    let parent = node.parent()?;
    let field_name = match parent.kind() {
        "field_expression" if parent.child_by_field_name("field") == Some(node) => "value",
        "member_expression" if parent.child_by_field_name("property") == Some(node) => "object",
        "attribute" if parent.child_by_field_name("attribute") == Some(node) => "object",
        "scoped_identifier" if parent.child_by_field_name("name") == Some(node) => "path",
        _ => return None,
    };
    let receiver = field(parent, field_name, source)?;
    Some(match receiver {
        "self" | "Self" | "this" => owner(node, source).map_or(Access::UnknownReceiver, |name| {
            Access::Qualified(name.to_owned())
        }),
        name if name.chars().next().is_some_and(char::is_uppercase) => {
            Access::Qualified(name.to_owned())
        }
        _ => Access::UnknownReceiver,
    })
}

pub enum Found {
    Here(Resolution),
    Elsewhere(Lookup),
}

impl PreparedReview {
    pub fn definition(
        &self,
        path: &RelativePath,
        side: Side,
        line: NonZeroUsize,
        column: usize,
    ) -> Option<Found> {
        let files = || {
            self.files.iter().filter_map(|file| match file {
                PreparedFile::Supported {
                    path,
                    before,
                    after,
                    ..
                } => Some((
                    path,
                    match side {
                        Side::Old => before.as_ref(),
                        Side::New => after.as_ref(),
                    },
                )),
                PreparedFile::Unsupported { .. } => None,
            })
        };
        let (_, parsed) = files().find(|(candidate, _)| *candidate == path)?;
        parsed.find(path, line, column, files())
    }
}

impl Parsed {
    fn find<'a>(
        &self,
        path: &RelativePath,
        line: NonZeroUsize,
        column: usize,
        files: impl Iterator<Item = (&'a RelativePath, &'a Self)>,
    ) -> Option<Found> {
        let parsed = self;
        let token = parsed.token(line, column)?;
        let name = &parsed.source[token.byte_range()];
        let index = parsed.index();
        let direct = |target| Some(Found::Here(Resolution::Jump { target }));
        let (name, access) = if let Some(access) = access(token, &parsed.source) {
            (name.to_owned(), access)
        } else {
            // A rebinding does not shadow its own initializer. Of the containing
            // scopes, prefer the innermost, then the latest visible declaration.
            let closest = index
                .bindings(name)
                .filter_map(|binding| match &binding.visibility {
                    Visibility::Local(range) if range.contains(&token.start_byte()) => {
                        Some(((range.end, std::cmp::Reverse(range.start)), binding))
                    }
                    _ => None,
                })
                .min_by_key(|(rank, _)| *rank);
            if let Some((_, binding)) = closest {
                return direct(binding.target(path));
            }
            if let Some((original, module)) = index.imports.get(name) {
                (
                    original.clone(),
                    Access::Imported(Module::from_import(path, module)),
                )
            } else {
                (name.to_owned(), Access::Plain)
            }
        };
        let lookup = Lookup {
            name,
            access,
            language: parsed.language.language,
        };
        let here = lookup.targets(path, index);
        if let [only] = here.as_slice()
            && matches!(lookup.access, Access::Plain | Access::Qualified(_))
        {
            return direct(only.clone());
        }
        let results = here
            .into_iter()
            .chain(
                files
                    .filter(|(other, source)| {
                        *other != path
                            && lookup.compatible(source.language.language)
                            && lookup.matches_path(other)
                    })
                    .flat_map(|(other, source)| lookup.targets(other, source.index())),
            )
            .collect::<Vec<_>>();
        Some(if results.is_empty() {
            Found::Elsewhere(lookup)
        } else {
            Found::Here(lookup.finish(results))
        })
    }
}

impl super::SourceFile {
    pub fn definition(
        &self,
        path: &RelativePath,
        line: NonZeroUsize,
        column: usize,
    ) -> Option<Found> {
        self.0
            .as_ref()?
            .find(path, line, column, std::iter::empty())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{file_role::FileRole, types::FilePair};

    fn file(path: &str, text: &str) -> FilePair {
        FilePair {
            path: RelativePath::parse(path).unwrap(),
            role: FileRole::Source,
            old_text: String::new(),
            new_text: text.to_owned(),
        }
    }

    fn resolve(files: &[FilePair], side: Side, line: usize, word: &str) -> Resolution {
        let source = &files[0];
        let text = match side {
            Side::New => &source.new_text,
            Side::Old => &source.old_text,
        };
        let row = text.lines().nth(line - 1).unwrap();
        let column = row[..row.rfind(word).unwrap()].chars().count();
        match PreparedReview::new(files).definition(
            &source.path,
            side,
            NonZeroUsize::new(line).unwrap(),
            column,
        ) {
            Some(Found::Here(result)) => result,
            _ => panic!("unresolved: {word} on line {line}"),
        }
    }

    fn jump(files: &[FilePair], side: Side, line: usize, word: &str) -> Target {
        let Resolution::Jump { target } = resolve(files, side, line, word) else {
            panic!("ambiguous: {word}")
        };
        target
    }

    #[test]
    fn rust_bindings_follow_scope_over_initializer_shadowing_and_unicode() {
        let files = [file(
            "src/a.rs",
            "fn work(x: i32) {\n    let x = x + 1;\n    { let x = 2;\n        send(x); }\n    let café = x;\n    send(café, x);\n}",
        )];
        for (line, word, expected) in [
            (2, "x", 1),
            (4, "x", 3),
            (5, "x", 2),
            (6, "x", 2),
            (6, "café", 5),
        ] {
            assert_eq!(jump(&files, Side::New, line, word).line, expected);
        }
    }

    #[test]
    fn uses_the_correct_revision_and_receiver() {
        let files = [FilePair {
            old_text: "fn work() {\n run();\n}\nfn run() {}".into(),
            ..file(
                "a.rs",
                "impl A {\n fn run(&self) {}\n fn work(&self) { self.run(); }\n}\nimpl B {\n fn run(&self) {}\n}\nfn other(x: A) { x.run(); }",
            )
        }];
        assert_eq!(jump(&files, Side::Old, 2, "run").line, 4);
        assert_eq!(jump(&files, Side::New, 3, "run").line, 2);
        let Resolution::Candidates { targets, .. } = resolve(&files, Side::New, 8, "run") else {
            panic!("receiver needs types")
        };
        assert_eq!(targets.iter().map(|t| t.line).collect::<Vec<_>>(), [2, 6]);
    }

    #[test]
    fn functions_and_locals_in_script_languages() {
        for (path, text) in [
            (
                "a.ts",
                "function work(x: number) {\n const v = x;\n return v;\n}",
            ),
            ("a.js", "function work(x) {\n const v = x;\n return v;\n}"),
            ("a.py", "def work(x):\n    v = x\n    return v"),
        ] {
            let files = [file(path, text)];
            assert_eq!(jump(&files, Side::New, 2, "x").line, 1);
            assert_eq!(jump(&files, Side::New, 3, "v").line, 2);
        }
    }

    #[test]
    fn explicit_imports_resolve_aliases_even_with_duplicate_names() {
        for (path, text, source, other, decl) in [
            (
                "src/a.ts",
                "import { run as go } from './tools';\ngo();",
                "src/tools.ts",
                "other/tools.ts",
                "export function run() {}",
            ),
            (
                "src/dir/a.ts",
                "import { run as go } from '../tools.js';\ngo();",
                "src/tools.ts",
                "third/tools.ts",
                "export function run() {}",
            ),
            (
                "src/a.rs",
                "use crate::tools::{xyz, run as go};\nfn work(){go();}",
                "src/tools.rs",
                "src/other.rs",
                "pub fn run(){}",
            ),
            (
                "a.py",
                "from tools import run as go\ngo()",
                "tools.py",
                "other.py",
                "def run(): pass",
            ),
            (
                "src/a.rs",
                "use crate::tools::run as go;\nfn work(){go();}",
                "src/tools.rs",
                "src/other.rs",
                "pub fn run(){}",
            ),
        ] {
            let files = [file(path, text), file(other, decl), file(source, decl)];
            // An explicit import wins over unrelated homonyms.
            assert_eq!(jump(&files, Side::New, 2, "go").path.as_str(), source);
        }
    }
}
