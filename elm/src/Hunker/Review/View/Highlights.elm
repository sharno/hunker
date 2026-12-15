module Hunker.Review.View.Highlights exposing (Actions, view)

import Html exposing (Html, a, button, code, div, h1, header, p, section, select, span, strong, text)
import Html.Attributes exposing (attribute, class, classList, disabled, href, type_)
import Html.Events exposing (onClick)
import Hunker.ApiError as ApiError
import Hunker.Domain.Definition as Definition
import Hunker.Domain.Navigation as Nav
import Hunker.Domain.Settings as Settings exposing (Feature(..), Settings)
import Hunker.Keyboard as Keyboard
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Analysis as Analysis
import Hunker.Review.FileIndex as FileIndex exposing (FileIndex)
import Hunker.Review.Highlights as Highlights
import Hunker.Review.Outline as Outline
import Hunker.Review.View.Outline as OutlineView
import Hunker.Review.View.Signals as Signals
import Hunker.Route exposing (OverviewMode(..))
import Hunker.View.Settings as SettingsView


type alias Actions msg =
    { jump : Nav.Location -> msg
    , generate : msg
    , change : Settings.Change -> msg
    , select : OverviewMode -> msg
    , toggle : Nav.Symbol -> msg
    , collapse : msg
    , definition : Definition.Origin -> msg
    }


view : Actions msg -> Settings -> OverviewMode -> Analysis.Status -> FileIndex -> Highlights.State -> Outline.Model -> Html msg
view actions settings mode status files state outline =
    let
        index =
            FileIndex.navigation files

        switch target label command =
            button
                [ type_ "button"
                , classList [ ( "mode-choice", True ), ( "is-active", mode == target ) ]
                , attribute "aria-pressed"
                    (if mode == target then
                        "true"

                     else
                        "false"
                    )
                , onClick (actions.select target)
                ]
                [ text label, Keyboard.hint (Keyboard.Review command) ]

        heading =
            if mode == Outline then
                header [ class "overview-heading" ] [ h1 [] [ text "Outline" ], button [ type_ "button", class "outline-collapse", onClick actions.collapse ] [ text "Collapse all" ] ]

            else
                header [ class "overview-heading" ]
                    [ h1 [] [ text "Highlights" ]
                    , div [ class "highlight-switch" ]
                        [ switch Deterministic "Deterministic" Keyboard.ShowHighlights, switch Ai "AI" Keyboard.ShowAi ]
                    ]

        content =
            case mode of
                Deterministic ->
                    facts actions.jump index

                Ai ->
                    summaries actions settings state

                Outline ->
                    OutlineView.view actions settings outline (FileIndex.changes files) index.symbols
    in
    section [ class "review-overview" ]
        [ heading
        , case ( settings.semantic, status ) of
            ( Disabled, _ ) ->
                div [ class "overview-empty" ]
                    [ p [] [ text "Semantic analysis is off." ], button [ type_ "button", class "overview-enable", onClick (actions.change (Settings.SetSemantic Enabled)) ] [ text "Enable semantic analysis" ] ]

            ( Enabled, Analysis.AnalysisDisabled ) ->
                p [ class "overview-empty" ] [ text "Semantic analysis is disabled." ]

            ( Enabled, Analysis.AnalysisInFlight ) ->
                text ""

            ( Enabled, Analysis.AnalysisFailure _ ) ->
                text ""

            ( Enabled, Analysis.AnalysisComplete ) ->
                content
        ]


