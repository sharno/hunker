module Hunker.Review.FileIndex exposing
    ( File
    , FileIndex
    , analysis
    , change
    , changes
    , clearAnalysis
    , files
    , fromChanges
    , functions
    , get
    , hunkMoves
    , hunkNote
    , moveAt
    , navigation
    , prepared
    , withAnalysis
    )

import Dict exposing (Dict)
import Hunker.Diff as Diff
import Hunker.Domain.Navigation as Navigation
import Hunker.Domain.Review exposing (AnalysisFeature(..), AnalysisFile, AnalysisSnapshot, FileChange, FunctionTarget, HunkNote, MovedBlock)
import Hunker.PreparedDiff as PreparedDiff exposing (PreparedFile)
import Hunker.Review.MoveIndex as MoveIndex exposing (FileMoves)
import Hunker.SemanticMove exposing (Endpoint(..))


{-| The ordered files in a review and their prepared patches are one value.

The ordered list is the source of truth; the path lookup is rebuilt from it
on every change, so rendered order and lookup cannot drift apart.

-}
type FileIndex
    = FileIndex
        { navigation : Navigation.Index
        , ordered : List File
        , byPath : Dict String File
        }


type File
    = File
        { prepared : PreparedFile
        , analysis : Maybe AnalysisFile
        , moves : FileMoves
        , links : Dict String (List ( Endpoint, MovedBlock ))
        , hunkNotes : Dict String HunkNote
        }


fromChanges : List FileChange -> FileIndex
fromChanges orderedChanges =
    fromFiles Navigation.empty
        (List.map
            (\fileChange ->
                File
                    { prepared = PreparedDiff.prepare fileChange
                    , analysis = Nothing
                    , moves = MoveIndex.emptyFile
                    , links = Dict.empty
                    , hunkNotes = Dict.empty
                    }
            )
            orderedChanges
        )


fromFiles : Navigation.Index -> List File -> FileIndex
fromFiles nav ordered =
    FileIndex
        { navigation = nav
        , ordered = ordered
        , byPath = Dict.fromList (List.map (\file -> ( (change file).path, file )) ordered)
        }


navigation : FileIndex -> Navigation.Index
navigation (FileIndex index) =
    index.navigation


mapFiles : Navigation.Index -> (File -> File) -> FileIndex -> FileIndex
mapFiles nav transform (FileIndex index) =
    fromFiles nav (List.map transform index.ordered)


files : FileIndex -> List File
files (FileIndex index) =
    index.ordered


changes : FileIndex -> List FileChange
changes =
    files >> List.map change


get : String -> FileIndex -> Maybe File
get path (FileIndex index) =
    Dict.get path index.byPath


prepared : File -> PreparedFile
prepared (File file) =
    file.prepared


change : File -> FileChange
change =
    prepared >> .change


{-| Present only while a completed analysis snapshot decorates the file.
-}
analysis : File -> Maybe AnalysisFile
analysis (File file) =
    file.analysis


moveAt : Endpoint -> Int -> File -> Maybe MovedBlock
moveAt endpoint line (File file) =
    MoveIndex.get endpoint line file.moves


{-| Emit one comparison per endpoint, even when a move spans many lines.
-}
hunkMoves : String -> File -> List ( Endpoint, MovedBlock )
hunkMoves hunkId (File file) =
    Dict.get hunkId file.links |> Maybe.withDefault []


indexLinks : FileMoves -> List Diff.Hunk -> Dict String (List ( Endpoint, MovedBlock ))
indexLinks moves hunks =
    let
        link line =
            let
                ( side, number ) =
                    Diff.lineAnchor line

                endpoint =
                    case side of
                        Diff.OldSide ->
                            Source

                        Diff.NewSide ->
                            Destination
            in
            case MoveIndex.get endpoint number moves of
                Just moved ->
                    if (endpoint == Source && moved.fromLine == number) || (endpoint == Destination && moved.toLine == number) then
                        Just ( endpoint, moved )

                    else
                        Nothing

                Nothing ->
                    Nothing
    in
    List.filterMap
        (\hunk ->
            case List.filterMap link hunk.lines of
                [] ->
                    Nothing

                links ->
                    Just ( hunk.id, links )
        )
        hunks
        |> Dict.fromList


{-| Hunk metadata prepared by the server.
-}
hunkNote : String -> File -> Maybe HunkNote
hunkNote hunkId (File file) =
    Dict.get hunkId file.hunkNotes


functions : File -> List FunctionTarget
functions (File file) =
    case Maybe.map .hunks file.analysis of
        Just (FeatureComplete notes) ->
            List.concatMap .functions notes

        Just FeatureDisabled ->
            []

        Just (FeatureSkipped _) ->
            []

        Nothing ->
            []


clearAnalysis : FileIndex -> FileIndex
clearAnalysis =
    mapFiles Navigation.empty
        (\(File file) ->
            File
                { file
                    | prepared = PreparedDiff.clearWordRanges file.prepared
                    , analysis = Nothing
                    , moves = MoveIndex.emptyFile
                    , links = Dict.empty
                    , hunkNotes = Dict.empty
                }
        )


withAnalysis : AnalysisSnapshot -> FileIndex -> FileIndex
withAnalysis snapshot =
    let
        moves =
            MoveIndex.fromList snapshot.moves
    in
    mapFiles snapshot.navigation
        (\(File file) ->
            let
                path =
                    file.prepared.change.path

                analyzed =
                    Dict.get path snapshot.files

                fileMoves =
                    MoveIndex.file path moves
            in
            File
                { file
                    | prepared =
                        case Maybe.map .wordDiff analyzed of
                            Just (FeatureComplete words) ->
                                PreparedDiff.withWordDiff words file.prepared

                            Just FeatureDisabled ->
                                file.prepared

                            Just (FeatureSkipped _) ->
                                file.prepared

                            Nothing ->
                                file.prepared
                    , analysis = analyzed
                    , moves = fileMoves
                    , links = indexLinks fileMoves file.prepared.hunks
                    , hunkNotes =
                        case Maybe.map .hunks analyzed of
                            Just (FeatureComplete notes) ->
                                Dict.fromList (List.map (\note -> ( Diff.hunkId note.oldStart note.newStart, note )) notes)

                            Just FeatureDisabled ->
                                Dict.empty

                            Just (FeatureSkipped _) ->
                                Dict.empty

                            Nothing ->
                                Dict.empty
                }
        )
