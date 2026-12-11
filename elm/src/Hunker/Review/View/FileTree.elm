module Hunker.Review.View.FileTree exposing (Config, view)

import Html exposing (Html, button, div, span, text)
import Html.Attributes exposing (attribute, class, classList, style, type_)
import Html.Events exposing (onClick)
import Hunker.Domain.Review as Review exposing (FileChange)
import Hunker.FileTree exposing (Tree(..))
import Hunker.View.Icon as Icon


type alias Config msg =
    { selectedPath : Maybe String
    , isReviewed : String -> Bool
    , isCollapsed : String -> Bool
    , toggleFolder : String -> msg
    , selectFile : String -> msg
    }


view : Config msg -> List (Tree FileChange) -> Html msg
view config forest =
    div [ class "file-tree" ] (List.map (node config 0) forest)


node : Config msg -> Int -> Tree FileChange -> Html msg
node config depth tree =
    case tree of
        Folder name path children ->
            let
                collapsed =
                    config.isCollapsed path
            in
            div [ class "file-tree-folder" ]
                [ button
                    [ type_ "button"
                    , class "folder-row"
                    , attribute "aria-expanded"
                        (if collapsed then
                            "false"

                         else
                            "true"
                        )
                    , style "padding-left" (String.fromInt (depth * 16 + 8) ++ "px")
                    , onClick (config.toggleFolder path)
                    ]
                    [ span [ class "folder-chevron" ] [ Icon.disclosure collapsed ]
                    , span [ class "folder-icon" ] [ Icon.view Icon.Directory ]
                    , span [ class "file-copy" ] [ text name ]
                    ]
                , if collapsed then
                    text ""

                  else
                    div [] (List.map (node config (depth + 1)) children)
                ]

        Leaf name file ->
            let
                reviewed =
                    config.isReviewed file.path
            in
            button
                [ type_ "button"
                , classList [ ( "file-row", True ), ( "is-active", Just file.path == config.selectedPath ), ( "is-reviewed", reviewed ) ]
                , style "padding-left" (String.fromInt (depth * 16 + 32) ++ "px")
                , attribute "title" (file.path ++ "  +" ++ String.fromInt file.additions ++ " −" ++ String.fromInt file.deletions)
                , onClick (config.selectFile file.path)
                ]
                [ span [ class "file-icon" ] [ Icon.view Icon.File ]
                , span [ class "file-copy" ] [ span [ class "file-name" ] [ text name ] ]
                , if reviewed then
                    span [ class "file-status is-reviewed", attribute "title" "Reviewed" ] [ Icon.view Icon.Check ]

                  else
                    span [ class ("file-status status-" ++ Review.fileStatusToString file.status), attribute "title" (Review.fileStatusToString file.status) ]
                        [ Icon.view (Icon.fileStatus file.status) ]
                ]
