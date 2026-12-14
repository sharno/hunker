module Hunker.Review.View.Toolbar exposing (Config, PullTabs, filterId, view)

import Html exposing (Html, button, div, input, label, option, section, select, span, text)
import Html.Attributes exposing (attribute, checked, class, classList, selected, type_, value)
import Html.Events exposing (onCheck, onClick, onInput)
import Hunker.Domain.FileRole as FileRole
import Hunker.Domain.Settings as Settings exposing (Change, Settings, Toggle(..))
import Hunker.Keyboard as Keyboard
import Hunker.Review.DiffView exposing (SearchMode(..))
import Hunker.Route exposing (OverviewMode(..), PullView(..), Surface(..))
import Hunker.View.Icon as Icon
import Hunker.View.Settings as SettingsView
import Json.Decode as Decode


{-| Files, conversation and commits share one pull request.
-}
type alias PullTabs msg =
    { current : PullView
    , select : PullView -> msg
    }


type alias Config msg =
    { settings : Settings
    , surface : Maybe Surface
    , selectSurface : Surface -> msg
    , highlightCount : Int
    , pullTabs : Maybe (PullTabs msg)
    , filter : String
    , searchMode : SearchMode
    , changeFilter : String -> msg
    , selectSearchMode : SearchMode -> msg
    , changeSetting : Change -> msg
    , optionsOpen : Bool
    , toggleOptions : msg
    , closeOptions : msg
    , progress : Maybe String
    }


view : Config msg -> Html msg
view config =
    let
        filesActive =
            case config.surface of
                Just (DiffFiles _) ->
                    True

                _ ->
                    False

        files =
            segment Icon.Diff Keyboard.ShowFiles filesActive (config.selectSurface (DiffFiles Nothing)) "Files"

        primary =
            case config.pullTabs of
                Just pull ->
                    [ segment Icon.Discussion Keyboard.ShowConversation (isConversation pull.current) (pull.select (PullConversation Nothing)) "Conversation"
                    , files
                    , segment Icon.Commit Keyboard.ShowCommits (pull.current == PullCommits) (pull.select PullCommits) "Commits"
                    ]

                Nothing ->
                    [ files ]

        highlighted =
            List.member config.surface [ Just (Overview Deterministic), Just (Overview Ai) ]

        tabs =
            div [ class "review-tab-picker" ]
                (primary
                    ++ [ tab Icon.Star Keyboard.ShowHighlights highlighted (config.selectSurface (Overview Deterministic)) "Highlights" config.highlightCount
                       , segment Icon.Outline Keyboard.ShowOutline (config.surface == Just (Overview Outline)) (config.selectSurface (Overview Outline)) "Outline"
                       ]
                )
    in
    if filesActive then
        diffToolbar config tabs

    else
        section [ class "compact-review-toolbar" ] [ tabs ]


isConversation : PullView -> Bool
isConversation current =
    case current of
        PullConversation _ ->
            True

        _ ->
            False


diffToolbar : Config msg -> Html msg -> Html msg
diffToolbar config tabs =
    section [ classList [ ( "compact-review-toolbar", True ), ( "options-open", config.optionsOpen ) ] ]
        [ tabs
        , if config.optionsOpen then
            button [ type_ "button", class "diff-options-backdrop", attribute "aria-label" "Close diff options", onClick config.closeOptions ] []

          else
            text ""
        , label [ class "review-search" ]
            [ Icon.view Icon.Search
            , select [ onSearchMode config.selectSearchMode ]
                [ option [ value "literal", selected (config.searchMode == Literal) ] [ text "Text" ]
                , option [ value "regex", selected (config.searchMode == Regex) ] [ text "Regex" ]
                ]
            , input [ type_ "search", attribute "id" filterId, attribute "aria-label" "Search this change", attribute "placeholder" "Search this change", value config.filter, onInput config.changeFilter ] []
            , Keyboard.hint (Keyboard.Review Keyboard.FocusFilter)
            ]
        , case config.progress of
            -- Progress lives in the sticky toolbar so finishing it never
            -- shifts the diff below.
            Just label ->
                span [ class "review-analysis-status is-loading", attribute "role" "status" ]
                    [ span [ class "loading-spinner" ] [], span [ class "review-progress-label" ] [ text label ] ]

            Nothing ->
                text ""
        , button
            [ type_ "button"
            , class "diff-options-trigger"
            , attribute "aria-label" "Diff options"
            , attribute "aria-expanded"
                (if config.optionsOpen then
                    "true"

                 else
                    "false"
                )
            , onClick config.toggleOptions
            ]
            [ Icon.view Icon.Gear, span [] [ text "Diff options" ] ]
        , div [ class "diff-options", attribute "aria-label" "Diff options" ]
            [ Html.strong [] [ text "Diff options" ]
            , div [ class "diff-options-group" ]
                [ optionField config "Diff scope" Keyboard.ToggleScope Settings.scopeSelect
                , optionField config "Diff layout" Keyboard.ToggleLayout Settings.layoutSelect
                , optionField config "Inline diff" Keyboard.ToggleInline Settings.inlineSelect
                ]
            , div [ class "diff-switches" ]
                [ div [ class "diff-options-group" ]
                    (List.map (toggle config)
                        ([ WhitespaceToggle, SemanticToggle, SyntaxToggle, DiffColorsToggle ]
                            ++ (case config.pullTabs of
                                    Just _ ->
                                        [ ReviewsToggle ]

                                    Nothing ->
                                        []
                               )
                        )
                    )
                , div [ class "diff-options-group" ]
                    (Html.strong [] [ text "Collapse by default" ] :: List.map (toggle config) (Settings.foldingToggles ++ [ RoleToggle FileRole.Generated ]))
                ]
            ]
        ]


