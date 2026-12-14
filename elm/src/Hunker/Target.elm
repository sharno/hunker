module Hunker.Target exposing (BlobRange, Lines, Point, Target(..), blobFragment, commentAnchor, commentRange, contains, formatPoint, fragment, highlight, parse, parseBlob, point, single, touches)

import Dict
import Hunker.Diff as Diff exposing (Side(..))


type Target
    = File String
    | Selection String Lines
    | Comment Int


type alias Point =
    { side : Side, number : Int }


type alias Lines =
    { first : Point, last : Point }


type alias BlobRange =
    { first : Int, last : Int }


single : Side -> Int -> Lines
single side number =
    let
        position =
            { side = side, number = number }
    in
    { first = position, last = position }


{-| Both endpoints must be in a single real hunk. Compare their patch
positions, not their line numbers: a deletion can precede an addition with
a lower number. GitHub anchors unchanged context on the new side.
-}
commentRange : List Diff.Hunk -> Lines -> Maybe Lines
commentRange hunks lines =
    let
        find requested index remaining =
            case remaining of
                [] ->
                    Nothing

                line :: rest ->
                    let
                        ( side, number ) =
                            Diff.lineAnchor line

                        matches =
                            case line of
                                Diff.ContextLine context ->
                                    requested == Point OldSide context.old || requested == Point NewSide context.new

                                _ ->
                                    requested == Point side number
                    in
                    if matches then
                        Just ( index, Point side number )

                    else
                        find requested (index + 1) rest

        inHunk hunk =
            Maybe.map2
                (\( start, first ) ( end, last ) ->
                    if start <= end then
                        Lines first last

                    else
                        Lines last first
                )
                (find lines.first 0 hunk.lines)
                (find lines.last 0 hunk.lines)
    in
    hunks
        |> List.filter (touches lines)
        |> List.filterMap inHunk
        |> List.head


parse : String -> Maybe Target
parse raw =
    if String.startsWith "diff-" raw then
        let
            anchor =
                String.left 69 raw

            suffix =
                String.dropLeft 69 raw
        in
        if String.length anchor /= 69 || not (String.all Char.isHexDigit (String.dropLeft 5 anchor)) then
            Nothing

        else if String.isEmpty suffix then
            Just (File anchor)

        else
            Maybe.map (Selection anchor) (range point Lines suffix)

    else if String.startsWith "discussion_r" raw then
        Maybe.map Comment (positive (String.dropLeft 12 raw))

    else if String.startsWith "r" raw then
        Maybe.map Comment (positive (String.dropLeft 1 raw))

    else
        Nothing


positive : String -> Maybe Int
positive raw =
    if String.all Char.isDigit raw then
        String.toInt raw
            |> Maybe.andThen
                (\n ->
                    if n > 0 then
                        Just n

                    else
                        Nothing
                )

    else
        Nothing


point : String -> Maybe Point
point raw =
    case String.uncons raw of
        Just ( 'L', number ) ->
            Maybe.map (Point OldSide) (positive number)

        Just ( 'R', number ) ->
            Maybe.map (Point NewSide) (positive number)

        _ ->
            Nothing


range : (String -> Maybe a) -> (a -> a -> b) -> String -> Maybe b
range parseOne make raw =
    case String.split "-" raw of
        [ first ] ->
            Maybe.map (\n -> make n n) (parseOne first)

        [ first, last ] ->
            Maybe.map2 make (parseOne first) (parseOne last)

        _ ->
            Nothing


parseBlob : String -> Maybe BlobRange
parseBlob =
    range
        (\s ->
            if String.startsWith "L" s then
                positive (String.dropLeft 1 s)

            else
                Nothing
        )
        BlobRange


blobFragment : BlobRange -> String
blobFragment lines =
    formatRange (\n -> "L" ++ String.fromInt n) lines.first lines.last


formatRange : (a -> String) -> a -> a -> String
formatRange format first last =
    if first == last then
        format first

    else
        format first ++ "-" ++ format last


commentAnchor : Int -> String
commentAnchor id =
    "discussion_r" ++ String.fromInt id


fragment : Target -> String
fragment target =
    case target of
        Comment id ->
            commentAnchor id

        File anchor ->
            anchor

        Selection anchor lines ->
            anchor ++ formatRange formatPoint lines.first lines.last


formatPoint : Point -> String
formatPoint p =
    case p.side of
        OldSide ->
            "L" ++ String.fromInt p.number

        NewSide ->
            "R" ++ String.fromInt p.number


contains : Lines -> Side -> Int -> Bool
contains lines side number =
    if lines.first.side == lines.last.side then
        side == lines.first.side && min lines.first.number lines.last.number <= number && number <= max lines.first.number lines.last.number

    else
        List.member (Point side number) [ lines.first, lines.last ]


{-| A range crossing sides follows unified patch order. Resolve both
numbers of a context row to the same position once per rendered chunk.
-}
highlight : Maybe Target -> List Diff.SplitRow -> (Side -> Int -> Bool)
highlight target rows =
    case target of
        Just (Selection _ lines) ->
            if lines.first.side == lines.last.side then
                contains lines

            else
                let
                    positions index line =
                        case line of
                            Diff.ContextLine both ->
                                [ ( -both.old, index ), ( both.new, index ) ]

                            Diff.AddedLine added ->
                                [ ( added.new, index ) ]

                            Diff.RemovedLine removed ->
                                [ ( -removed.old, index ) ]

                    indexByLine =
                        Diff.unifiedLines rows |> List.indexedMap positions |> List.concat |> Dict.fromList

                    position p =
                        Dict.get
                            (if p.side == OldSide then
                                -p.number

                             else
                                p.number
                            )
                            indexByLine
                in
                case ( position lines.first, position lines.last ) of
                    ( Just start, Just end ) ->
                        \side number ->
                            case position (Point side number) of
                                Just i ->
                                    min start end <= i && i <= max start end

                                Nothing ->
                                    False

                    _ ->
                        \_ _ -> False

        _ ->
            \_ _ -> False


touches : Lines -> Diff.Hunk -> Bool
touches lines hunk =
    let
        intersects side start count =
            count > 0 && (contains lines side start || List.any (\p -> p.side == side && start <= p.number && p.number < start + count) [ lines.first, lines.last ])
    in
    intersects OldSide hunk.oldStart hunk.oldCount || intersects NewSide hunk.newStart hunk.newCount
