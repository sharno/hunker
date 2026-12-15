module Hunker.Review.DiffView exposing
    ( FileState
    , Filter(..)
    , FullFileRequest
    , Model
    , SearchMode(..)
    , beginViewed
    , changeFilter
    , closeOptions
    , dismissed
    , fileFailed
    , fileFullFile
    , fileIsReviewed
    , fileIsSourceFoldCollapsed
    , fileLoaded
    , fileState
    , fileVisibility
    , filter
    , filterText
    , finishViewed
    , hasWork
    , hunkVisibility
    , init
    , isFolderCollapsed
    , matches
    , matchesLine
    , optionsOpen
    , refreshProgress
    , requestPath
    , restoreProgress
    , revealFile
    , revealFolders
    , revealHunk
    , revealSource
    , saveErrors
    , saving
    , searchMode
    , selectSearchMode
    , setFileVisibility
    , setHunkVisibility
    , snapshot
    , toggleFolder
    , toggleFullFile
    , toggleOptions
    , toggleReviewed
    , toggleSourceFold
    )

import Dict exposing (Dict)
import Hunker.ApiError exposing (ApiError)
import Hunker.Domain.Activity exposing (Viewed(..))
import Hunker.Domain.Review exposing (FullFile)
import Hunker.Domain.Settings exposing (Visibility(..))
import Hunker.PreparedDiff exposing (PreparedFile)
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Session as Session
import Regex exposing (Regex)
import Set exposing (Set)


type Model
    = Model Details


type alias Details =
    { session : Session.Id
    , files : Dict String FileState
    , filterText : String
    , searchMode : SearchMode
    , filter : Filter
    , collapsedFolders : Set String
    , options : OptionsMenu
    }


type OptionsMenu
    = MenuOpen
    | MenuClosed


{-| A file panel follows its role's default until the user opens or closes
it; then their choice sticks.
-}
type Override
    = Automatic
    | Forced Visibility


{-| Per-file UI state. Files without an entry use `emptyFileState`, one
shared value, so their lazily rendered panels keep a stable identity.
-}
type FileState
    = FileState
        { fullFile : Remote FullFileRequest ApiError FullFile
        , override : Override
        , hunks : Dict String Visibility
        , progress : Progress
        , collapsedSourceFolds : Set String
        }


type SearchMode
    = Literal
    | Regex


{-| The review search, compiled once when it changes rather than per file.
-}
type Filter
    = NoFilter
    | TextFilter String
    | PatternFilter Regex
    | InvalidPattern


type FullFileRequest
    = FullFileRequest Session.Id String


init : Session.Id -> Model
init session =
    Model
        { session = session
        , files = Dict.empty
        , filterText = ""
        , searchMode = Literal
        , filter = NoFilter
        , collapsedFolders = Set.empty
        , options = MenuClosed
        }


emptyFileState : FileState
emptyFileState =
    FileState
        { fullFile = NotAsked
        , override = Automatic
        , hunks = Dict.empty
        , progress = Reading Unviewed
        , collapsedSourceFolds = Set.empty
        }


fileState : String -> Model -> FileState
fileState path (Model details) =
    Dict.get path details.files |> Maybe.withDefault emptyFileState


filterText : Model -> String
filterText (Model details) =
    details.filterText


searchMode : Model -> SearchMode
searchMode (Model details) =
    details.searchMode


filter : Model -> Filter
filter (Model details) =
    details.filter


changeFilter : String -> Model -> Model
changeFilter value (Model details) =
    Model { details | filterText = value, filter = compile details.searchMode value }


selectSearchMode : SearchMode -> Model -> Model
selectSearchMode mode (Model details) =
    Model { details | searchMode = mode, filter = compile mode details.filterText }


compile : SearchMode -> String -> Filter
compile mode text =
    if String.trim text == "" then
        NoFilter

    else
        case mode of
            Literal ->
                TextFilter (String.toLower (String.trim text))

            Regex ->
                Regex.fromString text
                    |> Maybe.map PatternFilter
                    |> Maybe.withDefault InvalidPattern


matchesLine : Filter -> String -> Bool
matchesLine compiled line =
    case compiled of
        NoFilter ->
            False

        InvalidPattern ->
            False

        TextFilter query ->
            String.contains query (String.toLower line)

        PatternFilter expression ->
            Regex.contains expression line


matches : Filter -> PreparedFile -> Bool
matches compiled file =
    case compiled of
        NoFilter ->
            True

        TextFilter query ->
            String.contains query file.searchText

        PatternFilter expression ->
            Regex.contains expression (file.change.path ++ "\n" ++ file.change.patch)

        InvalidPattern ->
            False


