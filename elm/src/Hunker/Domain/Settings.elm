module Hunker.Domain.Settings exposing
    ( AnalysisOptions
    , Change(..)
    , Choice
    , Feature(..)
    , HighlightModel(..)
    , InlineDiffMode(..)
    , ReviewScope(..)
    , Select
    , Settings
    , SettingsDocument
    , Toggle(..)
    , ViewMode(..)
    , Visibility(..)
    , Whitespace(..)
    , analysisOptions
    , apply
    , decoder
    , documentDecoder
    , encode
    , foldingToggles
    , highlightModelKey
    , highlightSelect
    , inlineDiffModeToString
    , inlineSelect
    , layoutSelect
    , requestsAnalysis
    , roleToggles
    , roleVisibility
    , scopeSelect
    , toggleChange
    , toggleIsOn
    , toggleLabel
    )

import Hunker.Decode exposing (andMap)
import Hunker.Domain.FileRole as FileRole exposing (FileRole)
import Json.Decode as Decode exposing (Decoder)
import Json.Encode as Encode


type ReviewScope
    = OneFile
    | FullDiff


type ViewMode
    = Unified
    | Split


type HighlightModel
    = Qwen2B
    | Qwen4B


type InlineDiffMode
    = Token
    | Character
    | InlineOff


type Whitespace
    = IgnoreWhitespace
    | ShowWhitespace


type Feature
    = Enabled
    | Disabled


type Visibility
    = Expanded
    | Collapsed


type alias Settings =
    { repositoriesRoot : String
    , cacheRoot : String
    , reviewScope : ReviewScope
    , viewMode : ViewMode
    , whitespace : Whitespace
    , semantic : Feature
    , collapseTestHunks : Feature
    , collapseImportHunks : Feature
    , collapseFormatting : Feature
    , collapseMoves : Feature
    , inlineDiffMode : InlineDiffMode
    , highlightModel : Maybe HighlightModel
    , syntaxHighlighting : Feature
    , diffColors : Feature
    , collapsedRoles : List FileRole
    , sidebar : Visibility
    , gitHubReviews : Feature
    , topBar : Visibility
    }


type alias SettingsDocument =
    { settings : Settings
    , configPath : String
    }


{-| Every settings edit, from any page. `apply` is the only interpreter, so
pages describe intent instead of rewriting the settings record.
-}
type Change
    = SetRepositoriesRoot String
    | SetCacheRoot String
    | SetReviewScope ReviewScope
    | SetViewMode ViewMode
    | SetWhitespace Whitespace
    | SetSemantic Feature
    | SetCollapseTestHunks Feature
    | SetCollapseImportHunks Feature
    | SetCollapseFormatting Feature
    | SetCollapseMoves Feature
    | SetInlineDiffMode InlineDiffMode
    | SetHighlightModel (Maybe HighlightModel)
    | SetSyntaxHighlighting Feature
    | SetDiffColors Feature
    | SetRoleVisibility FileRole Visibility
    | SetSidebar Visibility
    | SetGitHubReviews Feature
    | SetTopBar Visibility


apply : Change -> Settings -> Settings
apply change settings =
    case change of
        SetRepositoriesRoot value ->
            { settings | repositoriesRoot = value }

        SetCacheRoot value ->
            { settings | cacheRoot = value }

        SetReviewScope value ->
            { settings | reviewScope = value }

        SetViewMode value ->
            { settings | viewMode = value }

        SetWhitespace value ->
            { settings | whitespace = value }

        SetSemantic value ->
            { settings | semantic = value }

        SetCollapseTestHunks value ->
            { settings | collapseTestHunks = value }

        SetCollapseImportHunks value ->
            { settings | collapseImportHunks = value }

        SetCollapseFormatting value ->
            { settings | collapseFormatting = value }

        SetCollapseMoves value ->
            { settings | collapseMoves = value }

        SetHighlightModel value ->
            { settings | highlightModel = value }

        SetInlineDiffMode value ->
            { settings | inlineDiffMode = value }

        SetSyntaxHighlighting value ->
            { settings | syntaxHighlighting = value }

        SetDiffColors value ->
            { settings | diffColors = value }

        SetRoleVisibility role visibility ->
            { settings
                | collapsedRoles =
                    -- Kept in the table's order so the saved list is stable.
                    List.filter
                        (\candidate ->
                            if candidate == role then
                                visibility == Collapsed

                            else
                                List.member candidate settings.collapsedRoles
                        )
                        FileRole.all
            }

        SetSidebar value ->
            { settings | sidebar = value }

        SetGitHubReviews value ->
            { settings | gitHubReviews = value }

        SetTopBar value ->
            { settings | topBar = value }


