module Hunker.View.GitHubMarkdown exposing (view)

import Html exposing (Html)
import Html.Attributes exposing (class)
import Markdown


options : Markdown.Options
options =
    let
        defaults =
            Markdown.defaultOptions
    in
    { defaults | githubFlavored = Just { tables = True, breaks = True }, sanitize = True }


view : String -> Html msg
view =
    Markdown.toHtmlWith options [ class "github-markdown" ]
