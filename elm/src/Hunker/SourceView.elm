module Hunker.SourceView exposing (FileConfig, Range, columns, file, line, lineAnchor)

import Array
import Html exposing (Html, a, button, span, text)
import Html.Attributes exposing (attribute, class, href, id, type_)
import Html.Events exposing (onClick, preventDefaultOn)
import Hunker.Domain.Settings exposing (Feature(..))
import Hunker.Domain.Source as Source exposing (FoldRegion, Presentation(..))
import Hunker.Target as Target
import Hunker.View.Icon as Icon
import Json.Decode as Decode


type alias Range =
    { start : Int
    , end : Int
    }


type alias FileConfig msg =
    { syntax : Feature
    , namespace : String
    , target : Maybe Target.BlobRange
    , presentation : Presentation
    , isCollapsed : String -> Bool
    , definition : Int -> Int -> msg
    , toggleFold : String -> msg
    }


{-| The DOM id of a source line, GitHub's `L42`.
-}
lineAnchor : Int -> String
lineAnchor number =
    "L" ++ String.fromInt number


file : FileConfig msg -> String -> List (Html msg)
file config source =
    String.lines source
        |> List.indexedMap (\index sourceLine -> ( index + 1, sourceLine ))
        |> List.filter (\( number, _ ) -> not (hiddenLine config number))
        |> List.map (\( number, sourceLine ) -> sourceLineView config number sourceLine)


sourceLineView : FileConfig msg -> Int -> String -> Html msg
sourceLineView config number sourceLine =
    let
        fold =
            foldAt config.presentation number

        collapsed =
            fold
                |> Maybe.map (Source.foldKey config.namespace >> config.isCollapsed)
                |> Maybe.withDefault False
    in
    span
        [ id (lineAnchor number)
        , class ("source-line" ++ boolClass collapsed " is-folded" ++ boolClass (Maybe.map (\r -> min r.first r.last <= number && number <= max r.first r.last) config.target == Just True) " is-target")
        ]
        [ span [ class "line-number" ]
            [ case fold of
                Just region ->
                    button
                        [ type_ "button"
                        , class "source-fold-toggle"
                        , attribute "title" (foldTitle collapsed region)
                        , onClick (config.toggleFold (Source.foldKey config.namespace region))
                        ]
                        [ Icon.disclosure collapsed ]

                Nothing ->
                    span [ class "source-fold-spacer" ] []
            , a [ href ("#" ++ lineAnchor number) ] [ text (String.fromInt number) ]
            ]
        , span [ class "line-code" ]
            (line (config.definition number) config.syntax config.presentation number sourceLine []
                ++ (if collapsed then
                        [ span [ class "source-fold-summary" ]
                            [ text
                                (fold
                                    |> Maybe.map
                                        (\region ->
                                            " … "
                                                ++ String.fromInt (region.endLine - region.startLine)
                                                ++ " lines"
                                        )
                                    |> Maybe.withDefault ""
                                )
                            ]
                        ]

                    else
                        []
                   )
            )
        ]


{-| Rust supplies Unicode character columns for syntax, edits, search and
definition links. Elm slices UTF-16 code units, so index by character only
on lines containing a surrogate pair.
-}
columns : String -> { length : Int, slice : Int -> Int -> String }
columns source =
    if String.any (\char -> Char.toCode char > 0xFFFF) source then
        let
            characters =
                Array.fromList (String.toList source)
        in
        { length = Array.length characters
        , slice = \start end -> Array.slice start end characters |> Array.toList |> String.fromList
        }

    else
        { length = String.length source, slice = \start end -> String.slice start end source }


{-| One source line with Rust-provided syntax spans and inline-change
overlays composed as independent layers.
-}
line : (Int -> msg) -> Feature -> Presentation -> Int -> String -> List Range -> List (Html msg)
line lookup syntax presentation lineNumber source overlays =
    let
        highlights =
            case syntax of
                Enabled ->
                    Source.highlightsAt lineNumber presentation

                Disabled ->
                    Source.highlightsAt lineNumber presentation |> List.filter Source.isIdentifier

        content =
            columns source

        sourceLength =
            content.length

        boundaries =
            0
                :: sourceLength
                :: (List.concatMap (\range -> [ clamp 0 sourceLength range.start, clamp 0 sourceLength range.end ]) overlays
                        ++ List.concatMap (\range -> [ clamp 0 sourceLength range.start, clamp 0 sourceLength range.end ]) highlights
                   )
                |> List.sort
                |> unique

        -- Both layers are ordered. Once a span ends, later segments
        -- never have to scan it again, even on a long generated line.
        segment ( start, end ) ( tokens, changes, rendered ) =
            let
                active =
                    remaining start tokens

                edits =
                    remaining start changes

                token =
                    List.head active |> Maybe.andThen (covering start end)

                changed =
                    List.head edits |> Maybe.andThen (covering start end)

                attributes =
                    case token of
                        Just highlight ->
                            if Source.isIdentifier highlight then
                                [ attribute "data-identifier" "", definitionClick (lookup highlight.start) ]

                            else
                                []

                        Nothing ->
                            []

                classes =
                    [ if syntax == Disabled then
                        Nothing

                      else
                        Maybe.map (.kind >> Source.highlightClass) token
                    , Maybe.map (always "inline-change") changed
                    ]
                        |> List.filterMap identity
                        |> String.join " "

                piece =
                    text (content.slice start end)

                node =
                    if classes == "" && List.isEmpty attributes then
                        piece

                    else
                        span (class classes :: attributes) [ piece ]
            in
            ( active, edits, node :: rendered )
    in
    case ( highlights, overlays ) of
        ( [], [] ) ->
            [ text source ]

        _ ->
            let
                ( _, _, reversed ) =
                    List.foldl segment ( highlights, List.sortBy .start overlays, [] ) (pairs boundaries)
            in
            List.reverse reversed


remaining : Int -> List { range | end : Int } -> List { range | end : Int }
remaining start ranges =
    case ranges of
        first :: rest ->
            if first.end <= start then
                remaining start rest

            else
                ranges

        [] ->
            []


covering : Int -> Int -> { range | start : Int, end : Int } -> Maybe { range | start : Int, end : Int }
covering start end range =
    if range.start <= start && range.end >= end then
        Just range

    else
        Nothing


definitionClick : msg -> Html.Attribute msg
definitionClick jump =
    preventDefaultOn "click"
        (Decode.map2 (||) (Decode.field "metaKey" Decode.bool) (Decode.field "ctrlKey" Decode.bool)
            |> Decode.andThen
                (\modified ->
                    if modified then
                        Decode.succeed ( jump, True )

                    else
                        Decode.fail "Plain clicks select text."
                )
        )


hiddenLine : FileConfig msg -> Int -> Bool
hiddenLine config number =
    Source.isLineHidden config.isCollapsed config.namespace number config.presentation


foldAt : Presentation -> Int -> Maybe FoldRegion
foldAt presentation number =
    Source.foldAt number presentation


foldTitle : Bool -> FoldRegion -> String
foldTitle collapsed region =
    (if collapsed then
        "Expand "

     else
        "Collapse "
    )
        ++ region.label


boolClass : Bool -> String -> String
boolClass enabled value =
    if enabled then
        value

    else
        ""


unique : List comparable -> List comparable
unique values =
    List.foldr
        (\value kept ->
            case kept of
                first :: _ ->
                    if first == value then
                        kept

                    else
                        value :: kept

                [] ->
                    [ value ]
        )
        []
        values


pairs : List value -> List ( value, value )
pairs values =
    List.map2 Tuple.pair values (List.drop 1 values)
