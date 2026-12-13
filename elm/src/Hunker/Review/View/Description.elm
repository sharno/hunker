module Hunker.Review.View.Description exposing (view)

import Html exposing (Html, article, header, p, strong, text)
import Html.Attributes exposing (attribute, class)
import Markdown


options : Markdown.Options
options =
    let
        defaults =
            Markdown.defaultOptions
    in
    { defaults | githubFlavored = Just { tables = True, breaks = True }, sanitize = True }


view : String -> Maybe String -> Html msg
view author description =
    article [ class "pr-description", attribute "aria-label" "Pull request description" ]
        [ header [] [ strong [] [ text author ], text " · Description" ]
        , case description of
            Just body ->
                Markdown.toHtmlWith options [ class "github-markdown" ] body

            Nothing ->
                p [ class "description-empty" ] [ text "No description provided." ]
        ]
