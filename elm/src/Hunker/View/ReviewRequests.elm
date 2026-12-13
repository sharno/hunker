module Hunker.View.ReviewRequests exposing (view)

import Html exposing (Html, a, div, header, p, small, span, strong, text)
import Html.Attributes exposing (attribute, class, classList, href)
import Hunker.Domain.Landing exposing (Stage(..))
import Hunker.Domain.ReviewRequests as Requests exposing (Inbox, Pull)
import Hunker.Route as Route
import Hunker.View.Icon as Icon
import Hunker.View.Time as Time


view : String -> Inbox -> Html msg
view query inbox =
    let
        visible =
            Requests.filter query inbox.pullRequests

        count =
            List.length visible

        summary =
            if count < inbox.total then
                String.fromInt count ++ " of " ++ String.fromInt inbox.total

            else
                String.fromInt count
    in
    div [ class "repository-pull-list" ]
        [ header [ class "requests-summary" ]
            [ strong [] [ text ("@" ++ inbox.viewer) ]
            , span [ class "count-badge", attribute "aria-live" "polite" ] [ text summary ]
            , span [] [ text "Recently updated" ]
            ]
        , case ( inbox.total, visible ) of
            ( 0, [] ) ->
                p [ class "requests-empty" ] [ Icon.view Icon.Check, text "No pull requests waiting for your review." ]

            ( _, [] ) ->
                p [ class "requests-empty" ] [ text "No review requests match this filter." ]

            _ ->
                div [] (List.map row visible)
        ]


row : Pull -> Html msg
row pull =
    a
        [ class "repository-pull-row"
        , href (Route.toPath (Route.Review { repository = pull.repository, subject = Route.PullRequest pull.number (Route.PullFiles Nothing) }))
        ]
        [ span [ classList [ ( "repository-pull-icon", True ), ( "is-draft", pull.stage == DraftPull ) ] ] [ Icon.view Icon.PullRequest ]
        , span [ class "repository-pull-copy" ]
            [ span [ class "repository-pull-title" ]
                [ strong [] [ text pull.title ]
                , case pull.stage of
                    DraftPull ->
                        span [ class "repository-pull-label" ] [ text "Draft" ]

                    OpenPull ->
                        text ""
                ]
            , small []
                [ text (Requests.reference pull)
                , case pull.author of
                    Just login ->
                        text (" by @" ++ login)

                    Nothing ->
                        text ""
                , text " · Updated "
                , Time.view pull.updatedAt
                ]
            ]
        , span [ class "requests-size" ]
            [ span [] [ text ("+" ++ String.fromInt pull.additions) ]
            , span [] [ text ("−" ++ String.fromInt pull.deletions) ]
            ]
        ]
