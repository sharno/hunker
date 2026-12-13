module Hunker.Review.DiffView exposing
    ( FileState
    , Filter(..)
    , FullFileRequest
    , Model
    , SearchMode(..)
    , changeFilter
    , closeOptions
    , fileFailed
    , fileFullFile
    , fileIsReviewed
    , fileIsSourceFoldCollapsed
    , fileLoaded
    , fileState
    , fileVisibility
    , filter
    , filterText
    , hunkVisibility
    , init
    , isFolderCollapsed
    , matches
    , optionsOpen
    , requestPath
    , revealFile
    , revealHunk
    , revealSource
    , searchMode
    , selectSearchMode
    , setFileVisibility
    , setHunkVisibility
    , toggleFolder
    , toggleFullFile
    , toggleOptions
    , toggleReviewed
    , toggleSourceFold
    )

import Dict exposing (Dict)
import Hunker.ApiError exposing (ApiError)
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
        , reviewed : Bool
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
        , reviewed = False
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


{-| Marking a file reviewed also collapses it; unmarking opens it again.
-}
toggleReviewed : String -> Model -> Model
toggleReviewed path =
    updateFile path
        (\(FileState state) ->
            FileState
                { state
                    | reviewed = not state.reviewed
                    , override =
                        Forced
                            (if state.reviewed then
                                Expanded

                             else
                                Collapsed
                            )
                }
        )


fileIsReviewed : FileState -> Bool
fileIsReviewed (FileState state) =
    state.reviewed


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
