module Hunker.Review.View.Conversation exposing (Config, view)

import Html exposing (Html, a, article, button, div, header, strong, text)
import Html.Attributes exposing (attribute, class, href, id, type_)
import Html.Events exposing (onClick)
import Hunker.ApiError as ApiError exposing (ApiError)
import Hunker.Domain.Activity exposing (Activity, Check, Detail(..), Event, ReviewState(..))
import Hunker.Domain.Git as Git exposing (Oid)
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Collaboration exposing (ReviewThreads(..), Thread)
import Hunker.View.GitHubMarkdown as Markdown
import Hunker.View.Time as TimeView
import Url


{-| `reviewThreads` finds the inline threads a review posted, and `thread`
renders one of them with its file path.
-}
type alias Config msg =
    { openCommit : Oid -> msg
    , reviewThreads : Int -> ReviewThreads
    , thread : String -> Thread -> Html msg
    }


view : Config msg -> Maybe String -> Remote key ApiError Activity -> Html msg
view config selected activity =
    div [ class "pr-conversation" ]
        (case activity of
            Success _ data ->
                [ Html.details [ class "pr-description" ]
                    (Html.summary [] [ text ("Checks (" ++ String.fromInt (List.length data.checks) ++ ")") ] :: List.map check data.checks)
                , -- Newest first. GitHub sends its timeline order, which reversing
                  -- keeps; sorting by time would misplace commits, whose dates
                  -- are authoring dates.
                  div [ class "timeline" ] (List.filterMap (event config selected) (List.reverse data.events))
                ]

            Failure _ error ->
                [ div [ attribute "role" "alert" ] [ text (ApiError.message error) ] ]

            Loading _ ->
                [ text "Loading conversation…" ]

            NotAsked ->
                []
        )


check : Check -> Html msg
check item =
    div [ class "pr-check" ]
        [ case item.url of
            Just url ->
                a [ href url ] [ text item.name ]

            Nothing ->
                text item.name
        , strong [] [ text (String.toLower item.state) ]
        ]


{-| Nothing for a review that only replied to threads shown under the
reviews that opened them, as on GitHub.
-}
event : Config msg -> Maybe String -> Event -> Maybe (Html msg)
event config selected item =
    let
        actor =
            strong [] [ text item.author ]

        time =
            TimeView.view item.at

        comment action body url threads =
            let
                anchor =
                    Url.fromString url |> Maybe.andThen .fragment
            in
            article (Html.Attributes.classList [ ( "pr-description", True ), ( "is-linked", anchor /= Nothing && selected == anchor ) ] :: (anchor |> Maybe.map (id >> List.singleton) |> Maybe.withDefault []))
                (header [] [ actor, text (" " ++ action ++ " "), a [ href url ] [ time ] ]
                    :: (if String.isEmpty body then
                            text ""

                        else
                            Markdown.view body
                       )
                    :: List.map (\( path, thread ) -> config.thread path thread) threads
                )
    in
    case item.detail of
        Comment body url ->
            Just (comment "commented" body url [])

        Review review ->
            let
                threads =
                    review.id |> Maybe.map config.reviewThreads |> Maybe.withDefault NoThreads

                action =
                    case review.state of
                        Approved ->
                            "approved these changes"

                        ChangesRequested ->
                            "requested changes"

                        Commented ->
                            "reviewed"

                        DismissedReview ->
                            "left a dismissed review"

                        Pending ->
                            "started a review"
            in
            case threads of
                Opened opened ->
                    Just (comment action review.bodyHtml review.url opened)

                RepliesOnly ->
                    if review.state == Commented && String.isEmpty review.bodyHtml then
                        Nothing

                    else
                        Just (comment action review.bodyHtml review.url [])

                NoThreads ->
                    Just (comment action review.bodyHtml review.url [])

        Commit oid title ->
            Just (button [ class "timeline-entry", type_ "button", onClick (config.openCommit oid) ] [ actor, text (" " ++ title ++ " · " ++ Git.shortOid oid ++ " · "), time ])

        Action label ->
            Just (div [ class "timeline-entry" ] [ actor, text (" " ++ label ++ " · "), time ])
