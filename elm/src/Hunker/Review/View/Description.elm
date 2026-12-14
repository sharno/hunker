module Hunker.Review.View.Description exposing (view)

import Html exposing (Html, article, header, p, strong, text)
import Html.Attributes exposing (attribute, class)
import Hunker.View.GitHubMarkdown as GitHubMarkdown


view : String -> Maybe String -> Html msg
view author description =
    article [ Html.Attributes.id "pr-description", class "pr-description", attribute "aria-label" "Pull request description" ]
        [ header [] [ strong [] [ text author ], text " · Description" ]
        , case description of
            Just body ->
                GitHubMarkdown.view body

            Nothing ->
                p [ class "description-empty" ] [ text "No description provided." ]
        ]