optionField : Config msg -> String -> Keyboard.ReviewCommand -> Settings.Select a -> Html msg
optionField config name command control =
    label [ class "diff-option-field", attribute "title" name ]
        [ span [] [ text name ]
        , select [ attribute "aria-label" name, SettingsView.onSelect control config.changeSetting ]
            (SettingsView.options control .short config.settings)
        , Keyboard.hint (Keyboard.Review command)
        ]


filterId : String
filterId =
    "review-filter"


toggle : Config msg -> Toggle -> Html msg
toggle config control =
    let
        on =
            Settings.toggleIsOn control config.settings
    in
    label [ class "filter-toggle", attribute "title" (Settings.toggleLabel control).hint ]
        [ input [ type_ "checkbox", attribute "aria-label" (Settings.toggleLabel control).title, checked on, onCheck (Settings.toggleChange control >> config.changeSetting) ] []
        , span [ class "option-long" ] [ text (Settings.toggleLabel control).title ]
        , span [ class "option-short" ] [ text (shortToggle control) ]
        , Keyboard.hint (Keyboard.Review (Keyboard.toggleCommand control))
        ]


shortToggle : Toggle -> String
shortToggle control =
    case control of
        WhitespaceToggle ->
            "Ignore whitespace"

        SemanticToggle ->
            "Semantic"

        SyntaxToggle ->
            "Syntax"

        DiffColorsToggle ->
            "Diff colors"

        ReviewsToggle ->
            "Reviews"

        TestHunksToggle ->
            "Tests"

        ImportHunksToggle ->
            "Imports"

        FormattingToggle ->
            "Formatting"

        MovesToggle ->
            "Moves"

        RoleToggle FileRole.Generated ->
            "Generated"

        RoleToggle role ->
            FileRole.plural role

        SidebarToggle ->
            "Sidebar"

        TopBarToggle ->
            "Top bar"


segment : Icon.Icon -> Keyboard.ReviewCommand -> Bool -> msg -> String -> Html msg
segment icon command active message labelText =
    tab icon command active message labelText 0


tab : Icon.Icon -> Keyboard.ReviewCommand -> Bool -> msg -> String -> Int -> Html msg
tab icon command active message labelText count =
    button
        [ type_ "button"
        , classList [ ( "segmented-button", True ), ( "is-active", active ) ]
        , attribute "aria-pressed"
            (if active then
                "true"

             else
                "false"
            )
        , onClick message
        ]
        [ Icon.view icon
        , text labelText
        , if count > 0 then
            span [ class "count-badge", attribute "aria-hidden" "true" ] [ text (String.fromInt count) ]

          else
            text ""
        , Keyboard.hint (Keyboard.Review command)
        ]


onSearchMode : (SearchMode -> msg) -> Html.Attribute msg
onSearchMode toMsg =
    Html.Events.on "change"
        (Html.Events.targetValue
            |> Decode.andThen
                (\key ->
                    case key of
                        "literal" ->
                            Decode.succeed (toMsg Literal)

                        "regex" ->
                            Decode.succeed (toMsg Regex)

                        _ ->
                            Decode.fail ("Unknown search mode: " ++ key)
                )
        )
