module Hunker.Review.View.Conversation exposing (view)

import Html exposing (Html, a, article, button, div, header, strong, text)
import Html.Attributes exposing (attribute, class, href, id, type_)
import Html.Events exposing (onClick)
import Hunker.ApiError as ApiError exposing (ApiError)
import Hunker.Domain.Activity exposing (Activity, Check, Detail(..), Event, ReviewState(..))
import Hunker.Domain.Git as Git exposing (Oid)
import Hunker.Remote exposing (Remote(..))
import Hunker.View.GitHubMarkdown as Markdown
import Hunker.View.Time as TimeView
import Url


view : (Oid -> msg) -> Maybe String -> Remote key ApiError Activity -> Html msg
view open selected activity =
    div [ class "pr-conversation" ]
        (case activity of
            Success _ data ->
                [ Html.details [ class "pr-description" ]
                    (Html.summary [] [ text ("Checks (" ++ String.fromInt (List.length data.checks) ++ ")") ] :: List.map check data.checks)
                , div [ class "timeline" ] (List.map (event open selected) data.events)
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


event : (Oid -> msg) -> Maybe String -> Event -> Html msg
event open selected item =
    let
        actor =
            strong [] [ text item.author ]

        time =
            TimeView.view item.at

        comment action body url =
            let
                anchor =
                    Url.fromString url |> Maybe.andThen .fragment
            in
            article (Html.Attributes.classList [ ( "pr-description", True ), ( "is-linked", anchor /= Nothing && selected == anchor ) ] :: (anchor |> Maybe.map (id >> List.singleton) |> Maybe.withDefault []))
                [ header [] [ actor, text (" " ++ action ++ " "), a [ href url ] [ time ] ]
                , if String.isEmpty body then
                    text ""

                  else
                    Markdown.view body
                ]
    in
    case item.detail of
        Comment body url ->
            comment "commented" body url

        Review body url state ->
            comment
                (case state of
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
                )
                body
                url

        Commit oid title ->
            button [ class "timeline-entry", type_ "button", onClick (open oid) ] [ actor, text (" " ++ title ++ " · " ++ Git.shortOid oid ++ " · "), time ]

        Action label ->
            div [ class "timeline-entry" ] [ actor, text (" " ++ label ++ " · "), time ]
