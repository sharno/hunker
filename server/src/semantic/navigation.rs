//! Navigation hints from the same revision forest as hunk folding. Name
//! matches are candidates, not type resolution. They never hide a change.
use super::{
    Parsed, PreparedFile, PreparedReview, TreeState, identifier,
    signals::{Signal, Signals, declaration},
};
use crate::{
    diff::{PatchRow, patch_rows},
    file_role::FileRole,
    hunks,
    types::{FileChange, RelativePath, Side},
};
use serde::Serialize;
use std::collections::{BTreeMap, BTreeSet};

#[derive(Debug, Default, Serialize)]
pub struct Navigation {
    pub symbols: Vec<Symbol>,
    pub edits: Vec<Edit>,
    pub references: BTreeMap<String, Vec<Site>>,
    pub groups: Vec<Group>,
}

/// One concrete edit per configuration file or source file without a changed function.
/// Keep an old value only for an adjacent, one-for-one replacement.
#[derive(Debug, Serialize)]
pub struct Edit {
    pub location: Location,
    pub before: Option<String>,
    pub after: String,
}

fn preview(file: &FileChange, regions: Option<&hunks::Regions>) -> Option<Edit> {
    // A single removed line immediately followed by a single addition is a
    // replacement. Don't pair unrelated values across a hunk boundary.
    enum Prior<'a> {
        None,
        One(&'a str),
        Many,
    }
    let mut rows = patch_rows(&file.patch).peekable();
    let mut prior = Prior::None;
    while let Some(row) = rows.next() {
        let (new, after) = match row {
            PatchRow::Header | PatchRow::Context { .. } => {
                prior = Prior::None;
                continue;
            }
            PatchRow::Removed { text, .. } => {
                prior = match prior {
                    Prior::None => Prior::One(text.trim()),
                    Prior::One(_) | Prior::Many => Prior::Many,
                };
                continue;
            }
            PatchRow::Added { new, text } => (new, text.trim()),
        };
        let before = match prior {
            Prior::One(text) if !matches!(rows.peek(), Some(PatchRow::Added { .. })) => Some(text),
            Prior::None | Prior::One(_) | Prior::Many => None,
        };
        prior = Prior::None;
        if before != Some(after)
            && super::highlights::quotable(after)
            && !regions.is_some_and(|r| r.is_import(new) || r.is_test(new))
        {
            return Some(Edit {
                location: Location {
                    path: file.path.clone(),
                    side: Side::New,
                    line: new,
                },
                before: before
                    .filter(|line| !line.is_empty() && line.len() <= 300)
                    .map(str::to_owned),
                after: after.to_owned(),
            });
        }
    }
    None
}

#[derive(Debug, Serialize)]
pub struct Symbol {
    pub name: String,
    pub label: String,
    pub kind: Kind,
    pub location: Location,
    pub signals: Vec<Signal>,
    pub declaration: Option<Declaration>,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Declaration {
    pub header: String,
    pub previous: Option<String>,
    pub first_line: usize,
    pub last_line: usize,
}
#[derive(Debug, Serialize, PartialEq, Eq)]
pub enum Kind {
    Function,
    Type,
    Value,
}
#[derive(Debug, Serialize, Clone, PartialEq, Eq)]
pub struct Location {
    pub path: RelativePath,
    pub side: Side,
    pub line: usize,
}
#[derive(Debug, Serialize)]
pub struct Site {
    pub kind: Usage,
    pub location: Location,
    pub preview: String,
}
#[derive(Debug, Serialize, PartialEq, Eq)]
pub enum Usage {
    Call,
    Test,
    Reference,
    Definition,
}
#[derive(Debug, Serialize)]
pub struct Group {
    pub pattern: String,
    pub matches: Vec<Site>,
    pub exceptions: Vec<Site>,
}

struct Source<'a> {
    path: &'a RelativePath,
    role: FileRole,
    before: &'a Parsed,
    after: &'a Parsed,
    hunks: Vec<hunks::PatchHunk>,
}

