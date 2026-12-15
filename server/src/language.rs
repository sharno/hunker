use ast_grep_language::SupportLang;

/// A language Hunker can parse with a bundled Tree-sitter grammar.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Language {
    TypeScript,
    Tsx,
    JavaScript,
    Python,
    Rust,
    Hcl,
}

/// The Tree-sitter node kinds that form a language's semantic units. Each
/// grammar names its nodes differently, and a kind in one grammar can mean
/// something unrelated in another (Python's `attribute` is `a.b`), so every
/// language owns its table.
#[derive(Debug)]
pub struct UnitKinds {
    /// Units wherever the walk reaches them.
    pub declarations: &'static [&'static str],
    /// Units only inside a container, such as methods.
    pub members: &'static [&'static str],
    /// Units whose children are walked for members.
    pub containers: &'static [&'static str],
    /// Siblings that annotate the unit after them, such as Rust attributes
    /// and TypeScript decorators. They join that unit's range and
    /// fingerprint instead of standing alone.
    pub annotations: &'static [&'static str],
}

impl UnitKinds {
    pub fn is_unit(&self, kind: &str, inside_container: bool) -> bool {
        self.declarations.contains(&kind) || (inside_container && self.members.contains(&kind))
    }

    pub fn is_container(&self, kind: &str) -> bool {
        self.containers.contains(&kind)
    }

    pub fn is_annotation(&self, kind: &str) -> bool {
        self.annotations.contains(&kind)
    }
}

const ECMASCRIPT_UNITS: UnitKinds = UnitKinds {
    declarations: &[
        "abstract_class_declaration",
        "class_declaration",
        "enum_declaration",
        "function_declaration",
        "generator_function_declaration",
        "interface_declaration",
        "lexical_declaration",
        "type_alias_declaration",
        "variable_declaration",
    ],
    members: &[
        "abstract_method_signature",
        "method_definition",
        "method_signature",
        "public_field_definition",
        "field_definition",
    ],
    containers: &[
        "abstract_class_declaration",
        "class_declaration",
        "interface_declaration",
    ],
    annotations: &["decorator"],
};

#[derive(Debug)]
pub struct LanguageSpec {
    pub language: Language,
    pub grammar: SupportLang,
    pub name: &'static str,
    pub units: UnitKinds,
    extensions: &'static [&'static str],
}

pub const LANGUAGES: [LanguageSpec; 6] = [
    LanguageSpec {
        language: Language::TypeScript,
        grammar: SupportLang::TypeScript,
        name: "TypeScript",
        units: ECMASCRIPT_UNITS,
        extensions: &["ts", "mts", "cts"],
    },
    LanguageSpec {
        language: Language::Tsx,
        grammar: SupportLang::Tsx,
        name: "TSX",
        units: ECMASCRIPT_UNITS,
        extensions: &["tsx"],
    },
    LanguageSpec {
        language: Language::JavaScript,
        grammar: SupportLang::JavaScript,
        name: "JavaScript",
        units: ECMASCRIPT_UNITS,
        extensions: &["js", "jsx", "mjs", "cjs"],
    },
    LanguageSpec {
        language: Language::Python,
        grammar: SupportLang::Python,
        name: "Python",
        units: UnitKinds {
            declarations: &[
                "assignment",
                "class_definition",
                "decorated_definition",
                "function_definition",
            ],
            members: &["decorated_definition", "function_definition"],
            containers: &["class_definition"],
            // Python wraps decorators and their definition in one
            // `decorated_definition` node.
            annotations: &[],
        },
        extensions: &["py", "pyi"],
    },
    LanguageSpec {
        language: Language::Rust,
        grammar: SupportLang::Rust,
        name: "Rust",
        units: UnitKinds {
            declarations: &[
                "const_item",
                "enum_item",
                "foreign_mod_item",
                "function_item",
                "function_signature_item",
                "impl_item",
                "macro_definition",
                "mod_item",
                "static_item",
                "struct_item",
                "trait_item",
                "type_item",
                "union_item",
            ],
            members: &[
                "associated_type",
                "const_item",
                "function_item",
                "function_signature_item",
                "type_item",
            ],
            containers: &["impl_item", "mod_item", "trait_item"],
            annotations: &["attribute_item"],
        },
        extensions: &["rs"],
    },
    LanguageSpec {
        language: Language::Hcl,
        grammar: SupportLang::Hcl,
        name: "OpenTofu / HCL",
        units: UnitKinds {
            declarations: &["attribute", "block"],
            members: &["attribute", "block"],
            containers: &["block"],
            annotations: &[],
        },
        extensions: &["hcl", "tf", "tfvars", "tofu"],
    },
];

impl LanguageSpec {
    pub fn for_path(path: &str) -> Option<&'static Self> {
        let (_, extension) = path.rsplit_once('.')?;
        let extension = extension.to_ascii_lowercase();
        LANGUAGES
            .iter()
            .find(|spec| spec.extensions.contains(&extension.as_str()))
    }
}

/// "JavaScript, TypeScript, …" for user-facing messages, derived from the table.
pub fn supported_names() -> String {
    LANGUAGES
        .iter()
        .map(|spec| spec.name)
        .collect::<Vec<_>>()
        .join(", ")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_languages_from_the_extension_table() {
        assert_eq!(
            LanguageSpec::for_path("infra/main.TF").map(|spec| spec.language),
            Some(Language::Hcl)
        );
        assert_eq!(
            LanguageSpec::for_path("src/app.tsx").map(|spec| spec.language),
            Some(Language::Tsx)
        );
        assert!(LanguageSpec::for_path("README").is_none());
        assert!(LanguageSpec::for_path("notes.md").is_none());
    }
}