optionsOpen : Model -> Bool
optionsOpen (Model details) =
    details.options == MenuOpen


toggleOptions : Model -> Model
toggleOptions (Model details) =
    Model
        { details
            | options =
                case details.options of
                    MenuOpen ->
                        MenuClosed

                    MenuClosed ->
                        MenuOpen
        }


closeOptions : Model -> Model
closeOptions (Model details) =
    Model { details | options = MenuClosed }


fileFullFile : FileState -> Remote FullFileRequest ApiError FullFile
fileFullFile (FileState state) =
    state.fullFile


{-| Shows the full file, hides it again, or retries a failure. A request in
flight is not duplicated.
-}
toggleFullFile : String -> Model -> ( Model, Maybe FullFileRequest )
toggleFullFile path ((Model details) as model) =
    let
        request =
            FullFileRequest details.session path

        setFullFile value =
            updateFile path (\(FileState state) -> FileState { state | fullFile = value }) model
    in
    case fileFullFile (fileState path model) of
        Success _ _ ->
            ( setFullFile NotAsked, Nothing )

        Loading _ ->
            ( model, Nothing )

        NotAsked ->
            ( setFullFile (Loading request), Just request )

        Failure _ _ ->
            ( setFullFile (Loading request), Just request )


fileLoaded : FullFileRequest -> FullFile -> Model -> Model
fileLoaded request value =
    settleFullFile request (Success request value)


fileFailed : FullFileRequest -> ApiError -> Model -> Model
fileFailed request error =
    settleFullFile request (Failure request error)


settleFullFile : FullFileRequest -> Remote FullFileRequest ApiError FullFile -> Model -> Model
settleFullFile request result model =
    let
        path =
            requestPath request
    in
    case fileFullFile (fileState path model) of
        Loading active ->
            if active == request then
                updateFile path (\(FileState state) -> FileState { state | fullFile = result }) model

            else
                model

        NotAsked ->
            model

        Success _ _ ->
            model

        Failure _ _ ->
            model


requestPath : FullFileRequest -> String
requestPath (FullFileRequest _ path) =
    path


toggleFolder : String -> Model -> Model
toggleFolder path (Model details) =
    Model { details | collapsedFolders = toggleSet path details.collapsedFolders }


revealFolders : List String -> Model -> Model
revealFolders paths (Model details) =
    Model { details | collapsedFolders = List.foldl Set.remove details.collapsedFolders paths }


isFolderCollapsed : String -> Model -> Bool
isFolderCollapsed path (Model details) =
    Set.member path details.collapsedFolders


{-| Opens or closes a file panel. The choice overrides the role default for
the rest of the review.
-}
setFileVisibility : String -> Visibility -> Model -> Model
setFileVisibility path visibility =
    updateFile path (\(FileState state) -> FileState { state | override = Forced visibility })


{-| The panel's visibility, given its role default.
-}
fileVisibility : Visibility -> FileState -> Visibility
fileVisibility default (FileState state) =
    case state.override of
        Automatic ->
            default

        Forced visibility ->
            visibility


revealFile : String -> Model -> Model
revealFile path =
    setFileVisibility path Expanded


revealSource : String -> Model -> Model
revealSource path =
    updateFile path (\(FileState file) -> FileState { file | collapsedSourceFolds = Set.empty })


revealHunk : String -> String -> Model -> Model
revealHunk path hunkId =
    updateFile path
        (\(FileState state) ->
            FileState { state | fullFile = NotAsked, override = Forced Expanded, hunks = Dict.insert hunkId Expanded state.hunks }
        )


setHunkVisibility : String -> String -> Visibility -> Model -> Model
setHunkVisibility path hunkId visibility =
    updateFile path (\(FileState state) -> FileState { state | hunks = Dict.insert hunkId visibility state.hunks })


{-| A hunk's visibility, given whether the server found it foldable.
-}
hunkVisibility : Visibility -> String -> FileState -> Visibility
hunkVisibility default hunkId (FileState state) =
    Dict.get hunkId state.hunks |> Maybe.withDefault default


type Progress
    = Reading Viewed
    | Saved Viewed
    | Saving Viewed
    | SaveFailed Viewed ApiError


