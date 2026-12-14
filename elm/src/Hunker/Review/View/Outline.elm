module Hunker.Review.View.Outline exposing (signature, view)

import Array
import Dict
import Html exposing (Html, button, code, div, span, text)
import Html.Attributes exposing (attribute, class, type_)
import Html.Events exposing (onClick)
import Hunker.ApiError as ApiError
import Hunker.Diff exposing (Side(..))
import Hunker.Domain.Definition as Definition
import Hunker.Domain.Navigation as Nav
import Hunker.Domain.Review exposing (FileChange)
import Hunker.Domain.Settings as Settings exposing (Feature, Settings, Visibility(..))
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Outline as Outline
import Hunker.SourceView as SourceView
import Hunker.View.Icon as Icon


type alias Actions msg a =
    { a | jump : Nav.Location -> msg, toggle : Nav.Symbol -> msg, definition : Definition.Origin -> msg }


type alias Entry =
    { symbol : Nav.Symbol, declaration : Nav.Declaration }


view : Actions msg a -> Settings -> Outline.Model -> List FileChange -> List Nav.Symbol -> Html msg
view actions settings model changes symbols =
    let
        collect symbol files =
            case symbol.declaration of
                Just decl ->
                    Dict.update symbol.location.path (\items -> Just (Entry symbol decl :: Maybe.withDefault [] items)) files

                Nothing ->
                    files

        grouped =
            List.foldr collect Dict.empty symbols

        file change =
            let
                attributes =
                    case Settings.roleVisibility settings change.role of
                        Expanded ->
                            [ attribute "open" "" ]

                        Collapsed ->
                            []

                render entries =
                    Html.details (class "overview-box outline-file" :: attributes)
                        (Html.summary [ class "overview-caption" ] [ Icon.view Icon.ChevronRight, Icon.view Icon.File, span [] [ text change.path ], span [ class "count-badge" ] [ text (String.fromInt (List.length entries)) ] ]
                            :: List.map (row actions settings.syntaxHighlighting model) (List.sortBy (.declaration >> .firstLine) entries)
                        )
            in
            Dict.get change.path grouped |> Maybe.map render
    in
    case List.filterMap file changes of
        [] ->
            div [ class "overview-empty" ] [ text "No changed types or functions found." ]

        files ->
            div [ class "overview-groups" ] files


signature : Side -> Nav.Declaration -> Html msg
signature side decl =
    case ( side, decl.previous ) of
        ( OldSide, _ ) ->
            code [ class "decl-lines" ] [ span [ class "decl-before" ] [ text ("− " ++ decl.header) ] ]

        ( NewSide, Just previous ) ->
            code [ class "decl-lines" ]
                [ span [ class "decl-before" ] [ text ("− " ++ previous) ]
                , span [ class "decl-after" ] [ text ("+ " ++ decl.header) ]
                ]

        ( NewSide, Nothing ) ->
            code [ class "decl-lines" ] [ text decl.header ]


row : Actions msg a -> Feature -> Outline.Model -> Entry -> Html msg
row actions syntax model entry =
    let
        item =
            entry.symbol

        decl =
            entry.declaration

        loc =
            item.location

        content =
            Outline.content item model

        collapsed =
            case content of
                NotAsked ->
                    True

                _ ->
                    False

        line presentation index source =
            let
                number =
                    index + decl.firstLine

                lookup column =
                    actions.definition { path = loc.path, side = loc.side, line = number, column = column }
            in
            div [ class "outline-code-line" ]
                [ button [ type_ "button", onClick (actions.jump { loc | line = number }) ] [ text (String.fromInt number) ]
                , code [] (SourceView.line lookup syntax presentation number source [])
                ]

        toggle =
            button
                [ type_ "button"
                , class "outline-toggle"
                , attribute "aria-expanded"
                    (if collapsed then
                        "false"

                     else
                        "true"
                    )
                , attribute "aria-label"
                    ((if collapsed then
                        "Expand "

                      else
                        "Collapse "
                     )
                        ++ item.label
                    )
                , onClick (actions.toggle item)
                ]
                [ Icon.disclosure collapsed, signature loc.side decl ]

        owner =
            String.split "::" item.label |> List.reverse |> List.drop 1 |> List.reverse |> String.join "::"
    in
    div [ class "outline-entry" ]
        [ div [ class "outline-row" ]
            [ div [ class "outline-title" ]
                [ if String.isEmpty owner then
                    text ""

                  else
                    span [ class "outline-owner" ] [ text owner ]
                , toggle
                ]
            , button [ type_ "button", class "outline-jump", onClick (actions.jump loc), attribute "aria-label" ("View diff for " ++ item.label) ]
                [ text
                    ((if loc.side == OldSide then
                        "L"

                      else
                        "R"
                     )
                        ++ String.fromInt loc.line
                    )
                , Icon.view Icon.Code
                ]
            ]
        , case content of
            NotAsked ->
                text ""

            Loading _ ->
                div [ class "outline-status", attribute "role" "status" ] [ text "Loading source…" ]

            Failure _ error ->
                div [ class "outline-status", attribute "role" "alert" ] [ text (ApiError.message error), button [ type_ "button", onClick (actions.toggle item) ] [ text "Retry" ] ]

            Success _ source ->
                div [ class "outline-code" ]
                    (source.lines |> Array.slice (decl.firstLine - 1) decl.lastLine |> Array.toList |> List.indexedMap (line source.presentation))
        ]