impl PreparedReview {
    pub fn navigation(&self, changes: &[FileChange], signals: &Signals) -> Navigation {
        let patches = changes
            .iter()
            .map(|c| (&c.path, &c.patch))
            .collect::<BTreeMap<_, _>>();
        let files = self
            .files
            .iter()
            .filter_map(|file| match file {
                PreparedFile::Supported {
                    path,
                    role,
                    before,
                    after,
                } if !matches!(
                    role,
                    FileRole::Generated | FileRole::Vendored | FileRole::Lockfile
                ) && before.state == TreeState::Complete
                    && after.state == TreeState::Complete =>
                {
                    Some(Source {
                        path,
                        role: *role,
                        before,
                        after,
                        hunks: hunks::patch_hunks(patches.get(path)?),
                    })
                }
                PreparedFile::Supported { .. } | PreparedFile::Unsupported { .. } => None,
            })
            .collect::<Vec<_>>();
        let symbols = files
            .iter()
            .flat_map(|file| file.symbols(signals))
            .collect::<Vec<_>>();
        let names = symbols
            .iter()
            .map(|s| s.name.as_str())
            .collect::<BTreeSet<_>>();
        let mut references = BTreeMap::new();
        let mut edits = BTreeMap::new();
        for file in &files {
            file.index(&names, &mut references, &mut edits);
        }
        let regions = files
            .iter()
            .map(|file| (file.path, &file.after.regions))
            .collect::<BTreeMap<_, _>>();
        let functions = symbols
            .iter()
            .filter(|s| s.kind == Kind::Function)
            .map(|s| &s.location.path)
            .collect::<BTreeSet<_>>();
        let previews = changes
            .iter()
            .filter(|file| match file.role {
                FileRole::Config => true,
                FileRole::Source => !functions.contains(&file.path),
                FileRole::Docs
                | FileRole::Test
                | FileRole::Fixture
                | FileRole::Snapshot
                | FileRole::Generated
                | FileRole::Vendored
                | FileRole::Lockfile => false,
            })
            .filter_map(|file| preview(file, regions.get(&file.path).copied()))
            .collect();
        Navigation {
            symbols,
            edits: previews,
            references,
            groups: groups(edits),
        }
    }
}

// A family is one original callee. Keep divergent replacements visible.
type Edits = BTreeMap<String, BTreeMap<String, Vec<Site>>>;
fn groups(edits: Edits) -> Vec<Group> {
    edits
        .into_values()
        .filter_map(|mut variants| {
            let (pattern, size) = variants
                .iter()
                .map(|(key, sites)| (key.clone(), sites.len()))
                .max_by_key(|(_, count)| *count)?;
            if size < 2 || size * 2 <= variants.values().map(Vec::len).sum::<usize>() {
                return None;
            }
            let matches = variants.remove(&pattern)?;
            Some(Group {
                pattern,
                matches,
                exceptions: variants.into_values().flatten().collect(),
            })
        })
        .collect()
}

