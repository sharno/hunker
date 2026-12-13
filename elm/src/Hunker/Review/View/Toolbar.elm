module Hunker.Review.View.Toolbar exposing (Config, PullTabs, filterId, view)

import Html exposing (Html, button, div, input, label, option, section, select, span, text)
import Html.Attributes exposing (attribute, checked, class, classList, selected, type_, value)
import Html.Events exposing (onCheck, onClick, onInput)
import Hunker.Domain.Settings as Settings exposing (Change, Settings, Toggle(..))
import Hunker.Review.DiffView exposing (SearchMode(..))
import Hunker.Route exposing (PullView(..))
import Hunker.View.Icon as Icon
import Hunker.View.Settings as SettingsView
import Json.Decode as Decode


{-| Files, description and commits share one pull request.
-}
type alias PullTabs msg =
    { current : PullView
    , select : PullView -> msg
    }


type alias Config msg =
    { settings : Settings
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
        tabs =
            div [ class "review-tab-picker" ]
                (case config.pullTabs of
                    Just pull ->
                        [ segment (pull.current == PullDescription) (pull.select PullDescription) "Description"
                        , segment (showsFiles pull.current) (pull.select (PullFiles Nothing)) "Files"
                        , segment (pull.current == PullCommits) (pull.select PullCommits) "Commits"
                        ]

                    Nothing ->
                        [ span [ class "segmented-button is-active" ] [ text "Files" ] ]
                )
    in
    case config.pullTabs of
        Just pull ->
            if showsFiles pull.current then
                diffToolbar config tabs

            else
                section [ class "compact-review-toolbar" ] [ tabs ]

        Nothing ->
            diffToolbar config tabs


showsFiles : PullView -> Bool
showsFiles current =
    case current of
        PullFiles _ ->
            True

        PullCommitFiles _ _ ->
            True

        PullDescription ->
            False

        PullCommits ->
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
            [ text "Diff options" ]
        , div [ class "diff-options" ]
            ([ select [ attribute "aria-label" "Diff scope", SettingsView.onSelect Settings.scopeSelect config.changeSetting ]
                (SettingsView.options Settings.scopeSelect .short config.settings)
             , select [ attribute "aria-label" "Diff layout", SettingsView.onSelect Settings.layoutSelect config.changeSetting ]
                (SettingsView.options Settings.layoutSelect .short config.settings)
             , toggle config WhitespaceToggle
             , toggle config SemanticToggle
             , toggle config TestHunksToggle
             , select [ attribute "aria-label" "Inline diff", SettingsView.onSelect Settings.inlineSelect config.changeSetting ]
                (SettingsView.options Settings.inlineSelect .short config.settings)
             , toggle config SyntaxToggle
             , toggle config DiffColorsToggle
             ]
                ++ (case config.pullTabs of
                        Just _ ->
                            [ toggle config ReviewsToggle ]

                        Nothing ->
                            []
                   )
            )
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
    label [ classList [ ( "filter-toggle", True ), ( "is-active", on ) ] ]
        [ input [ type_ "checkbox", checked on, onCheck (Settings.toggleChange control >> config.changeSetting) ] []
        , span [ class "toggle-dot" ] []
        , text (Settings.toggleLabel control).short
        ]


segment : Bool -> msg -> String -> Html msg
segment active message labelText =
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
        [ text labelText ]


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
