module Hunker.Review.View.Navigator exposing (Actions, Mode(..), symbolFilterId, view)

import Dict
import Html exposing (Html, button, div, span, strong, text)
import Html.Attributes exposing (attribute, class, id, type_, value)
import Html.Events exposing (onClick, onInput)
import Hunker.Domain.Navigation as Nav exposing (Usage(..))
import Hunker.Domain.Review exposing (ReviewComment)
import Hunker.Domain.Settings as Settings exposing (Settings)
import Hunker.Keyboard as Keyboard
import Hunker.Review.Analysis as Analysis
import Hunker.Review.Highlights as Model
import Hunker.Review.View.Highlights as HighlightsView
import Hunker.Review.View.Signals as Signals
import Hunker.View.Time as TimeView


type Mode
    = Files
    | Highlights
    | Symbols String
    | References String String
    | Threads
    | Patterns


type alias Actions msg =
    { select : Mode -> msg
    , jump : Nav.Location -> msg
    , comment : ReviewComment -> msg
    , generate : msg
    , change : Settings.Change -> msg
    }


symbolFilterId : String
symbolFilterId =
    "symbol-filter"


view : Actions msg -> Settings -> Model.State -> Mode -> Analysis.Status -> Nav.Index -> Maybe (List ReviewComment) -> Html msg -> Html msg
view actions settings highlights mode status index discussions tree =
    let
        tab command target active label =
            button
                [ type_ "button"
                , attribute "aria-pressed"
                    (if active then
                        "true"

                     else
                        "false"
                    )
                , onClick (actions.select target)
                ]
                [ text label, Keyboard.hint (Keyboard.Review command) ]

        symbolsActive =
            case mode of
                Symbols _ ->
                    True

                References _ _ ->
                    True

                _ ->
                    False

        tabs =
            div [ class "review-nav-tabs" ]
                [ tab Keyboard.ShowTree Files (mode == Files) "Tree"
                , tab Keyboard.ShowSymbols (Symbols "") symbolsActive "Symbols"
                , tab Keyboard.ShowEdits Patterns (mode == Patterns) ("Edits (" ++ String.fromInt (List.length index.groups) ++ ")")
                , case discussions of
                    Just roots ->
                        tab Keyboard.ShowThreads Threads (mode == Threads) ("Threads (" ++ String.fromInt (List.length roots) ++ ")")

                    Nothing ->
                        text ""
                ]

        empty label =
            Html.p [ class "review-nav-empty" ] [ text label ]

        results label children =
            if List.isEmpty children then
                case status of
                    Analysis.AnalysisInFlight ->
                        empty "Indexing changes…"

                    Analysis.AnalysisFailure _ ->
                        empty "Analysis unavailable."

                    _ ->
                        empty label

            else
                div [] children

        jump location label =
            button [ type_ "button", class "nav-jump nav-site", onClick (actions.jump location) ]
                [ strong [] [ text label ], span [] [ text (location.path ++ ":" ++ String.fromInt location.line) ] ]

        site item =
            let
                kind =
                    case item.kind of
                        Test ->
                            "Test"

                        Call ->
                            "Call"

                        Definition ->
                            "Definition"

                        Reference ->
                            "Reference"
            in
            jump item.location (kind ++ " · " ++ item.preview)

        symbol query item =
            div [ class "nav-symbol" ]
                [ jump item.location item.label
                , Signals.view (List.map (Tuple.pair item.label) item.signals)
                , button [ type_ "button", class "nav-link", attribute "aria-label" ("References to " ++ item.name), onClick (actions.select (References query item.name)) ] [ text "Refs" ]
                ]

        thread root =
            button [ type_ "button", class "nav-jump", onClick (actions.comment root) ]
                [ strong [] [ text root.path ], span [] [ text ("@" ++ root.author ++ " · "), TimeView.view root.createdAt ], Html.p [] [ text root.body ] ]

        group item =
            Html.details [ class "nav-group", attribute "open" "" ]
                (Html.summary [] [ text (item.pattern ++ " (" ++ String.fromInt (List.length item.matches) ++ ")") ]
                    :: (if List.isEmpty item.exceptions then
                            []

                        else
                            strong [ class "changed-review" ] [ text "Exceptions" ] :: List.map site item.exceptions
                       )
                    ++ (strong [] [ text "Matching edits" ] :: List.map site item.matches)
                )

        content =
            case mode of
                Files ->
                    tree

                Highlights ->
                    HighlightsView.view { jump = actions.jump, generate = actions.generate, change = actions.change } settings status index highlights

                Symbols query ->
                    div []
                        [ Html.input [ id symbolFilterId, type_ "search", attribute "placeholder" "Find a changed symbol", attribute "aria-label" "Find a changed symbol", value query, onInput (Symbols >> actions.select) ] []
                        , index.symbols
                            |> List.filter (\item -> String.contains (String.toLower query) (String.toLower (item.name ++ " " ++ item.label ++ " " ++ item.location.path)))
                            |> List.map (symbol query)
                            |> results "No matching changed symbols."
                        ]

                References query name ->
                    div []
                        [ button [ type_ "button", class "nav-link", onClick (actions.select (Symbols query)) ] [ text "Back to symbols" ]
                        , empty ("Possible references to " ++ name ++ " in changed files")
                        , Dict.get name index.references |> Maybe.withDefault [] |> List.map site |> results "No references found."
                        ]

                Threads ->
                    case discussions of
                        Just [] ->
                            empty "No unresolved conversations."

                        Just roots ->
                            div [] (List.map thread roots)

                        Nothing ->
                            empty "Review conversations unavailable."

                Patterns ->
                    div [] [ empty "Repeated call changes", results "No repeated edits found." (List.map group index.groups) ]
    in
    div [ class "review-navigation" ] [ tabs, HighlightsView.tab (actions.select Highlights) (mode == Highlights) index, div [ class "file-sidebar-tree" ] [ content ] ]