{-| The settings that select a server-side review analysis snapshot.
-}
type alias AnalysisOptions =
    { whitespace : Whitespace
    , semantic : Feature
    , testHunks : Feature
    , importHunks : Feature
    , formatting : Feature
    , moveHunks : Feature
    , syntax : Feature
    , inlineDiff : InlineDiffMode
    }


analysisOptions : Settings -> AnalysisOptions
analysisOptions settings =
    { whitespace = settings.whitespace
    , semantic = settings.semantic
    , testHunks = settings.collapseTestHunks
    , importHunks = settings.collapseImportHunks
    , formatting = settings.collapseFormatting
    , moveHunks = settings.collapseMoves

    -- Go to Definition needs the identifier spans even when colors are hidden.
    , syntax =
        if settings.semantic == Enabled then
            Enabled

        else
            settings.syntaxHighlighting
    , inlineDiff = settings.inlineDiffMode
    }


requestsAnalysis : AnalysisOptions -> Bool
requestsAnalysis options =
    List.member Enabled [ options.semantic, options.testHunks, options.importHunks, options.formatting, options.moveHunks, options.syntax ] || options.inlineDiff /= InlineOff



-- CONTROLS


{-| An on/off setting rendered as a checkbox.
-}
type Toggle
    = WhitespaceToggle
    | SemanticToggle
    | TestHunksToggle
    | ImportHunksToggle
    | FormattingToggle
    | MovesToggle
    | SyntaxToggle
    | DiffColorsToggle
    | SidebarToggle
    | ReviewsToggle
    | TopBarToggle
    | RoleToggle FileRole


foldingToggles : List Toggle
foldingToggles =
    [ TestHunksToggle, ImportHunksToggle, FormattingToggle, MovesToggle ]


{-| Whether panels of `role` start expanded or collapsed in a review.
-}
roleVisibility : Settings -> FileRole -> Visibility
roleVisibility settings role =
    if List.member role settings.collapsedRoles then
        Collapsed

    else
        Expanded


{-| One collapse switch per role, in the role table's order.
-}
roleToggles : List Toggle
roleToggles =
    List.map RoleToggle FileRole.all


toggleIsOn : Toggle -> Settings -> Bool
toggleIsOn control settings =
    case control of
        WhitespaceToggle ->
            settings.whitespace == IgnoreWhitespace

        SemanticToggle ->
            settings.semantic == Enabled

        TestHunksToggle ->
            settings.collapseTestHunks == Enabled

        ImportHunksToggle ->
            settings.collapseImportHunks == Enabled

        FormattingToggle ->
            settings.collapseFormatting == Enabled

        MovesToggle ->
            settings.collapseMoves == Enabled

        SyntaxToggle ->
            settings.syntaxHighlighting == Enabled

        DiffColorsToggle ->
            settings.diffColors == Enabled

        SidebarToggle ->
            settings.sidebar == Collapsed

        ReviewsToggle ->
            settings.gitHubReviews == Enabled

        TopBarToggle ->
            settings.topBar == Collapsed

        RoleToggle role ->
            roleVisibility settings role == Collapsed


toggleChange : Toggle -> Bool -> Change
toggleChange control on =
    let
        feature =
            if on then
                Enabled

            else
                Disabled

        collapsed =
            if on then
                Collapsed

            else
                Expanded
    in
    case control of
        WhitespaceToggle ->
            SetWhitespace
                (if on then
                    IgnoreWhitespace

                 else
                    ShowWhitespace
                )

        SemanticToggle ->
            SetSemantic feature

        TestHunksToggle ->
            SetCollapseTestHunks feature

        ImportHunksToggle ->
            SetCollapseImportHunks feature

        FormattingToggle ->
            SetCollapseFormatting feature

        MovesToggle ->
            SetCollapseMoves feature

        SyntaxToggle ->
            SetSyntaxHighlighting feature

        DiffColorsToggle ->
            SetDiffColors feature

        SidebarToggle ->
            SetSidebar collapsed

        ReviewsToggle ->
            SetGitHubReviews feature

        TopBarToggle ->
            SetTopBar collapsed

        RoleToggle role ->
            SetRoleVisibility role collapsed


