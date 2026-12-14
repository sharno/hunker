module Hunker.CommandPalette exposing (Model, Msg(..), init, results, update, view)

import Html exposing (Html, div, input, span, text)
import Html.Attributes exposing (attribute, class, id, placeholder, value)
import Html.Events exposing (onClick, onInput, preventDefaultOn)
import Hunker.Keyboard as Keyboard exposing (Binding, Command(..), GlobalCommand(..))
import Hunker.View.Icon as Icon
import Json.Decode as Decode


type alias Model =
    { query : String, cursor : Int }


type Msg
    = Search String
    | Move Int
    | Choose Command


init : Model
init =
    { query = "", cursor = 0 }


update : Msg -> Model -> ( Model, Maybe Command )
update msg model =
    case msg of
        Search query ->
            ( { query = query, cursor = 0 }, Nothing )

        Move cursor ->
            ( { model | cursor = cursor }, Nothing )

        Choose command ->
            ( model, Just command )


results : Keyboard.Page -> String -> List Binding
results page query =
    let
        unique binding rest =
            if List.member binding.command [ Global Dismiss, Global OpenPalette ] || List.any (.command >> (==) binding.command) rest then
                rest

            else
                binding :: rest

        words =
            String.toLower query |> String.trimLeft |> String.replace ">" "" |> String.words

        rank binding =
            let
                label =
                    String.toLower binding.description

                score word =
                    case List.head (String.indexes word label) of
                        Just offset ->
                            Just offset

                        Nothing ->
                            subsequence (String.toList word) (String.toList label) 100
            in
            List.foldl (\word total -> Maybe.map2 (+) total (score word)) (Just 0) words
                |> Maybe.map (\score_ -> ( score_, binding ))
    in
    Keyboard.sections page
        |> List.concatMap .bindings
        |> List.foldl unique []
        |> List.reverse
        |> List.filterMap rank
        |> List.sortBy Tuple.first
        |> List.map Tuple.second


subsequence : List Char -> List Char -> Int -> Maybe Int
subsequence query label cost =
    case ( query, label ) of
        ( [], _ ) ->
            Just cost

        ( _, [] ) ->
            Nothing

        ( character :: rest, next :: more ) ->
            if character == next then
                subsequence rest more cost

            else
                subsequence query more (cost + 1)


view : Keyboard.Page -> Model -> Html Msg
view page model =
    let
        matches =
            results page model.query

        count =
            List.length matches

        cursor =
            modBy (max 1 count) model.cursor

        rowId index =
            "command-" ++ String.fromInt index

        keydown key =
            case key of
                "ArrowDown" ->
                    Decode.succeed ( Move (cursor + 1), True )

                "ArrowUp" ->
                    Decode.succeed ( Move (cursor - 1), True )

                "Home" ->
                    Decode.succeed ( Move 0, True )

                "End" ->
                    Decode.succeed ( Move (count - 1), True )

                "Enter" ->
                    case List.head (List.drop cursor matches) of
                        Just binding ->
                            Decode.succeed ( Choose binding.command, True )

                        Nothing ->
                            Decode.fail "no match"

                _ ->
                    Decode.fail "editing"

        row index binding =
            div
                [ id (rowId index)
                , attribute "role" "option"
                , attribute "aria-selected"
                    (if cursor == index then
                        "true"

                     else
                        "false"
                    )
                , onClick (Choose binding.command)
                ]
                [ span [] [ text binding.description ], Keyboard.hint binding.command ]
    in
    div [ class "command-palette" ]
        [ div [ class "command-search" ]
            [ Icon.view Icon.Search
            , input
                [ id "command-query"
                , attribute "role" "combobox"
                , attribute "aria-label" "Search commands"
                , attribute "aria-controls" "command-list"
                , attribute "aria-expanded" "true"
                , attribute "autocomplete" "off"
                , attribute "aria-activedescendant"
                    (if count == 0 then
                        ""

                     else
                        rowId cursor
                    )
                , placeholder "Type a command"
                , value model.query
                , onInput Search
                , preventDefaultOn "keydown"
                    (Decode.field "isComposing" Decode.bool
                        |> Decode.andThen
                            (\composing ->
                                if composing then
                                    Decode.fail "composing"

                                else
                                    Decode.field "key" Decode.string |> Decode.andThen keydown
                            )
                    )
                ]
                []
            , Html.button [ attribute "type" "button", attribute "aria-label" "Close", onClick (Choose (Global Dismiss)) ] [ Keyboard.hint (Global Dismiss) ]
            ]
        , div [ id "command-list", attribute "role" "listbox", attribute "aria-label" "Commands" ] (List.indexedMap row matches)
        , if count == 0 then
            div [ class "command-empty", attribute "role" "status" ] [ text "No matching commands" ]

          else
            div [ class "command-footer" ] [ text "↑ ↓ to navigate    Enter to run    Esc to close" ]
        ]