{-| Only a read started after a successful write can replace that write.
Keep showing the last known value until the new snapshot arrives.
-}
refreshProgress : Model -> Model
refreshProgress (Model details) =
    let
        prepare _ ((FileState file) as original) =
            case file.progress of
                Saved viewed ->
                    FileState { file | progress = Reading viewed }

                Reading _ ->
                    original

                Saving _ ->
                    original

                SaveFailed _ _ ->
                    original
    in
    Model { details | files = Dict.map prepare details.files }


restoreProgress : List ( String, Viewed ) -> Model -> Model
restoreProgress files model =
    let
        restore ( path, viewed ) current =
            let
                (FileState file) =
                    fileState path current
            in
            case ( file.progress, viewed ) of
                ( Reading Unviewed, Unviewed ) ->
                    current

                ( Reading _, _ ) ->
                    updateFile path (\_ -> FileState { file | progress = Saved viewed }) current

                _ ->
                    current
    in
    List.foldl restore model files


hasWork : Model -> Bool
hasWork (Model details) =
    List.any saving (Dict.values details.files)


snapshot : Model -> Model
snapshot (Model details) =
    let
        settled _ ((FileState file) as original) =
            case file.fullFile of
                Loading _ ->
                    FileState { file | fullFile = NotAsked }

                _ ->
                    original
    in
    Model { details | files = Dict.map settled details.files, options = MenuClosed } |> changeFilter ""


saving : FileState -> Bool
saving (FileState file) =
    case file.progress of
        Saving _ ->
            True

        _ ->
            False


dismissed : FileState -> Bool
dismissed (FileState file) =
    case file.progress of
        Reading Dismissed ->
            True

        Saved Dismissed ->
            True

        SaveFailed Dismissed _ ->
            True

        _ ->
            False


saveErrors : Model -> List ( String, ApiError )
saveErrors (Model details) =
    Dict.toList details.files
        |> List.filterMap
            (\( path, FileState file ) ->
                case file.progress of
                    SaveFailed _ error ->
                        Just ( path, error )

                    _ ->
                        Nothing
            )


beginViewed : String -> Model -> Maybe ( Model, Bool )
beginViewed path model =
    let
        (FileState file) =
            fileState path model

        start previous =
            let
                viewed =
                    previous /= Viewed

                next =
                    FileState
                        { file
                            | progress = Saving previous
                            , override =
                                Forced
                                    (if viewed then
                                        Collapsed

                                     else
                                        Expanded
                                    )
                        }
            in
            Just ( updateFile path (always next) model, viewed )
    in
    case file.progress of
        Reading previous ->
            start previous

        Saved previous ->
            start previous

        Saving _ ->
            Nothing

        SaveFailed previous _ ->
            start previous


finishViewed : Session.Id -> String -> Result ApiError Bool -> Model -> Model
finishViewed requested path result ((Model details) as model) =
    let
        (FileState file) =
            fileState path model

        finish updated =
            updateFile path (always (FileState updated)) model
    in
    case file.progress of
        Saving previous ->
            if requested /= details.session then
                model

            else
                case result of
                    Ok viewed ->
                        finish
                            { file
                                | progress =
                                    Saved
                                        (if viewed then
                                            Viewed

                                         else
                                            Unviewed
                                        )
                            }

                    Err error ->
                        finish { file | progress = SaveFailed previous error, override = Forced Expanded }

        _ ->
            model


toggleReviewed : String -> Model -> Model
toggleReviewed path ((Model details) as model) =
    case beginViewed path model of
        Just ( next, viewed ) ->
            finishViewed details.session path (Ok viewed) next

        Nothing ->
            model


fileIsReviewed : FileState -> Bool
fileIsReviewed (FileState file) =
    case file.progress of
        Reading viewed ->
            viewed == Viewed

        Saved viewed ->
            viewed == Viewed

        Saving previous ->
            previous /= Viewed

        SaveFailed previous _ ->
            previous == Viewed


toggleSourceFold : String -> String -> Model -> Model
toggleSourceFold path fold =
    updateFile path (\(FileState state) -> FileState { state | collapsedSourceFolds = toggleSet fold state.collapsedSourceFolds })


fileIsSourceFoldCollapsed : String -> FileState -> Bool
fileIsSourceFoldCollapsed fold (FileState state) =
    Set.member fold state.collapsedSourceFolds


updateFile : String -> (FileState -> FileState) -> Model -> Model
updateFile path transform ((Model details) as model) =
    Model { details | files = Dict.insert path (transform (fileState path model)) details.files }


toggleSet : comparable -> Set comparable -> Set comparable
toggleSet item values =
    if Set.member item values then
        Set.remove item values

    else
        Set.insert item values
