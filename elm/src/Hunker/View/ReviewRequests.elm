module Hunker.View.ReviewRequests exposing (view)

import Html exposing (Html, a, button, div, header, p, small, span, strong, text)
import Html.Attributes exposing (attribute, class, classList, href, type_)
import Html.Events exposing (onClick)
import Hunker.Domain.Landing exposing (Stage(..))
import Hunker.Domain.ReviewRequests as Requests exposing (Filter, Inbox, Pull, Reviewer(..), Scope(..), Team)
import Hunker.Route as Route
import Hunker.View.Icon as Icon
import Hunker.View.Time as Time


type alias Config msg =
    { filter : Filter
    , scope : Scope
    , toggleTeam : Team -> String -> msg
    , clearTeam : msg
    }


view : Config msg -> Inbox -> Html msg
view config inbox =
    let
        visible =
            Requests.filter config.filter inbox.pullRequests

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
            [ strong [] [ text "Open" ]
            , span [ class "count-badge", attribute "aria-live" "polite" ] [ text summary ]
            , case config.filter.team of
                Just team ->
                    button [ type_ "button", class "clear-team", onClick config.clearTeam ]
                        [ text ("Clear " ++ Requests.teamLabel team) ]

                Nothing ->
                    text ""
            , span [] [ text "Recently updated" ]
            ]
        , case ( inbox.total, visible ) of
            ( 0, [] ) ->
                p [ class "requests-empty" ] [ Icon.view Icon.Check, text "No pull requests waiting for your review." ]

            ( _, [] ) ->
                p [ class "requests-empty" ] [ text "No review requests match this filter." ]

            _ ->
                div [] (List.map (row config) visible)
        ]


row : Config msg -> Pull -> Html msg
row config pull =
    div [ class "repository-pull-row" ]
        [ span [ classList [ ( "repository-pull-icon", True ), ( "is-draft", pull.stage == DraftPull ) ] ] [ Icon.view Icon.PullRequest ]
        , span [ class "repository-pull-copy" ]
            [ span [ class "repository-pull-title" ]
                (pullLink pull :: List.filterMap (badge config (Requests.reference pull)) pull.reviewers)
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
            , span [ class "inbox-activity" ] [ text (activitySummary pull.history) ]
            ]
        , span [ class "requests-size" ]
            [ span [] [ text ("+" ++ String.fromInt pull.additions) ]
            , span [] [ text ("−" ++ String.fromInt pull.deletions) ]
            ]
        ]


activitySummary : Requests.Summary -> String
activitySummary history =
    let
        count number partial =
            String.fromInt number
                ++ (if partial then
                        "+"

                    else
                        ""
                   )

        round =
            case history.round of
                Requests.First ->
                    ""

                Requests.Changed ->
                    "Re-review · New changes"

                Requests.Reviewed ->
                    "Reviewed latest"

                Requests.Commits n ->
                    "Re-review · "
                        ++ String.fromInt n
                        ++ (if n == 1 then
                                " new commit"

                            else
                                " new commits"
                           )

        ci =
            case history.ci of
                Nothing ->
                    ""

                Just Requests.Passed ->
                    "CI passed"

                Just Requests.Failed ->
                    "CI failed"

                Just Requests.Errored ->
                    "CI error"

                Just Requests.Pending ->
                    "CI running"

                Just Requests.Expected ->
                    "CI expected"
    in
    [ round, ci, count history.unresolved history.moreThreads ++ " unresolved", count history.viewed history.moreFiles ++ "/" ++ String.fromInt history.total ++ " viewed" ]
        |> List.filter (String.isEmpty >> not)
        |> String.join " · "


pullLink : Pull -> Html msg
pullLink pull =
    a
        [ class "request-link"
        , href (Route.toPath (Route.Review { repository = pull.repository, target = Nothing, subject = Route.PullRequest pull.number (Route.PullFiles (Route.DiffFiles Nothing)) }))
        ]
        [ strong [] [ text pull.title ]
        , case pull.stage of
            DraftPull ->
                span [ class "repository-pull-label" ] [ text "Draft" ]

            OpenPull ->
                text ""
        ]


badge : Config msg -> String -> Reviewer -> Maybe (Html msg)
badge config reference reviewer =
    case ( config.scope, reviewer ) of
        ( Direct, RequestedTeam _ ) ->
            Nothing

        ( Teams, You ) ->
            Nothing

        ( _, You ) ->
            Just (span [ class "reviewer-you" ] [ text "You" ])

        ( _, RequestedTeam team ) ->
            let
                selected =
                    config.filter.team == Just team

                badgeId =
                    "reviewer-" ++ reference ++ Requests.teamLabel team
            in
            Just
                (button
                    [ type_ "button"
                    , attribute "id" badgeId
                    , class "reviewer-team"
                    , attribute "title" ("Filter by " ++ Requests.teamLabel team)
                    , attribute "aria-pressed"
                        (if selected then
                            "true"

                         else
                            "false"
                        )
                    , onClick (config.toggleTeam team badgeId)
                    ]
                    [ text (Requests.teamLabel team) ]
                )
