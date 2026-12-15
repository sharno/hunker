module Hunker.Review.View.Navigator exposing (Actions, Mode(..), discussions, symbolFilterId, view)

import Dict
import Html exposing (Html, button, div, span, strong, text)
import Html.Attributes exposing (attribute, class, id, type_, value)
import Html.Events exposing (onClick, onInput)
import Hunker.Domain.Navigation as Nav exposing (Usage(..))
import Hunker.Domain.Review exposing (CommentAnchor(..), ReviewComment)
import Hunker.Keyboard as Keyboard
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Analysis as Analysis
import Hunker.Review.Collaboration as Collaboration exposing (Participation(..), ThreadFilter, ThreadStatus(..))
import Hunker.Review.View.Signals as Signals
import Hunker.View.Time as TimeView


type Mode
    = Files
    | Symbols String
    | References String String
    | Threads
    | Patterns


type alias Actions msg =
    { select : Mode -> msg
    , jump : Nav.Location -> msg
    , comment : ReviewComment -> msg
    , filterThreads : ThreadFilter -> msg
    }


symbolFilterId : String
symbolFilterId =
    "symbol-filter"


discussions : Mode -> Collaboration.Model -> List Collaboration.ThreadMatch
discussions mode collaboration =
    Collaboration.matchingThreads
        (if mode == Threads then
            Collaboration.threadFilter collaboration

         else
            Collaboration.defaultFilter
        )
        collaboration


threadControls : (ThreadFilter -> msg) -> ThreadFilter -> Html msg
threadControls change filter =
    let
        status ( choice, label ) =
            button
                [ type_ "button"
                , pressed (filter.status == choice)
                , onClick (change { filter | status = choice })
                ]
                [ text label ]

        toggle =
            case filter.participation of
                Everyone ->
                    Mine

                Mine ->
                    Everyone
    in
    div [ class "thread-controls" ]
        [ div [ class "thread-status", attribute "role" "group", attribute "aria-label" "Thread status" ]
            (List.map status [ ( AllThreads, "All" ), ( Unresolved, "Unresolved" ), ( Resolved, "Resolved" ) ])
        , button
            [ type_ "button"
            , class "thread-mine"
            , pressed (filter.participation == Mine)
            , attribute "title" "Threads you started or replied to"
            , onClick (change { filter | participation = toggle })
            ]
            [ text "Mine" ]
        ]


pressed : Bool -> Html.Attribute msg
pressed active =
    attribute "aria-pressed"
        (if active then
            "true"

         else
            "false"
        )


view : Actions msg -> Mode -> Analysis.Status -> Nav.Index -> Maybe Collaboration.Model -> Html msg -> Html msg
view actions mode status index collaboration tree =
    let
        matches =
            Maybe.map (\pull -> ( pull, discussions mode pull )) collaboration

        tab command target active label =
            button
                [ type_ "button"
                , pressed active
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
                , case matches of
                    Just ( _, roots ) ->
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

        threadRow { thread, comment } =
            let
                ( location, outdated ) =
                    case thread.root.anchor of
                        OnLines lines ->
                            ( ":" ++ String.fromInt lines.last.number, text "" )

                        OutdatedLines lines ->
                            ( ":" ++ String.fromInt lines.last.number, Html.small [] [ text "Outdated" ] )

                        OnFile ->
                            ( "", text "" )

                author =
                    if comment.id /= thread.root.id then
                        "You replied"

                    else if comment.viewerDidAuthor then
                        "You"

                    else
                        "@" ++ comment.author
            in
            button [ type_ "button", class "nav-jump thread-jump", onClick (actions.comment comment) ]
                [ strong [] [ text (thread.root.path ++ location) ]
                , span []
                    [ text author
                    , text " · "
                    , TimeView.view comment.createdAt
                    , outdated
                    , if thread.root.resolved then
                        Html.small [] [ text "Resolved" ]

                      else
                        text ""
                    ]
                , Html.p [] [ text comment.bodyText ]
                ]

        controls =
            case ( mode, collaboration ) of
                ( Threads, Just pull ) ->
                    threadControls actions.filterThreads (Collaboration.threadFilter pull)

                _ ->
                    text ""

        noThreads pull =
            case Collaboration.comments pull of
                Loading _ ->
                    empty "Loading conversations…"

                Failure _ _ ->
                    empty "Could not load conversations."

                NotAsked ->
                    empty "Review conversations unavailable."

                Success _ _ ->
                    let
                        filter =
                            Collaboration.threadFilter pull
                    in
                    case ( filter.participation, filter.status ) of
                        ( Mine, _ ) ->
                            empty "No matching conversations you started or replied to."

                        ( Everyone, Unresolved ) ->
                            empty "No unresolved conversations."

                        ( Everyone, Resolved ) ->
                            empty "No resolved conversations."

                        ( Everyone, AllThreads ) ->
                            empty "No conversations."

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
                    case matches of
                        Just ( pull, [] ) ->
                            noThreads pull

                        Just ( _, items ) ->
                            div [] (List.map threadRow items)

                        Nothing ->
                            empty "Review conversations unavailable."

                Patterns ->
                    div [] [ empty "Repeated call changes", results "No repeated edits found." (List.map group index.groups) ]
    in
    div [ class "review-navigation" ] [ tabs, controls, div [ class "file-sidebar-tree" ] [ content ] ]
