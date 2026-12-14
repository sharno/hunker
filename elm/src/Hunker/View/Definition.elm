module Hunker.View.Definition exposing (view)

import Html exposing (Html, aside, button, code, div, p, strong, text)
import Html.Attributes exposing (attribute, class, type_)
import Html.Events exposing (onClick)
import Hunker.ApiError as ApiError
import Hunker.Domain.Definition exposing (State, Target)
import Hunker.Remote exposing (Remote(..))


view : msg -> (Target -> msg) -> State scope -> Html msg
view dismiss choose state =
    let
        panel title body =
            aside [ class "definitions", attribute "aria-label" "Go to definition" ]
                [ div [ class "definitions-heading" ]
                    [ strong [] [ text title ]
                    , button [ type_ "button", onClick dismiss ] [ text "Close" ]
                    ]
                , body
                ]

        candidate target =
            button [ type_ "button", class "definition-choice", onClick (choose target) ]
                [ strong [] [ text (target.path ++ ":" ++ String.fromInt target.line) ]
                , code [] [ text target.signature ]
                ]
    in
    case state of
        NotAsked ->
            text ""

        Loading _ ->
            panel "Go to definition" (p [ attribute "role" "status" ] [ text "Finding definition…" ])

        Failure _ error ->
            panel "Go to definition" (p [ attribute "role" "alert" ] [ text (ApiError.message error) ])

        Success _ { name, targets } ->
            if List.isEmpty targets then
                panel name (p [ attribute "role" "status" ] [ text "No matching definition found." ])

            else
                panel ("Possible definitions of " ++ name) (div [] (List.map candidate targets))
