module Hunker.View.GitHubMarkdown exposing (view)

import Html exposing (Html)
import Html.Attributes exposing (class, property)
import Json.Encode as Encode


view : String -> Html msg
view body =
    Html.node "hunker-markdown"
        [ class "github-markdown", property "markdown" (Encode.string body) ]
        []