facts : (Nav.Location -> msg) -> Nav.Index -> Html msg
facts jump index =
    let
        group label render symbols =
            if List.isEmpty symbols then
                text ""

            else
                section [ class "overview-box highlight-group" ]
                    (header [ class "overview-caption" ] [ text label, span [ class "count-badge" ] [ text (String.fromInt (List.length symbols)) ] ] :: List.map render symbols)

        edit item =
            button [ class "highlight-row", type_ "button", onClick (jump item.location) ]
                [ strong [] [ text item.location.path ]
                , span [ class "highlight-source" ] [ text ("Line " ++ String.fromInt item.location.line) ]
                , code [ class "decl-lines" ]
                    [ case item.before of
                        Just before ->
                            span [ class "decl-before" ] [ text ("− " ++ before) ]

                        Nothing ->
                            text ""
                    , span [ class "decl-after" ] [ text ("+ " ++ item.after) ]
                    ]
                ]

        ( examples, production ) =
            List.partition (\item -> List.member "examples" (String.split "/" item.location.path)) index.highlights

        ( attention, rest ) =
            List.partition (\item -> List.any (Signals.tone >> (==) Signals.Attention) item.signals) production
    in
    if Nav.highlightCount index == 0 then
        p [ class "overview-empty" ] [ text "No function badges or file previews in this change." ]

    else
        div [ class "overview-groups" ]
            [ group "Review first" (row jump) attention
            , group "Other code changes" (row jump) rest
            , group "File changes" edit index.edits
            , group "Examples" (row jump) examples
            ]


row : (Nav.Location -> msg) -> Nav.Symbol -> Html msg
row jump item =
    button [ class "highlight-row", type_ "button", onClick (jump item.location) ]
        [ strong [] [ text item.label ]
        , Signals.view (List.map (Tuple.pair item.label) item.signals)
        , source item.location
        , case item.declaration of
            Just decl ->
                OutlineView.signature item.location.side decl

            Nothing ->
                text ""
        ]


source : Nav.Location -> Html msg
source location =
    span [ class "highlight-source" ] [ text (location.path ++ ":" ++ String.fromInt location.line) ]


summaries : Actions msg -> Settings -> Highlights.State -> Html msg
summaries actions settings state =
    let
        busy =
            case state of
                Loading _ ->
                    True

                _ ->
                    False

        generate label =
            button [ type_ "button", class "highlight-generate", disabled busy, onClick actions.generate ] [ text label ]

        summary item =
            button [ class "highlight-row", type_ "button", onClick (actions.jump item.location) ]
                [ strong [] [ text item.label ], source item.location, span [ class "highlight-summary" ] [ text item.summary ], code [ class "highlight-change" ] [ text item.change ] ]

        controls =
            div [ class "highlight-controls" ]
                [ strong [] [ text "Local model" ]
                , select [ attribute "aria-label" Settings.highlightSelect.title, disabled busy, SettingsView.onSelect Settings.highlightSelect actions.change ] (SettingsView.options Settings.highlightSelect .label settings)
                , case ( settings.highlightModel, state ) of
                    ( Nothing, _ ) ->
                        text ""

                    ( Just _, Loading _ ) ->
                        generate "Running…"

                    ( Just _, Failure _ _ ) ->
                        generate "Retry"

                    ( Just _, Success _ report ) ->
                        if report.eligible > 0 then
                            generate "Rerun"

                        else
                            text ""

                    ( Just _, NotAsked ) ->
                        text ""
                ]
    in
    section [ class "overview-box highlight-ai" ]
        [ controls
        , case ( settings.highlightModel, state ) of
            ( Nothing, _ ) ->
                p [] [ text "Choose a model to summarize changes locally with Ollama. ", a [ href "/settings" ] [ text "Setup" ] ]

            ( Just _, NotAsked ) ->
                p [ attribute "role" "status" ] [ text "Waiting for settings to save…" ]

            ( Just _, Loading _ ) ->
                p [ attribute "role" "status" ] [ text "Summarizing changes locally…" ]

            ( Just _, Failure _ error ) ->
                p [ class "form-error", attribute "role" "alert" ] [ text (ApiError.message error), text " ", a [ href "/settings" ] [ text "Setup" ] ]

            ( Just _, Success _ report ) ->
                if report.eligible == 0 then
                    p [ attribute "role" "status" ] [ text "No eligible code or configuration edits. Tests, docs and generated files are skipped." ]

                else
                    div []
                        (p [ attribute "role" "status" ]
                            [ text
                                ("AI summaries · "
                                    ++ String.fromInt report.sampled
                                    ++ " of "
                                    ++ String.fromInt report.eligible
                                    ++ " changes sampled"
                                )
                            ]
                            :: List.map summary report.items
                        )
        ]