impl Source<'_> {
    fn symbols(&self, signals: &Signals) -> Vec<Symbol> {
        let changed = |side, parsed: &Parsed| {
            let lines = self
                .hunks
                .iter()
                .flat_map(|h| match side {
                    Side::Old => &h.lines.removed,
                    Side::New => &h.lines.added,
                })
                .copied()
                .collect::<BTreeSet<_>>();
            parsed
                .units
                .iter()
                .filter_map(|unit| {
                    let line = *lines
                        .range(unit.range.start_line..=unit.range.end_line)
                        .next()?;
                    let kind = if unit.callable {
                        Kind::Function
                    } else if matches!(
                        unit.kind.as_str(),
                        "struct_item"
                            | "trait_item"
                            | "type_item"
                            | "associated_type"
                            | "decorated_definition"
                            | "enum_item"
                            | "union_item"
                            | "class_definition"
                            | "class_declaration"
                            | "abstract_class_declaration"
                            | "interface_declaration"
                            | "type_alias_declaration"
                            | "enum_declaration"
                    ) {
                        Kind::Type
                    } else if matches!(unit.kind.as_str(), "impl_item" | "mod_item") {
                        return None;
                    } else {
                        Kind::Value
                    };
                    let label = unit.qualified();
                    let declaration = match kind {
                        Kind::Value => None,
                        Kind::Type | Kind::Function => {
                            declaration(parsed, unit).map(|header| Declaration {
                                header,
                                previous: None,
                                first_line: unit.range.start_line,
                                last_line: unit.range.end_line,
                            })
                        }
                    };
                    Some(Symbol {
                        declaration,
                        signals: signals.of(self.path, side, &label),
                        name: unit.label.clone(),
                        label,
                        kind,
                        location: Location {
                            path: self.path.clone(),
                            line,
                            side,
                        },
                    })
                })
                .collect::<Vec<_>>()
        };
        let new = changed(Side::New, self.after);
        let old = changed(Side::Old, self.before);
        // Pair only unambiguous declarations. An edit that only deletes
        // lines has no new-side jump target, so keep its base-side row.
        let count = |symbols: &[Symbol]| {
            symbols.iter().fold(BTreeMap::new(), |mut counts, symbol| {
                *counts.entry(symbol.label.clone()).or_insert(0usize) += 1;
                counts
            })
        };
        let current = count(&new);
        let prior = count(&old);
        let headers = old
            .iter()
            .filter_map(|symbol| {
                let header = &symbol.declaration.as_ref()?.header;
                Some((symbol.label.as_str(), header))
            })
            .collect::<BTreeMap<_, _>>();
        let paired = new
            .into_iter()
            .map(|symbol| {
                let declaration = symbol.declaration.map(|decl| {
                    let previous = headers
                        .get(symbol.label.as_str())
                        .filter(|header| {
                            current.get(&symbol.label) == Some(&1)
                                && prior.get(&symbol.label) == Some(&1)
                                && **header != &decl.header
                        })
                        .map(|header| (*header).clone());
                    Declaration { previous, ..decl }
                });
                Symbol {
                    declaration,
                    ..symbol
                }
            })
            .collect::<Vec<_>>();
        paired
            .into_iter()
            .chain(old.into_iter().filter(|s| !current.contains_key(&s.label)))
            .collect()
    }

    fn index(
        &self,
        names: &BTreeSet<&str>,
        references: &mut BTreeMap<String, Vec<Site>>,
        edits: &mut Edits,
    ) {
        let lines = self.after.source.lines().collect::<Vec<_>>();
        let old_lines = self.before.source.lines().collect::<Vec<_>>();
        let site = |kind, line: usize| Site {
            kind,
            location: Location {
                path: self.path.clone(),
                side: Side::New,
                line,
            },
            preview: lines
                .get(line - 1)
                .map_or_else(String::new, |text| text.trim().chars().take(160).collect()),
        };
        let mut seen = BTreeSet::new();
        let mut cursor = self.after.tree.walk();
        loop {
            let node = cursor.node();
            if identifier(node.kind()) {
                let name = &self.after.source[node.byte_range()];
                let line = node.start_position().row + 1;
                if names.contains(name) && seen.insert((name, line)) {
                    let is_definition = node.parent().is_some_and(|parent| {
                        parent.child_by_field_name("name") == Some(node)
                            && (self.after.language.units.is_unit(parent.kind(), true)
                                || parent.kind() == "variable_declarator")
                    });
                    let test = self.role == FileRole::Test || self.after.regions.is_test(line);
                    let kind = if is_definition {
                        Usage::Definition
                    } else if test {
                        Usage::Test
                    } else if self.after.source[node.end_byte()..]
                        .trim_start()
                        .starts_with('(')
                    {
                        Usage::Call
                    } else {
                        Usage::Reference
                    };
                    references
                        .entry(name.to_owned())
                        .or_default()
                        .push(site(kind, line));
                }
            }
            if cursor.goto_first_child() {
                continue;
            }
            while !cursor.goto_next_sibling() {
                if !cursor.goto_parent() {
                    self.edits(&old_lines, &lines, edits, site);
                    return;
                }
            }
        }
    }

    fn edits(
        &self,
        old: &[&str],
        new: &[&str],
        edits: &mut Edits,
        site: impl Fn(Usage, usize) -> Site,
    ) {
        for hunk in &self.hunks {
            // Never zip unequal runs: that can invent relationships across insertions.
            if hunk.lines.removed.len() != hunk.lines.added.len() {
                continue;
            }
            for (&before, &after) in hunk.lines.removed.iter().zip(&hunk.lines.added) {
                let (Some(left), Some(right)) = (old.get(before - 1), new.get(after - 1)) else {
                    continue;
                };
                if let Some((family, pattern)) = call_change(left, right) {
                    edits
                        .entry(family)
                        .or_default()
                        .entry(pattern)
                        .or_default()
                        .push(site(Usage::Call, after));
                }
            }
        }
    }
}