toggleLabel : Toggle -> { title : String, hint : String }
toggleLabel control =
    case control of
        WhitespaceToggle ->
            { title = "Ignore whitespace", hint = "Hide whitespace-only replacements." }

        SemanticToggle ->
            { title = "Semantic analysis", hint = "Navigate changed functions, compare moved code and review dependencies." }

        TestHunksToggle ->
            { title = "Collapse test hunks", hint = "Fold changes confined to Rust test code, even when semantic analysis is off." }

        ImportHunksToggle ->
            { title = "Collapse imports", hint = "Fold hunks that only change imports or module declarations." }

        FormattingToggle ->
            { title = "Collapse formatting", hint = "Fold whitespace changes when syntax tokens are unchanged." }

        MovesToggle ->
            { title = "Collapse unchanged moves", hint = "Fold code moved without edits." }

        SyntaxToggle ->
            { title = "Syntax highlighting", hint = "Color supported source languages in repository and diff views." }

        DiffColorsToggle ->
            { title = "Diff colors", hint = "Use addition, deletion, and inline-change backgrounds in diff views." }

        SidebarToggle ->
            { title = "Collapse review sidebar", hint = "Start reviews with maximum horizontal space." }

        ReviewsToggle ->
            { title = "Show GitHub reviews", hint = "Load and render inline review conversations." }

        TopBarToggle ->
            { title = "Hide top bar", hint = "Start with the main navigation hidden; use the floating control to restore it." }

        RoleToggle role ->
            { title = "Collapse " ++ FileRole.plural role
            , hint = "Start " ++ FileRole.plural role ++ " collapsed in reviews."
            }


{-| One option of a select control: its value, wire key, and labels.
-}
type alias Choice a =
    { value : a
    , key : String
    , label : String
    , short : String
    }


{-| A select control. Views parse the chosen key by looking it up in
`choices`, so an unknown key is never coerced into a default.
-}
type alias Select a =
    { title : String
    , choices : List (Choice a)
    , current : Settings -> a
    , change : a -> Change
    }


scopeSelect : Select ReviewScope
scopeSelect =
    { title = "Scope"
    , choices =
        [ choice OneFile reviewScopeKey "One file" "One file"
        , choice FullDiff reviewScopeKey "Full diff" "Full diff"
        ]
    , current = .reviewScope
    , change = SetReviewScope
    }


layoutSelect : Select ViewMode
layoutSelect =
    { title = "Layout"
    , choices =
        [ choice Split viewModeKey "Side by side" "Side by side"
        , choice Unified viewModeKey "Unified" "Unified"
        ]
    , current = .viewMode
    , change = SetViewMode
    }


highlightModelKey : HighlightModel -> String
highlightModelKey model =
    case model of
        Qwen2B ->
            "qwen3.5:2b"

        Qwen4B ->
            "qwen3.5:4b"


modelChoices : List (Choice HighlightModel)
modelChoices =
    [ choice Qwen2B highlightModelKey "Qwen3.5 2B" "2B"
    , choice Qwen4B highlightModelKey "Qwen3.5 4B" "4B"
    ]


highlightSelect : Select (Maybe HighlightModel)
highlightSelect =
    { title = "Local AI highlights"
    , choices = { value = Nothing, key = "off", label = "Off", short = "Off" } :: List.map (\item -> Choice (Just item.value) item.key item.label item.short) modelChoices
    , current = .highlightModel
    , change = SetHighlightModel
    }


inlineSelect : Select InlineDiffMode
inlineSelect =
    { title = "Inline diff"
    , choices = inlineChoices
    , current = .inlineDiffMode
    , change = SetInlineDiffMode
    }


inlineChoices : List (Choice InlineDiffMode)
inlineChoices =
    [ choice Token inlineDiffModeToString "Word / token" "Word diff"
    , choice Character inlineDiffModeToString "Character" "Character diff"
    , choice InlineOff inlineDiffModeToString "Off" "Inline off"
    ]


choice : a -> (a -> String) -> String -> String -> Choice a
choice value toKey label short =
    { value = value, key = toKey value, label = label, short = short }


reviewScopeKey : ReviewScope -> String
reviewScopeKey scope =
    case scope of
        OneFile ->
            "file"

        FullDiff ->
            "full"


viewModeKey : ViewMode -> String
viewModeKey mode =
    case mode of
        Split ->
            "split"

        Unified ->
            "unified"


