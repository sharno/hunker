module Hunker.Review.View.Highlights exposing (Actions, tab, view)

import Html exposing (Html, a, button, code, div, p, select, span, strong, text)
import Html.Attributes exposing (attribute, class, disabled, href, title, type_)
import Html.Events exposing (onClick)
import Hunker.ApiError as ApiError
import Hunker.Domain.Navigation as Nav
import Hunker.Domain.Settings as Settings exposing (Feature(..), Settings)
import Hunker.Keyboard as Keyboard
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Analysis as Analysis
import Hunker.Review.Highlights as Highlights
import Hunker.Review.View.Signals as Signals
import Hunker.View.Settings as SettingsView


type alias Actions msg =
    { jump : Nav.Location -> msg
    , generate : msg
    , change : Settings.Change -> msg
    }


tab : msg -> Bool -> Nav.Index -> Html msg
tab open active index =
    let
        count =
            List.length index.highlights
    in
    button
        [ type_ "button"
        , class "highlights-tab"
        , onClick open
        , attribute "aria-pressed"
            (if active then
                "true"

             else
                "false"
            )
        ]
        [ text "Highlights"
        , if count > 0 then
            span [ class "count-badge" ] [ text (String.fromInt count) ]

          else
            text ""
        , Keyboard.hint (Keyboard.Review Keyboard.ShowHighlights)
        ]


view : Actions msg -> Settings -> Analysis.Status -> Nav.Index -> Highlights.State -> Html msg
view actions settings status index state =
    let
        notice message =
            p [ class "review-nav-empty" ] [ text message ]

        group label symbols =
            if List.isEmpty symbols then
                text ""

            else
                div [ class "highlight-group" ]
                    (strong [ class "highlight-heading" ] [ text label ] :: List.map (row actions.jump) symbols)

        ( examples, production ) =
            index.highlights |> List.partition (\item -> List.member "examples" (String.split "/" item.location.path))

        ( attention, rest ) =
            List.partition (\item -> List.any (Signals.tone >> (==) Signals.Attention) item.signals) production
    in
    div [ class "review-highlights" ]
        (case ( settings.semantic, status ) of
            ( Disabled, _ ) ->
                [ notice "Turn on semantic analysis to see changed functions."
                , button [ type_ "button", class "nav-link", onClick (actions.change (Settings.SetSemantic Enabled)) ] [ text "Enable semantic analysis" ]
                ]

            ( Enabled, Analysis.AnalysisDisabled ) ->
                [ notice "Semantic analysis is disabled." ]

            ( Enabled, Analysis.AnalysisFailure _ ) ->
                [ notice "Analysis unavailable." ]

            ( Enabled, Analysis.AnalysisInFlight ) ->
                [ notice "Finding changed functions…" ]

            ( Enabled, Analysis.AnalysisComplete ) ->
                [ questions actions settings state
                , if List.isEmpty index.highlights then
                    notice "No function badges in this change."

                  else
                    text ""
                , group "Review first" attention
                , group "Other code changes" rest
                , group "Examples" examples
                ]
        )


row : (Nav.Location -> msg) -> Nav.Symbol -> Html msg
row jump item =
    button [ class "highlight-row", type_ "button", onClick (jump item.location) ]
        [ strong [] [ text item.label ]
        , Signals.view (List.map (Tuple.pair item.label) item.signals)
        , source item.location
        ]


source : Nav.Location -> Html msg
source location =
    let
        path =
            location.path ++ ":" ++ String.fromInt location.line
    in
    span [ class "highlight-source", title path ] [ text path ]


questions : Actions msg -> Settings -> Highlights.State -> Html msg
questions actions settings state =
    let
        busy =
            case state of
                Loading _ ->
                    True

                _ ->
                    False

        generate label =
            button [ type_ "button", class "highlight-generate", disabled busy, onClick actions.generate ] [ text label ]

        question item =
            button [ class "highlight-row", type_ "button", onClick (actions.jump item.location) ]
                [ strong [] [ text item.label ], code [ class "highlight-change" ] [ text item.change ], span [ class "highlight-question" ] [ text item.question ], source item.location ]

        controls =
            div [ class "highlight-controls" ]
                [ strong [] [ text "AI highlights" ]
                , select [ attribute "aria-label" Settings.highlightSelect.title, disabled busy, SettingsView.onSelect Settings.highlightSelect actions.change ]
                    (SettingsView.options Settings.highlightSelect .label settings)
                , case ( settings.highlightModel, state ) of
                    ( Nothing, _ ) ->
                        text ""

                    ( Just _, Loading _ ) ->
                        generate "Running…"

                    ( Just _, Failure _ _ ) ->
                        generate "Retry"

                    ( Just _, Success _ _ ) ->
                        generate "Rerun"

                    ( Just _, NotAsked ) ->
                        generate "Generate"
                ]
    in
    div [ class "highlight-ai" ]
        [ controls
        , case ( settings.highlightModel, state ) of
            ( Nothing, _ ) ->
                text ""

            ( Just _, NotAsked ) ->
                p [] [ text "Uses local Ollama on demand. ", a [ href "/settings" ] [ text "Setup" ] ]

            ( Just _, Loading _ ) ->
                p [ attribute "role" "status" ] [ text "Reading changed functions locally…" ]

            ( Just _, Failure _ error ) ->
                p [ class "form-error", attribute "role" "alert" ] [ text (ApiError.message error), text " ", a [ href "/settings" ] [ text "Setup" ] ]

            ( Just _, Success _ report ) ->
                div []
                    (p [ attribute "role" "status" ]
                        [ text
                            ((if List.isEmpty report.items then
                                "No questions matched added lines. "

                              else
                                "Review questions · "
                             )
                                ++ String.fromInt report.sampled
                                ++ " of "
                                ++ String.fromInt report.eligible
                                ++ " eligible functions sampled"
                            )
                        ]
                        :: List.map question report.items
                    )
        ]