/// Compare single-line calls. Unchanged arguments can differ across call
/// sites. Insertions/removals are grouped by callee, arity and position.
fn call_change(left: &str, right: &str) -> Option<(String, String)> {
    fn call(text: &str) -> Option<(&str, Vec<&str>)> {
        let (prefix, tail) = text.trim().split_once('(')?;
        if prefix.contains(['"', '\'', '/', '#'])
            || prefix.starts_with("--")
            || prefix
                .split_whitespace()
                .any(|word| matches!(word, "fn" | "function" | "def" | "func" | "class"))
        {
            return None;
        }
        let name = prefix
            .rsplit(|c: char| !c.is_alphanumeric() && c != '_')
            .next()?;
        if name.is_empty() || matches!(name, "if" | "for" | "while" | "switch" | "match") {
            return None;
        }
        let (args, _) = tail.rsplit_once(')')?;
        if args.contains(['(', ')', '[', ']', '{', '}', '"', '\'', '<', '>']) {
            return None;
        }
        Some((
            name,
            args.split(',')
                .map(str::trim)
                .filter(|a| !a.is_empty())
                .collect(),
        ))
    }
    let (from, old) = call(left)?;
    let (to, new) = call(right)?;
    let pattern = if from == to {
        let (short, long, verb) = match old.len().cmp(&new.len()) {
            std::cmp::Ordering::Less => (&old, &new, "add"),
            std::cmp::Ordering::Greater => (&new, &old, "remove"),
            std::cmp::Ordering::Equal => return None,
        };
        let index = short.iter().zip(long).take_while(|(a, b)| a == b).count();
        if short[index..] != long[index + long.len() - short.len()..] {
            return None;
        }
        format!(
            "{from} · {verb} {} at argument {}",
            long.len() - short.len(),
            index + 1
        )
    } else {
        format!("{from} → {to}")
    };
    Some((from.into(), pattern))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::types::{FilePair, FileStatus};

    #[test]
    fn outline_keeps_types_and_multiline_signatures_without_function_bodies() {
        let headers = |name: &str, source: &str| {
            let parsed = super::super::parse_units(
                crate::language::LanguageSpec::for_path(name).unwrap(),
                source,
            );
            parsed
                .units
                .iter()
                .filter_map(|unit| declaration(&parsed, unit))
                .collect::<Vec<_>>()
        };
        assert_eq!(
            headers(
                "file.rs",
                "struct Row {\n/// stable ID\nid: u32,\n}\npub async fn read(\n id: u32\n) -> Row { lookup(id) }"
            ),
            [
                "struct Row { id: u32, }",
                "pub async fn read(\n id: u32\n) -> Row"
            ]
        );
        assert_eq!(
            headers("file.ts", "const read = (id: number) => lookup(id);"),
            ["const read = (id: number) =>"]
        );
        assert_eq!(
            headers(
                "file.py",
                "@external\ndef read(key):\n    return lookup(key)"
            ),
            ["@external\ndef read(key):"]
        );
    }

    #[test]
    fn previews_pair_only_adjacent_edits_and_skip_generated_files() {
        let change = |name, role, patch: &str| FileChange {
            path: RelativePath::parse(name).unwrap(),
            status: FileStatus::Modified,
            role,
            patch: patch.into(),
            additions: 1,
            deletions: 1,
        };
        let patch = "@@ -3,2 +8,2 @@\n image:\n-  tag: v1\n+  tag: v2";
        let review = PreparedReview::new(&[]);
        let nav = review.navigation(
            &[
                change("values.yaml", FileRole::Config, patch),
                change("vendor/values.yaml", FileRole::Generated, patch),
                change("values.test.yaml", FileRole::Test, patch),
                change(
                    "settings.toml",
                    FileRole::Config,
                    "@@ -1 +1,0 @@\n-old = 1\n@@ -8,0 +9 @@\n+other = 2",
                ),
                change("a.yaml", FileRole::Config, "@@ -1 +1 @@\n- x: 2\n+   x: 2"),
            ],
            &Signals::default(),
        );
        assert_eq!(nav.edits.len(), 2);
        let first = nav.edits.first().unwrap();
        assert_eq!(first.location.line, 9);
        assert_eq!(first.before.as_deref(), Some("tag: v1"));
        assert_eq!(first.after, "tag: v2");
        assert_eq!(nav.edits.last().unwrap().before, None);
    }

    #[test]
    fn class_field_arrows_have_signatures_and_are_not_duplicated_as_file_edits() {
        let path = RelativePath::parse("service.ts").unwrap();
        let role = FileRole::Source;
        let source = "class Service { private static run = async <T>(x: T) => { return x; }; }";
        let review = PreparedReview::new(&[FilePair {
            path: path.clone(),
            role,
            old_text: String::new(),
            new_text: source.into(),
        }]);
        let nav = review.navigation(
            &[FileChange {
                path,
                role,
                status: FileStatus::Added,
                additions: 1,
                deletions: 0,
                patch: format!("@@ -0,0 +1 @@\n+{source}"),
            }],
            &Signals::default(),
        );
        let function = nav
            .symbols
            .iter()
            .find(|symbol| symbol.kind == Kind::Function)
            .unwrap();
        assert_eq!(function.label, "Service::run");
        assert_eq!(
            function.declaration.as_ref().unwrap().header,
            "private static run = async <T>(x: T) =>"
        );
        assert!(nav.edits.is_empty());
    }

    #[test]
    fn ignores_declarations_and_ambiguous_edits() {
        assert!(call_change("fn load(x:i32) {}", "fn fetch(x:i32) {}").is_none());
        assert!(call_change("// load(a)", "// fetch(a)").is_none());
        assert!(call_change("load(a, b)", "load(b, a, c)").is_none());
        assert_eq!(
            call_change("load(a,b)", "load(a)").unwrap().1,
            "load · remove 1 at argument 2"
        );
    }

    #[test]
    fn indexes_symbols_and_marks_outliers_without_hiding_any_sites() {
        let path = RelativePath::parse("src/lib.rs").unwrap();
        let old = "fn load(x:i32) {}\nfn call(){\n load(1);\n load(2);\n load(3);\n}\n#[test]\nfn checks(){fetch(1);}";
        let new = old
            .replace("fn load", "fn fetch")
            .replace(" load(", " fetch(")
            .replace("fetch(3)", "special(3)");
        let prepared = PreparedReview::new(&[FilePair {
            path: path.clone(),
            role: FileRole::Source,
            old_text: old.into(),
            new_text: new.clone(),
        }]);
        let unified = similar::TextDiff::from_lines(old, &new)
            .unified_diff()
            .to_string();
        let result = prepared.navigation(
            &[FileChange {
                path,
                status: FileStatus::Modified,
                role: FileRole::Source,
                patch: unified,
                additions: 4,
                deletions: 4,
            }],
            &Signals::default(),
        );
        assert!(
            result
                .symbols
                .iter()
                .any(|s| s.name == "fetch" && s.kind == Kind::Function)
        );
        assert!(
            result.references["fetch"]
                .iter()
                .any(|s| s.kind == Usage::Test)
        );
        assert_eq!(result.groups.len(), 1);
        assert_eq!(result.groups[0].matches.len(), 2);
        assert_eq!(result.groups[0].exceptions[0].location.line, 5);
        assert_eq!(
            call_change("load(a)", "load(ctx, a)").unwrap().1,
            "load · add 1 at argument 1"
        );
    }
}