inlineDiffModeToString : InlineDiffMode -> String
inlineDiffModeToString mode =
    case mode of
        Token ->
            "token"

        Character ->
            "character"

        InlineOff ->
            "off"



-- WIRE FORMAT


keyed : List (Choice a) -> List ( String, a )
keyed =
    List.map (\option -> ( option.key, option.value ))


documentDecoder : Decoder SettingsDocument
documentDecoder =
    Decode.map2 SettingsDocument
        (Decode.field "settings" decoder)
        (Decode.field "configPath" Decode.string)


{-| The settings file stores switches as booleans; they become closed types
here and nowhere else.
-}
decoder : Decoder Settings
decoder =
    let
        flag field onTrue onFalse =
            Decode.field field
                (Decode.map
                    (\on ->
                        if on then
                            onTrue

                        else
                            onFalse
                    )
                    Decode.bool
                )
    in
    Decode.succeed Settings
        |> andMap (Decode.field "repositoriesRoot" Decode.string)
        |> andMap (Decode.field "cacheRoot" Decode.string)
        |> andMap (Decode.field "reviewScope" (Hunker.Decode.enum "review scope" (keyed scopeSelect.choices)))
        |> andMap (Decode.field "viewMode" (Hunker.Decode.enum "view mode" (keyed layoutSelect.choices)))
        |> andMap (flag "ignoreWhitespace" IgnoreWhitespace ShowWhitespace)
        |> andMap (flag "semantic" Enabled Disabled)
        |> andMap (flag "collapseTestHunks" Enabled Disabled)
        |> andMap (flag "collapseImportHunks" Enabled Disabled)
        |> andMap (flag "collapseFormatting" Enabled Disabled)
        |> andMap (flag "collapseMoves" Enabled Disabled)
        |> andMap (Decode.field "inlineDiffMode" (Hunker.Decode.enum "inline diff mode" (keyed inlineChoices)))
        |> andMap (Decode.field "highlightModel" (Decode.nullable (Hunker.Decode.enum "highlight model" (keyed modelChoices))))
        |> andMap (flag "syntaxHighlighting" Enabled Disabled)
        |> andMap (flag "diffColors" Enabled Disabled)
        |> andMap (Decode.field "collapsedRoles" (Decode.list FileRole.decoder))
        |> andMap (flag "sidebarCollapsed" Collapsed Expanded)
        |> andMap (flag "showGitHubReviews" Enabled Disabled)
        |> andMap (flag "topBarCollapsed" Collapsed Expanded)


encode : Settings -> Encode.Value
encode settings =
    Encode.object
        [ ( "repositoriesRoot", Encode.string settings.repositoriesRoot )
        , ( "cacheRoot", Encode.string settings.cacheRoot )
        , ( "reviewScope", Encode.string (reviewScopeKey settings.reviewScope) )
        , ( "viewMode", Encode.string (viewModeKey settings.viewMode) )
        , ( "ignoreWhitespace", Encode.bool (settings.whitespace == IgnoreWhitespace) )
        , ( "semantic", Encode.bool (settings.semantic == Enabled) )
        , ( "collapseTestHunks", Encode.bool (settings.collapseTestHunks == Enabled) )
        , ( "collapseImportHunks", Encode.bool (settings.collapseImportHunks == Enabled) )
        , ( "collapseFormatting", Encode.bool (settings.collapseFormatting == Enabled) )
        , ( "collapseMoves", Encode.bool (settings.collapseMoves == Enabled) )
        , ( "inlineDiffMode", Encode.string (inlineDiffModeToString settings.inlineDiffMode) )
        , ( "highlightModel", settings.highlightModel |> Maybe.map (highlightModelKey >> Encode.string) |> Maybe.withDefault Encode.null )
        , ( "syntaxHighlighting", Encode.bool (settings.syntaxHighlighting == Enabled) )
        , ( "diffColors", Encode.bool (settings.diffColors == Enabled) )
        , ( "collapsedRoles", Encode.list (FileRole.toKey >> Encode.string) settings.collapsedRoles )
        , ( "sidebarCollapsed", Encode.bool (settings.sidebar == Collapsed) )
        , ( "showGitHubReviews", Encode.bool (settings.gitHubReviews == Enabled) )
        , ( "topBarCollapsed", Encode.bool (settings.topBar == Collapsed) )
        ]
