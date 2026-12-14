module Hunker.GitHub exposing (navigation, url)

import Html exposing (Html, a, button, div, span, text)
import Html.Attributes exposing (attribute, class, href, id, rel, target, type_)
import Hunker.Domain.Git as Git exposing (RepositoryId)
import Hunker.Domain.Repository exposing (PullRequestState(..))
import Hunker.Domain.ReviewRequests as Requests
import Hunker.Keyboard as Keyboard
import Hunker.Route as Route exposing (PullView(..), RepositoryView(..), ReviewSubject(..), Route(..))
import Hunker.Target as Target
import Hunker.View.Icon as Icon
import Url
import Url.Builder as Builder


origin : String
origin =
    "https://github.com"


url : Route -> Maybe String
url route =
    case route of
        Home ->
            Nothing

        Settings ->
            Nothing

        NotFound _ ->
            Nothing

        ReviewRequests scope ->
            let
                requests qualifier =
                    "/pulls" ++ query ("is:pr " ++ qualifier ++ ":@me state:open archived:false sort:updated-desc")
            in
            Just
                (origin
                    ++ (case scope of
                            Requests.All ->
                                "/pulls/reviews"

                            Requests.Direct ->
                                requests "user-review-requested"

                            Requests.Teams ->
                                requests "team-review-requested-user"
                       )
                )

        Repository location ->
            let
                pulls =
                    origin ++ Route.toPath (Repository { location | view = PullsView OpenPulls })
            in
            case location.view of
                FilesView files ->
                    Just (origin ++ Route.toPath (Repository { location | view = FilesView { files | search = Route.NoSearch } }))

                CommitsView _ ->
                    Just (origin ++ Route.toPath route)

                PullsView OpenPulls ->
                    Just pulls

                PullsView ClosedPulls ->
                    Just (pulls ++ query "is:pr is:closed")

                PullsView AllPulls ->
                    Just (pulls ++ query "is:pr")

        Review location ->
            Just (reviewUrl location)


query : String -> String
query filter =
    Builder.toQuery [ Builder.string "q" filter ]


{-| The API's diff URL identifies the source, while GitHub's web UI uses
separate tabs and file fragments, never Hunker's selected path or ?file=.
-}
reviewUrl : Route.ReviewLocation -> String
reviewUrl location =
    let
        fragment =
            location.target |> Maybe.map (Target.fragment >> (++) "#") |> Maybe.withDefault ""
    in
    case location.subject of
        PullRequest number view ->
            let
                pull =
                    Route.pullRequestUrl { repository = location.repository, number = number }
            in
            case view of
                PullDescription ->
                    pull

                PullConversation anchor ->
                    pull ++ (anchor |> Maybe.map ((++) "#") |> Maybe.withDefault "")

                PullCommits ->
                    pull ++ "/commits"

                PullFiles _ ->
                    pull ++ "/changes" ++ fragment

                PullCommitFiles sha _ ->
                    pull ++ "/commits/" ++ Url.percentEncode sha ++ fragment

                PullSince _ _ _ ->
                    Route.diffUrl location ++ fragment

        Commit _ _ ->
            Route.diffUrl location ++ fragment

        Compare _ _ ->
            Route.diffUrl location ++ fragment


navigation : Maybe RepositoryId -> String -> Html msg
navigation repository current =
    div [ class "github-navigation" ]
        [ a
            (external current
                ++ [ class "app-bar-button github-current"
                   , attribute "aria-label" "Open in GitHub"
                   , attribute "title" "Open in GitHub (g o)"
                   ]
            )
            [ Icon.view Icon.LinkExternal
            , span [ class "app-bar-label" ] [ text "GitHub" ]
            , Keyboard.hint (Keyboard.Global Keyboard.OpenGitHub)
            ]
        , case repository of
            Nothing ->
                text ""

            Just repo ->
                repositoryMenu repo
        ]


external : String -> List (Html.Attribute msg)
external destination =
    [ href destination, target "_blank", rel "noopener noreferrer" ]


repositoryMenu : RepositoryId -> Html msg
repositoryMenu repository =
    let
        base =
            origin ++ "/" ++ Git.repositoryToString repository

        link ( label, suffix ) =
            a (external (base ++ suffix)) [ text label, Icon.view Icon.LinkExternal ]
    in
    div []
        [ button
            [ type_ "button"
            , class "github-destinations"
            , attribute "popovertarget" "github-repository-links"
            , attribute "aria-label" "More GitHub destinations"
            , attribute "title" "More GitHub destinations"
            ]
            [ Icon.view Icon.ChevronDown ]
        , Html.nav
            [ id "github-repository-links", attribute "popover" "auto", attribute "aria-label" "GitHub repository" ]
            (List.map link
                [ ( "Code", "" )
                , ( "Issues", "/issues" )
                , ( "Pull requests", "/pulls" )
                , ( "Actions", "/actions" )
                , ( "Commits", "/commits" )
                , ( "Releases", "/releases" )
                ]
            )
        ]
