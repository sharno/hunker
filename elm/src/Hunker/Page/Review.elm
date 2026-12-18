module Hunker.Page.Review exposing
    ( Model
    , Msg(..)
    , ReadyMsg(..)
    , Snapshot
    , githubLocation
    , init
    , location
    , navigate
    , snapshot
    , startHighlights
    , title
    , update
    , view
    )

import Html exposing (Html, a, aside, button, code, div, h1, header, main_, p, section, span, strong, text)
import Html.Attributes exposing (attribute, class, classList, disabled, href, type_)
import Html.Events exposing (onClick)
import Html.Keyed as Keyed
import Html.Lazy as Lazy
import Hunker.Api as Api
import Hunker.ApiError as ApiError exposing (ApiError)
import Hunker.Diff as Diff
import Hunker.Domain.Activity as Activity
import Hunker.Domain.Definition as Definition
import Hunker.Domain.FileRole as FileRole
import Hunker.Domain.Git as Git
import Hunker.Domain.Landing exposing (Candidate, MergeAction, MergeMethod, PullStatus, ReviewerChange)
import Hunker.Domain.Navigation as Navigation
import Hunker.Domain.Review exposing (AnalysisSnapshot, CommentAnchor(..), FileChange, FullFile, HeadFreshness(..), PullCommit, ReviewAction, ReviewComment, ReviewDocument, ReviewSource(..), Revision(..))
import Hunker.Domain.Settings as Settings exposing (Change, Feature(..), ReviewScope(..), Settings, ViewMode(..), Visibility(..), Whitespace(..))
import Hunker.Effect as Effect exposing (Effect)
import Hunker.FileTree as FileTree exposing (Tree)
import Hunker.Keyboard as Keyboard
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Analysis as Analysis
import Hunker.Review.Collaboration as Collaboration
import Hunker.Review.DiffView as DiffView exposing (SearchMode)
import Hunker.Review.FileIndex as FileIndex
import Hunker.Review.Highlights as Highlights
import Hunker.Review.Landing as Landing
import Hunker.Review.Outline as Outline
import Hunker.Review.ReviewerRequests as ReviewerRequests
import Hunker.Review.Session as Session
import Hunker.Review.View.Collaboration as CollaborationView
import Hunker.Review.View.Conversation as Conversation
import Hunker.Review.View.Description as Description
import Hunker.Review.View.DiffPanel as DiffPanelView
import Hunker.Review.View.FileTree as FileTreeView
import Hunker.Review.View.Highlights as HighlightsView
import Hunker.Review.View.Landing as LandingView
import Hunker.Review.View.Navigator as Navigator
import Hunker.Review.View.Toolbar as ToolbarView
import Hunker.Route as Route exposing (PullView(..), ReviewLocation, ReviewSubject(..))
import Hunker.Target as Target exposing (Target(..))
import Hunker.View.Definition as DefinitionView
import Hunker.View.Icon as Icon
import Hunker.View.Time as TimeView


type alias Model =
    { location : ReviewLocation
    , review : ReviewState
    , loads : Int
    }


type ReviewState
    = ReviewLoading Load
    | ReviewFailure Load ApiError
    | ReviewReady ReadyReview


{-| One request for a review document. The attempt counter distinguishes a
refresh from the load it replaces, so an older response cannot win.
-}
type Load
    = Load String Int


type alias ReadyReview =
    { session : Session.Id
    , document : ReviewDocument
    , groups : List FileGroup
    , analysis : Analysis.State
    , kind : ReviewKind
    , diff : DiffView.Model
    , reload : Reload
    , definition : Definition.State Session.Id
    , sidebar : Navigator.Mode
    , highlights : Highlights.State
    , outline : Outline.Model
    , hunkCursor : Maybe HunkPosition
    }


{-| The hunk `n` and `p` last landed on. It counts only while its file is
still the selected one; otherwise stepping starts from the selected file.
-}
type alias HunkPosition =
    { path : String
    , hunk : String
    }


type Direction
    = Forward
    | Backward


{-| The files of one role group as the sidebar shows them. Groups run from
code to generated material, and panels follow the same order.
-}
type alias FileGroup =
    { group : FileRole.Group
    , tree : List (Tree FileChange)
    }


{-| Only a pull request has commits, a revision to poll, and GitHub threads.
-}
type ReviewKind
    = PullReview Collaboration.Model
    | ChangeReview


{-| A refresh keeps the ready review on screen until its replacement arrives.
-}
type Reload
    = Settled
    | Reloading Load
    | Checking Load
    | NewRevision
    | ReloadFailed ApiError


type Msg
    = ReviewLoaded Load ReviewDocument
    | ReviewFailed Load ApiError
    | Refreshed
    | Revalidate
    | ReadyMsg ReadyMsg


{-| Messages that only a ready review can receive.
-}
type ReadyMsg
    = ChangedSetting Change
    | SelectedPullView PullView
    | SelectedFile String
    | ScrolledToFile String
    | ChangedFilter String
    | SelectedSearchMode SearchMode
    | ToggledFolder String
    | ToggledDiffOptions
    | ClosedDiffOptions
    | AnalysisLoaded Analysis.Identity AnalysisSnapshot
    | AnalysisFailed Analysis.Identity ApiError
    | ToggledFullFile String
    | FullFileLoaded DiffView.FullFileRequest FullFile
    | FullFileFailed DiffView.FullFileRequest ApiError
    | SetFileVisibility String Visibility
    | SetHunkVisibility String String Visibility
    | ToggledSourceFold String String
    | SelectedSidebar Navigator.Mode
    | SelectedSurface Route.Surface
    | ToggleOutline Navigation.Symbol
    | CollapseOutline
    | OutlineLoaded Outline.Request (Result ApiError FullFile)
    | GenerateHighlights
    | HighlightsCompleted Highlights.Request (Result ApiError Highlights.Report)
    | SelectedThread ReviewComment
    | ChangedThreadFilter Collaboration.ThreadFilter
    | LoadedActivity Session.Id Activity.Activity
    | ActivityFailed Session.Id ApiError
    | ViewedResult Session.Id String (Result ApiError Bool)
    | ToggledResolution String Int
    | ResolutionResult Collaboration.ResolutionRequest (Result ApiError Bool)
    | ToggledReviewed String
    | SelectedHunk HunkPosition
    | SelectedLine String Diff.Side Int
    | FocusSettled
    | Shortcut Keyboard.ReviewCommand
    | CommitsLoaded Session.Id (List PullCommit)
    | CommitsFailed Session.Id ApiError
    | RevisionLoaded Session.Id Revision
    | RevisionFailed Session.Id ApiError
    | CommentsLoaded Session.Id (List ReviewComment)
    | CommentsFailed Session.Id ApiError
    | ToggledThread String Int
    | ChangedReply String Int String
    | SubmittedReply String Int
    | ReplyLoaded Collaboration.ReplyRequest ReviewComment
    | ReplyFailed Collaboration.ReplyRequest ApiError
    | ChangedReviewBody String
    | SubmittedReview ReviewAction
    | ReviewSubmitted Collaboration.ReviewRequest ReviewAction
    | ReviewSubmitFailed Collaboration.ReviewRequest ApiError
    | FindDefinition Definition.Origin
    | DefinitionLoaded (Definition.Request Session.Id) (Result ApiError Definition.Resolution)
    | ChooseDefinition Definition.Target
    | SelectedGutter String Target.Point
    | OpenedInlineComposer Collaboration.Anchor
    | ChangedInlineBody String String
    | CancelledInlineComposer String
    | SubmittedInlineComment String
    | InlineCommentLoaded Collaboration.InlineRequest ReviewComment
    | InlineCommentFailed Collaboration.InlineRequest ApiError
    | LandingStatusLoaded Landing.StatusRequest PullStatus
    | LandingStatusFailed Landing.StatusRequest ApiError
    | ChoseMergeMethod MergeMethod
    | ConfirmedLanding MergeAction
    | CancelledLanding
    | SubmittedLanding MergeAction
    | LandingSucceeded Landing.Request PullStatus
    | LandingFailed Landing.Request ApiError
    | ToggledReviewerPicker Bool
    | ChangedReviewerQuery String
    | ReviewerSearchDue ReviewerRequests.SearchRequest
    | ReviewerCandidatesLoaded ReviewerRequests.SearchRequest (List Candidate)
    | ReviewerCandidatesFailed ReviewerRequests.SearchRequest ApiError
    | SubmittedReviewerChange ReviewerChange
    | ReviewerChangeSucceeded ReviewerRequests.ChangeRequest PullStatus
    | ReviewerChangeFailed ReviewerRequests.ChangeRequest ApiError


{-| A cached review has no route, focus, or outstanding actions. Its file
index and collaboration data are scoped to exactly one base and head.
-}
type Snapshot
    = Snapshot { document : ReviewDocument, groups : List FileGroup, analysis : Analysis.State, kind : ReviewKind, diff : DiffView.Model, highlights : Highlights.State }


work : ReadyReview -> Collaboration.Work
work ready =
    if DiffView.hasWork ready.diff then
        Collaboration.Sending

    else
        case ready.kind of
            PullReview collaboration ->
                Collaboration.work collaboration

            ChangeReview ->
                Collaboration.Idle


hasWork : ReadyReview -> Bool
hasWork ready =
    work ready /= Collaboration.Idle


snapshot : Model -> Maybe Snapshot
snapshot model =
    case model.review of
        ReviewReady ready ->
            if work ready == Collaboration.Sending then
                Nothing

            else
                let
                    kind =
                        case ready.kind of
                            ChangeReview ->
                                ChangeReview

                            PullReview collaboration ->
                                PullReview (Collaboration.snapshot collaboration)
                in
                Just (Snapshot { document = ready.document, groups = ready.groups, analysis = ready.analysis, kind = kind, diff = DiffView.snapshot ready.diff, highlights = ready.highlights })

        ReviewFailure _ _ ->
            Nothing

        ReviewLoading _ ->
            Nothing


init : Settings -> Maybe Snapshot -> ReviewLocation -> ( Model, Effect Msg )
init settings previous reviewLocation =
    let
        load =
            Load (Route.diffUrl reviewLocation) 1

        model =
            { location = reviewLocation, review = ReviewLoading load, loads = 1 }
    in
    case previous of
        Just ((Snapshot saved) as cached) ->
            startReady settings (Just ( cached, load )) saved.document model

        Nothing ->
            ( model, fetch load )


fetch : Load -> Effect Msg
fetch ((Load url _) as load) =
    Api.fetchReview url (ReviewLoaded load) (ReviewFailed load)


{-| Issues the next load of this page's diff with a fresh attempt number.
-}
nextLoad : Model -> ( Model, Load )
nextLoad model =
    ( { model | loads = model.loads + 1 }, Load (Route.diffUrl model.location) (model.loads + 1) )


location : Model -> ReviewLocation
location model =
    model.location


{-| A file selected from the tree only has a path in the local URL.
GitHub needs the diff anchor we received with the file.
-}
githubLocation : Model -> ReviewLocation
githubLocation model =
    let
        current =
            model.location
    in
    case ( current.target, model.review, Route.selectedPath current ) of
        ( Nothing, ReviewReady ready, Just path ) ->
            { current
                | target =
                    FileIndex.get path (Analysis.files ready.analysis)
                        |> Maybe.map (FileIndex.change >> .diffAnchor >> File)
            }

        _ ->
            current


{-| Moves within the same immutable diff without reloading it. A location
that selects another file opens that panel and scrolls it into view.
-}
navigate : ReviewLocation -> Model -> ( Model, Effect Msg )
navigate nextLocation model =
    if nextLocation == model.location then
        ( model, conversationScroll nextLocation )

    else
        case model.review of
            ReviewReady ready ->
                land nextLocation { ready | definition = NotAsked } model

            ReviewLoading _ ->
                ( { model | location = nextLocation }, Effect.none )

            ReviewFailure _ _ ->
                ( { model | location = nextLocation }, Effect.none )


{-| Resolve fragments against the loaded revision. Comment targets can only be
resolved once the thread index exists, including when entering through history.
-}
land : ReviewLocation -> ReadyReview -> Model -> ( Model, Effect Msg )
land requested ready model =
    let
        finish location_ next effect =
            ( { model | location = location_, review = ReviewReady next }
            , Effect.batch
                [ effect
                , if requested == location_ then
                    Effect.none

                  else
                    Effect.ReplaceUrl (Route.toPath (Route.Review location_))
                ]
            )

        select path lines anchor review =
            case FileIndex.get path (Analysis.files review.analysis) of
                Nothing ->
                    finish requested review Effect.none

                Just file ->
                    let
                        selected =
                            Route.selectFile path requested

                        visible =
                            if DiffView.matches (DiffView.filter review.diff) (FileIndex.prepared file) then
                                review.diff

                            else
                                DiffView.changeFilter "" review.diff

                        opened =
                            { review | diff = visible |> revealInTree (FileIndex.change file) |> DiffView.revealFile path }

                        ( next, effect ) =
                            case lines of
                                Nothing ->
                                    ( opened, scroll anchor )

                                Just selection ->
                                    revealLines file selection anchor opened
                    in
                    finish { selected | target = requested.target } next effect

        byAnchor hash lines =
            case List.filter (.diffAnchor >> (==) hash) ready.document.files of
                file :: _ ->
                    select file.path lines (destination file.path requested.target) ready

                [] ->
                    finish requested ready Effect.none
    in
    case requested.target of
        Just (File hash) ->
            byAnchor hash Nothing

        Just (Selection hash lines) ->
            byAnchor hash (Just lines)

        Just (Comment id) ->
            case ready.kind of
                PullReview collaboration ->
                    case Collaboration.revealComment id collaboration of
                        Just ( root, revealed ) ->
                            let
                                lines =
                                    case root.anchor of
                                        OnLines range ->
                                            Just range

                                        OutdatedLines _ ->
                                            Nothing

                                        OnFile ->
                                            Nothing
                            in
                            select root.path lines (Target.commentAnchor id) { ready | kind = PullReview revealed }

                        Nothing ->
                            let
                                ( next, effect ) =
                                    startComments collaboration ready
                            in
                            finish requested next effect

                ChangeReview ->
                    finish requested ready Effect.none

        Nothing ->
            case Route.selectedPath requested of
                Just path ->
                    select path Nothing (DiffPanelView.fileAnchor path) ready

                Nothing ->
                    finish requested ready (conversationScroll requested)


conversationScroll : ReviewLocation -> Effect Msg
conversationScroll requested =
    case requested.subject of
        PullRequest _ (PullConversation (Just anchor)) ->
            scroll anchor

        _ ->
            Effect.none


destination : String -> Maybe Target -> String
destination path target =
    case target of
        Just (Selection _ lines) ->
            DiffPanelView.lineAnchor path lines.first.side lines.first.number

        Just (Comment id) ->
            Target.commentAnchor id

        Just (File _) ->
            DiffPanelView.fileAnchor path

        Nothing ->
            DiffPanelView.fileAnchor path


scroll : String -> Effect Msg
scroll anchor =
    Effect.ScrollIntoView anchor


revealLines : FileIndex.File -> Target.Lines -> String -> ReadyReview -> ( ReadyReview, Effect Msg )
revealLines file lines anchor ready =
    let
        path =
            (FileIndex.change file).path

        hunks =
            List.filter (Target.touches lines) (FileIndex.prepared file).hunks

        covered point =
            List.any (Target.touches (Target.single point.side point.number)) hunks
    in
    case hunks of
        [ hunk ] ->
            if covered lines.first && covered lines.last then
                ( { ready | diff = DiffView.revealHunk path hunk.id ready.diff, hunkCursor = Just { path = path, hunk = hunk.id } }, scroll anchor )

            else
                revealContext path anchor ready

        _ ->
            -- Ranges crossing gaps need the unchanged lines between hunks too.
            revealContext path anchor ready


revealContext : String -> String -> ReadyReview -> ( ReadyReview, Effect Msg )
revealContext path anchor ready =
    case DiffView.fileFullFile (DiffView.fileState path ready.diff) of
        Success _ _ ->
            ( { ready | diff = DiffView.revealSource path ready.diff }, scroll anchor )

        Loading _ ->
            ( ready, Effect.none )

        NotAsked ->
            toggleFullFile path { ready | diff = DiffView.revealSource path ready.diff }

        Failure _ _ ->
            toggleFullFile path { ready | diff = DiffView.revealSource path ready.diff }


toggleFullFile : String -> ReadyReview -> ( ReadyReview, Effect Msg )
toggleFullFile path ready =
    let
        ( diff, request ) =
            DiffView.toggleFullFile path ready.diff
    in
    ( { ready | diff = diff }
    , request
        |> Maybe.map
            (\current ->
                Api.fetchFullFile
                    { diffUrl = Session.diffUrl ready.session, revision = ready.document.revision, path = path }
                    (ReadyMsg << FullFileLoaded current)
                    (ReadyMsg << FullFileFailed current)
            )
        |> Maybe.withDefault Effect.none
    )


{-| A file the location names is one the reviewer asked to read, so its panel
opens even when its role starts collapsed.
-}
revealSelection : ReviewLocation -> DiffView.Model -> DiffView.Model
revealSelection selected diff =
    Route.selectedPath selected
        |> Maybe.map (\path -> DiffView.revealFile path diff)
        |> Maybe.withDefault diff


{-| Groups files by role, in review order, each with its own folder tree.
-}
groupFiles : List FileChange -> List FileGroup
groupFiles files =
    FileRole.groups
        |> List.filterMap
            (\group ->
                case List.filter (\file -> FileRole.group file.role == group) files of
                    [] ->
                        Nothing

                    members ->
                        Just { group = group, tree = FileTree.compact (FileTree.build .path members) }
            )


title : Model -> String
title model =
    case model.review of
        ReviewLoading _ ->
            "Loading review · Hunker"

        ReviewReady ready ->
            ready.document.title ++ " · Hunker"

        ReviewFailure _ _ ->
            "Could not load review · Hunker"



-- UPDATE


{-| Returns the settings changes this message asks Main to persist.
-}
update : Settings -> Msg -> Model -> ( Model, Effect Msg, List Change )
update settings msg model =
    case ( msg, model.review ) of
        ( ReviewLoaded load document, ReviewLoading active ) ->
            if load == active then
                withoutChanges (startReady settings Nothing document model)

            else
                unchanged model

        ( ReviewLoaded load document, ReviewReady ready ) ->
            if ready.reload == Reloading load || ready.reload == Checking load then
                withoutChanges (finishReload settings document ready model)

            else
                unchanged model

        ( ReviewLoaded _ _, ReviewFailure _ _ ) ->
            unchanged model

        ( ReviewFailed load error, ReviewLoading active ) ->
            if load == active then
                ( { model | review = ReviewFailure load error }, Effect.none, [] )

            else
                unchanged model

        ( ReviewFailed load error, ReviewReady ready ) ->
            if ready.reload == Checking load then
                ( { model | review = ReviewReady { ready | reload = Settled } }, Effect.none, [] )

            else if ready.reload == Reloading load then
                ( { model | review = ReviewReady { ready | reload = ReloadFailed error } }, Effect.none, [] )

            else
                unchanged model

        ( ReviewFailed _ _, ReviewFailure _ _ ) ->
            unchanged model

        ( Refreshed, ReviewLoading _ ) ->
            unchanged model

        ( Refreshed, ReviewFailure _ _ ) ->
            let
                ( counted, retry ) =
                    nextLoad model
            in
            ( { counted | review = ReviewLoading retry }, fetch retry, [] )

        ( Refreshed, ReviewReady ready ) ->
            reload settings Reloading ready model

        ( Revalidate, ReviewReady ready ) ->
            case model.location.subject of
                Commit _ _ ->
                    unchanged model

                PullRequest _ (PullCommitFiles _ _) ->
                    unchanged model

                PullRequest _ (PullSince _ _ _) ->
                    unchanged model

                PullRequest _ _ ->
                    reload settings Checking ready model

                Compare _ _ ->
                    reload settings Checking ready model

        ( Revalidate, ReviewLoading _ ) ->
            unchanged model

        ( Revalidate, ReviewFailure _ _ ) ->
            update settings Refreshed model

        ( ReadyMsg readyMsg, ReviewReady ready ) ->
            updateReady settings readyMsg ready model

        -- A ready message can only arrive late from a review that has since
        -- been replaced by a reload.
        ( ReadyMsg _, ReviewLoading _ ) ->
            unchanged model

        ( ReadyMsg _, ReviewFailure _ _ ) ->
            unchanged model


reload : Settings -> (Load -> Reload) -> ReadyReview -> Model -> ( Model, Effect Msg, List Change )
reload settings mode ready model =
    let
        ( counted, load ) =
            nextLoad model

        start =
            let
                ( checked, effect ) =
                    refreshPull settings ready
            in
            ( { counted | review = ReviewReady { checked | reload = mode load } }, Effect.batch [ fetch load, effect ], [] )
    in
    case ready.reload of
        Reloading _ ->
            unchanged model

        Checking _ ->
            unchanged model

        Settled ->
            start

        ReloadFailed _ ->
            start

        NewRevision ->
            if hasWork ready then
                unchanged model

            else
                start


goToDefinition : Settings -> Diff.Side -> Definition.Target -> ReadyReview -> Model -> ( Model, Effect Msg, List Change )
goToDefinition settings side target ready model =
    let
        cleared =
            { ready | definition = NotAsked }

        next =
            { model | review = ReviewReady cleared }
    in
    case FileIndex.get target.path (Analysis.files ready.analysis) of
        Just _ ->
            updateReady settings (SelectedLine target.path side target.line) cleared next

        Nothing ->
            let
                oid =
                    case side of
                        Diff.OldSide ->
                            ready.document.revision.baseOid

                        Diff.NewSide ->
                            ready.document.revision.headOid

                file =
                    { path = target.path, line = Just { first = target.line, last = target.line } }

                view_ =
                    Route.FilesView { ref = Just (Git.oidToString oid), file = Just file, search = Route.NoSearch }
            in
            ( next, Effect.PushUrl (Route.toPath (Route.Repository { repository = model.location.repository, view = view_ })), [] )


{-| Tab navigation, analysis and saving a model can finish in any order.
Only a fresh AI view needs work. Returning to a result or an error keeps it.
-}
startHighlights : Settings -> Model -> Maybe ( Model, Effect Msg )
startHighlights settings model =
    case ( Route.surface model.location.subject, model.review, settings.highlightModel ) of
        ( Just (Route.Overview Route.Ai), ReviewReady ready, Just selected ) ->
            case ( settings.semantic, Analysis.status ready.analysis, ready.reload ) of
                ( Enabled, Analysis.AnalysisComplete, Settled ) ->
                    Highlights.begin ready.session selected ready.highlights
                        |> Maybe.map
                            (\request ->
                                ( { model | review = ReviewReady { ready | highlights = Loading request } }
                                , Api.generateHighlights (Session.diffUrl ready.session)
                                    ready.document.revision
                                    (Settings.analysisOptions settings)
                                    selected
                                    (ReadyMsg << HighlightsCompleted request)
                                )
                            )

                _ ->
                    Nothing

        _ ->
            Nothing


updateReady : Settings -> ReadyMsg -> ReadyReview -> Model -> ( Model, Effect Msg, List Change )
updateReady settings msg ready model =
    let
        set next =
            ( { model | review = ReviewReady next }, Effect.none, [] )

        withEffect ( next, effect ) =
            ( { model | review = ReviewReady next }, effect, [] )

        definition transition =
            case transition of
                Definition.Show state ->
                    set { ready | definition = state }

                Definition.Open origin target ->
                    goToDefinition settings origin.side target ready model

        mapDiff transform =
            set { ready | diff = transform ready.diff }

        mapPull transform =
            case ready.kind of
                PullReview collaboration ->
                    set { ready | kind = PullReview (transform collaboration) }

                ChangeReview ->
                    unchanged model

        startPull start =
            case ready.kind of
                PullReview collaboration ->
                    case start collaboration of
                        Just ( next, effect ) ->
                            withEffect ( { ready | kind = PullReview next }, effect )

                        Nothing ->
                            unchanged model

                ChangeReview ->
                    unchanged model

        push nextLocation =
            ( model, Effect.PushUrl (Route.toPath (Route.Review nextLocation)), [] )

        -- Gutter gestures already happened in the viewport. Commit the
        -- location before pushing so navigation doesn't scroll the anchor
        -- away from the pointer between the first click and Shift-click.
        selectGutter file lines next focus =
            let
                change =
                    FileIndex.change file

                selected =
                    Route.selectFile change.path model.location

                location_ =
                    { selected | target = Just (Selection change.diffAnchor lines) }

                history =
                    if model.location == location_ then
                        Effect.none

                    else
                        Effect.PushUrl (Route.toPath (Route.Review location_))
            in
            ( { model | location = location_, review = ReviewReady next }, Effect.batch [ history, focus ], [] )
    in
    case msg of
        ChangedSetting change ->
            let
                next =
                    Settings.apply change settings

                ( analyzed, analysisEffect ) =
                    if Settings.analysisOptions next /= Settings.analysisOptions settings then
                        beginAnalysis next ready

                    else
                        ( ready, Effect.none )

                ( withComments, commentsEffect ) =
                    if settings.gitHubReviews == Disabled && next.gitHubReviews == Enabled then
                        beginComments next analyzed

                    else
                        ( analyzed, Effect.none )

                updated =
                    if next.highlightModel /= settings.highlightModel then
                        { withComments | highlights = NotAsked }

                    else
                        withComments
            in
            ( { model | review = ReviewReady updated }, Effect.batch [ analysisEffect, commentsEffect ], [ change ] )

        SelectedSurface surface ->
            let
                next =
                    Route.selectSurface surface model.location
            in
            if Route.sameScreen (Route.Review model.location) (Route.Review next) then
                unchanged model

            else
                push (canonicalLocation (List.map FileIndex.change (navigableFiles ready)) next)

        ToggleOutline symbol ->
            let
                ( outline, request ) =
                    Outline.toggle symbol ready.outline

                load current =
                    Api.fetchFullFile
                        { diffUrl = Session.diffUrl ready.session, revision = ready.document.revision, path = Outline.path current }
                        (ReadyMsg << OutlineLoaded current << Ok)
                        (ReadyMsg << OutlineLoaded current << Err)
            in
            withEffect ( { ready | outline = outline }, Maybe.map load request |> Maybe.withDefault Effect.none )

        CollapseOutline ->
            set { ready | outline = Outline.collapse ready.outline }

        OutlineLoaded request result ->
            set { ready | outline = Outline.settle request result ready.outline }

        SelectedPullView pullView ->
            case model.location.subject of
                PullRequest number _ ->
                    let
                        next =
                            { repository = model.location.repository, target = Nothing, subject = PullRequest number pullView }
                    in
                    if Route.sameScreen (Route.Review model.location) (Route.Review next) then
                        unchanged model

                    else if pullView == PullFiles (Route.DiffFiles Nothing) && Route.sameDiff model.location next then
                        push (canonicalLocation (List.map FileIndex.change (navigableFiles ready)) next)

                    else
                        push next

                Compare _ _ ->
                    unchanged model

                Commit _ _ ->
                    unchanged model

        SelectedFile path ->
            let
                next =
                    Route.selectFile path model.location
            in
            if next == model.location then
                withoutChanges (land next ready model)

            else
                push next

        ScrolledToFile path ->
            case ( settings.reviewScope, Route.surface model.location.subject, FileIndex.get path (Analysis.files ready.analysis) ) of
                ( FullDiff, Just (Route.DiffFiles selected), Just file ) ->
                    if selected == Just path || not (DiffView.matches (DiffView.filter ready.diff) (FileIndex.prepared file)) then
                        unchanged model

                    else
                        -- Commit the location before replacing the URL so the
                        -- route callback never jumps back to the file header.
                        let
                            next =
                                Route.selectFile path model.location

                            updated =
                                { ready | diff = revealInTree (FileIndex.change file) ready.diff, hunkCursor = Nothing, definition = NotAsked }
                        in
                        ( { model | location = next, review = ReviewReady updated }
                        , Effect.ReplaceUrl (Route.toPath (Route.Review next))
                        , []
                        )

                _ ->
                    unchanged model

        ChangedFilter filter ->
            mapDiff (DiffView.changeFilter filter)

        SelectedSearchMode mode ->
            mapDiff (DiffView.selectSearchMode mode)

        ToggledFolder path ->
            mapDiff (DiffView.toggleFolder path)

        ToggledDiffOptions ->
            mapDiff DiffView.toggleOptions

        ClosedDiffOptions ->
            set { ready | diff = DiffView.closeOptions ready.diff, definition = NotAsked }

        FindDefinition origin ->
            let
                request =
                    Definition.Request ready.session origin
            in
            case FileIndex.get origin.path (Analysis.files ready.analysis) of
                Nothing ->
                    unchanged model

                Just file ->
                    if ready.definition == Loading request then
                        unchanged model

                    else
                        let
                            selected =
                                Route.selectFile origin.path model.location

                            -- Save the call site before pushing the destination, including
                            -- when the reader scrolled here from another file.
                            current =
                                { selected | target = Just (Selection (FileIndex.change file).diffAnchor (Target.single origin.side origin.line)) }
                        in
                        ( { model | location = current, review = ReviewReady { ready | definition = Loading request } }
                        , Effect.batch
                            [ Effect.ReplaceUrl (Route.toPath (Route.Review current))
                            , Api.fetchDefinition (Session.diffUrl ready.session) ready.document.revision origin (ReadyMsg << DefinitionLoaded request)
                            ]
                        , []
                        )

        DefinitionLoaded request result ->
            definition (Definition.settle request result ready.definition)

        ChooseDefinition target ->
            definition (Definition.choose target ready.definition)

        AnalysisLoaded requested result ->
            set { ready | analysis = Analysis.complete requested result ready.analysis }

        AnalysisFailed requested error ->
            set { ready | analysis = Analysis.fail requested error ready.analysis }

        ToggledFullFile path ->
            withEffect (toggleFullFile path ready)

        FullFileLoaded requested fullFile ->
            let
                next =
                    { ready | diff = DiffView.fileLoaded requested fullFile ready.diff }
            in
            case ( Route.selectedPath model.location, model.location.target ) of
                ( Just path, Just target ) ->
                    case DiffView.fileFullFile (DiffView.fileState path ready.diff) of
                        Loading current ->
                            if current == requested then
                                withEffect ( next, scroll (destination path (Just target)) )

                            else
                                set next

                        _ ->
                            set next

                _ ->
                    set next

        FullFileFailed requested error ->
            mapDiff (DiffView.fileFailed requested error)

        SetFileVisibility path visibility ->
            mapDiff (DiffView.setFileVisibility path visibility)

        SetHunkVisibility path hunkId visibility ->
            mapDiff (DiffView.setHunkVisibility path hunkId visibility)

        ToggledSourceFold path fold ->
            mapDiff (DiffView.toggleSourceFold path fold)

        GenerateHighlights ->
            case ready.highlights of
                Loading _ ->
                    unchanged model

                NotAsked ->
                    unchanged model

                Success _ _ ->
                    set { ready | highlights = NotAsked }

                Failure _ _ ->
                    set { ready | highlights = NotAsked }

        HighlightsCompleted request result ->
            set { ready | highlights = Highlights.settle request result ready.highlights }

        SelectedSidebar mode ->
            let
                focus =
                    case ( mode, ready.sidebar ) of
                        ( Navigator.Symbols _, Navigator.Symbols _ ) ->
                            Effect.none

                        ( Navigator.Symbols _, _ ) ->
                            Effect.Focus Navigator.symbolFilterId (ReadyMsg FocusSettled)

                        _ ->
                            Effect.none
            in
            ( { model | review = ReviewReady { ready | sidebar = mode } }
            , focus
            , if settings.sidebar == Collapsed then
                [ Settings.SetSidebar Expanded ]

              else
                []
            )

        ChangedThreadFilter filter ->
            mapPull (Collaboration.setThreadFilter filter)

        SelectedThread comment ->
            let
                selected =
                    Route.selectFile comment.path model.location

                next =
                    { selected | target = Just (Comment comment.id) }
            in
            if next == model.location then
                withoutChanges (land next ready model)

            else
                push next

        LoadedActivity requested data ->
            case ready.kind of
                PullReview collaboration ->
                    if requested == ready.session && data.head == Session.headOid requested && Collaboration.readingActivity requested collaboration then
                        withEffect
                            ( { ready | kind = PullReview (Collaboration.activityLoaded requested data collaboration), diff = DiffView.restoreProgress data.files ready.diff }
                            , if Collaboration.activity collaboration == Loading requested then
                                conversationScroll model.location

                              else
                                Effect.none
                            )

                    else
                        unchanged model

                ChangeReview ->
                    unchanged model

        ActivityFailed requested error ->
            mapPull (Collaboration.activityFailed requested error)

        ViewedResult requested path result ->
            mapDiff (DiffView.finishViewed requested path result)

        ToggledResolution path id ->
            startPull
                (Collaboration.beginResolution path id
                    >> Maybe.map
                        (\( next, request ) ->
                            ( next
                            , Api.setResolution (Collaboration.pull next)
                                request.rootId
                                request.action
                                (ReadyMsg << ResolutionResult request << Ok)
                                (ReadyMsg << ResolutionResult request << Err)
                            )
                        )
                )

        ResolutionResult request result ->
            mapPull (Collaboration.finishResolution request result)

        ToggledReviewed path ->
            let
                mark diff viewed save =
                    let
                        advance =
                            case ( viewed, nextUnreviewed path diff ready ) of
                                ( True, Just next ) ->
                                    Effect.PushUrl (Route.toPath (Route.Review (Route.selectFile next model.location)))

                                _ ->
                                    Effect.none
                    in
                    withEffect ( { ready | diff = diff }, Effect.batch [ save, advance ] )
            in
            case ready.kind of
                ChangeReview ->
                    let
                        diff =
                            DiffView.toggleReviewed path ready.diff
                    in
                    mark diff (DiffView.fileIsReviewed (DiffView.fileState path diff)) Effect.none

                PullReview collaboration ->
                    case DiffView.beginViewed path ready.diff of
                        Nothing ->
                            unchanged model

                        Just ( next, viewed ) ->
                            mark next
                                viewed
                                (Api.setViewed (Collaboration.pull collaboration)
                                    (Session.headOid ready.session)
                                    path
                                    viewed
                                    (ReadyMsg << ViewedResult ready.session path << Ok)
                                    (ReadyMsg << ViewedResult ready.session path << Err)
                                )

        SelectedLine path side number ->
            case FileIndex.get path (Analysis.files ready.analysis) of
                Just file ->
                    let
                        selected =
                            Route.selectFile path model.location

                        next =
                            { selected | target = Just (Selection (FileIndex.change file).diffAnchor (Target.single side number)) }
                    in
                    if next == model.location then
                        let
                            ( landed, effect ) =
                                land next ready model
                        in
                        ( landed, effect, [] )

                    else
                        push next

                Nothing ->
                    unchanged model

        SelectedHunk position ->
            let
                nextLocation =
                    Route.selectFile position.path model.location

                anchor =
                    DiffPanelView.hunkAnchor position.path position.hunk
            in
            ( { model | location = nextLocation, review = ReviewReady { ready | diff = DiffView.revealHunk position.path position.hunk ready.diff, hunkCursor = Just position } }
            , Effect.batch
                [ if nextLocation == model.location then
                    Effect.none

                  else
                    Effect.PushUrl (Route.toPath (Route.Review nextLocation))
                , Effect.ScrollIntoView anchor
                ]
            , []
            )

        FocusSettled ->
            unchanged model

        Shortcut command ->
            runShortcut settings command ready model

        CommitsLoaded requested commits ->
            mapPull (Collaboration.commitsLoaded requested commits)

        CommitsFailed requested error ->
            mapPull (Collaboration.commitsFailed requested error)

        RevisionLoaded requested revision ->
            mapPull (Collaboration.revisionLoaded requested revision)

        RevisionFailed requested error ->
            mapPull (Collaboration.revisionFailed requested error)

        CommentsLoaded requested comments ->
            case ( model.location.target, ready.kind ) of
                ( Just (Comment _), PullReview collaboration ) ->
                    if requested == ready.session && Collaboration.comments collaboration == Loading requested then
                        let
                            ( landed, effect ) =
                                land model.location { ready | kind = PullReview (Collaboration.commentsLoaded requested comments collaboration) } model
                        in
                        ( landed, effect, [] )

                    else
                        mapPull (Collaboration.commentsLoaded requested comments)

                _ ->
                    mapPull (Collaboration.commentsLoaded requested comments)

        CommentsFailed requested error ->
            mapPull (Collaboration.commentsFailed requested error)

        ToggledThread path threadId ->
            mapPull (Collaboration.toggleThread path threadId)

        ChangedReply path threadId body ->
            mapPull (Collaboration.changeReply path threadId body)

        SubmittedReply path threadId ->
            startPull
                (Collaboration.beginReply path threadId
                    >> Maybe.map
                        (Tuple.mapSecond
                            (\submission ->
                                Api.postReply submission.pull
                                    submission.commentId
                                    submission.body
                                    (ReadyMsg << ReplyLoaded submission.request)
                                    (ReadyMsg << ReplyFailed submission.request)
                            )
                        )
                )

        ReplyLoaded request comment ->
            mapPull (Collaboration.replyLoaded request comment)

        ReplyFailed request error ->
            mapPull (Collaboration.replyFailed request error)

        ChangedReviewBody body ->
            mapPull (Collaboration.changeReviewBody body)

        SubmittedReview action ->
            startPull
                (Collaboration.beginReview action
                    >> Maybe.map
                        (Tuple.mapSecond
                            (\submission ->
                                Api.submitReview submission.pull
                                    (Session.headOid ready.session)
                                    submission.body
                                    submission.action
                                    (ReadyMsg << ReviewSubmitted submission.request)
                                    (ReadyMsg << ReviewSubmitFailed submission.request)
                            )
                        )
                )

        LandingStatusLoaded request status ->
            mapPull (Collaboration.mapLanding (Landing.statusLoaded request status))

        LandingStatusFailed request error ->
            mapPull (Collaboration.mapLanding (Landing.statusFailed request error))

        ChoseMergeMethod method ->
            mapPull (Collaboration.mapLanding (Landing.chooseMethod method))

        ConfirmedLanding action ->
            mapPull (Collaboration.mapLanding (Landing.confirm action))

        CancelledLanding ->
            mapPull (Collaboration.mapLanding Landing.cancel)

        SubmittedLanding action ->
            startPull
                (Collaboration.startLanding (Landing.beginLanding action)
                    >> Maybe.map
                        (Tuple.mapSecond
                            (\submission ->
                                Api.land submission.pull
                                    submission.headOid
                                    submission.action
                                    (ReadyMsg << LandingSucceeded submission.request)
                                    (ReadyMsg << LandingFailed submission.request)
                            )
                        )
                )

        LandingSucceeded request status ->
            mapPull (Collaboration.mapLanding (Landing.landed request status))

        LandingFailed request error ->
            mapPull (Collaboration.mapLanding (Landing.landingFailed request error))

        ToggledReviewerPicker True ->
            startPull
                (Collaboration.startReviewerRequests ReviewerRequests.open
                    >> Maybe.map (\( next, request ) -> ( next, searchReviewers (Collaboration.pull next) request "" ))
                )

        ToggledReviewerPicker False ->
            mapPull (Collaboration.mapReviewerRequests ReviewerRequests.close)

        ChangedReviewerQuery query ->
            startPull
                (Collaboration.startReviewerRequests (ReviewerRequests.search query >> Just)
                    >> Maybe.map (Tuple.mapSecond (\request -> Effect.After reviewerSearchPause (ReadyMsg (ReviewerSearchDue request))))
                )

        ReviewerSearchDue request ->
            startPull
                (\collaboration ->
                    Collaboration.startReviewerRequests (ReviewerRequests.searchDue request) collaboration
                        |> Maybe.map (Tuple.mapSecond (searchReviewers (Collaboration.pull collaboration) request))
                )

        ReviewerCandidatesLoaded request candidates ->
            mapPull (Collaboration.mapReviewerRequests (ReviewerRequests.searchLoaded request candidates))

        ReviewerCandidatesFailed request error ->
            mapPull (Collaboration.mapReviewerRequests (ReviewerRequests.searchFailed request error))

        SubmittedReviewerChange change ->
            startPull
                (\collaboration ->
                    Collaboration.startReviewerRequests (ReviewerRequests.beginChange change) collaboration
                        |> Maybe.map
                            (Tuple.mapSecond
                                (\request ->
                                    Api.changeReviewers (Collaboration.pull collaboration)
                                        change
                                        (ReadyMsg << ReviewerChangeSucceeded request)
                                        (ReadyMsg << ReviewerChangeFailed request)
                                )
                            )
                )

        ReviewerChangeSucceeded request status ->
            mapPull
                (\collaboration ->
                    case ReviewerRequests.changed request (Collaboration.reviewerRequests collaboration) of
                        Just settled ->
                            collaboration
                                |> Collaboration.mapReviewerRequests (always settled)
                                |> Collaboration.mapLanding (Landing.replaceStatus status)

                        Nothing ->
                            collaboration
                )

        ReviewerChangeFailed request error ->
            mapPull (Collaboration.mapReviewerRequests (ReviewerRequests.changeFailed request error))

        ReviewSubmitted request accepted ->
            case ready.kind of
                PullReview collaboration ->
                    case Collaboration.reviewDraft collaboration of
                        Collaboration.SubmittingReview active _ ->
                            if active == request then
                                let
                                    -- The review changes who approved and whether approving
                                    -- still means anything, so the merge box is read again.
                                    ( reviewed, activity ) =
                                        beginActivity ready (Collaboration.reviewLoaded request accepted collaboration)

                                    ( checked, landing ) =
                                        checkLanding reviewed
                                in
                                withoutChanges ( { model | review = ReviewReady checked }, Effect.batch [ activity, landing ] )

                            else
                                unchanged model

                        Collaboration.DraftingReview _ _ ->
                            unchanged model

                ChangeReview ->
                    unchanged model

        ReviewSubmitFailed request error ->
            mapPull (Collaboration.reviewFailed request error)

        SelectedGutter path point ->
            case FileIndex.get path (Analysis.files ready.analysis) of
                Just file ->
                    selectGutter file (Target.Lines point point) ready Effect.none

                Nothing ->
                    unchanged model

        OpenedInlineComposer anchor ->
            case ( ready.kind, FileIndex.get anchor.path (Analysis.files ready.analysis) ) of
                ( PullReview collaboration, Just file ) ->
                    case Target.commentRange (FileIndex.prepared file).hunks anchor.lines of
                        Just lines ->
                            let
                                opened =
                                    Collaboration.openInline { path = anchor.path, lines = lines } collaboration

                                focus =
                                    Effect.Focus ("inline-comment-" ++ DiffPanelView.fileAnchor anchor.path) (ReadyMsg FocusSettled)
                            in
                            case Collaboration.inline (Collaboration.fileState anchor.path opened) of
                                Collaboration.Composing active _ _ ->
                                    let
                                        expand hunk diff =
                                            DiffView.setHunkVisibility active.path hunk.id Expanded diff

                                        visible =
                                            (FileIndex.prepared file).hunks
                                                |> List.filter (Target.touches active.lines)
                                                |> List.foldl expand ready.diff
                                    in
                                    selectGutter file active.lines { ready | kind = PullReview opened, diff = visible } focus

                                _ ->
                                    unchanged model

                        Nothing ->
                            unchanged model

                _ ->
                    unchanged model

        ChangedInlineBody path body ->
            mapPull (Collaboration.changeInlineBody path body)

        CancelledInlineComposer path ->
            mapPull (Collaboration.cancelInline path)

        SubmittedInlineComment path ->
            startPull
                (\collaboration ->
                    Collaboration.submitInline path collaboration
                        |> Maybe.map
                            (Tuple.mapSecond
                                (\submission ->
                                    Api.postInlineComment
                                        { pull = Collaboration.pull collaboration
                                        , commitId = Session.headOid ready.session
                                        , path = submission.anchor.path
                                        , lines = submission.anchor.lines
                                        , body = submission.body
                                        }
                                        (ReadyMsg << InlineCommentLoaded submission.request)
                                        (ReadyMsg << InlineCommentFailed submission.request)
                                )
                            )
                )

        InlineCommentLoaded request comment ->
            mapPull (Collaboration.inlineLoaded request comment)

        InlineCommentFailed request error ->
            mapPull (Collaboration.inlineFailed request error)


{-| Interprets a review shortcut through the same messages the controls send.
-}
runShortcut : Settings -> Keyboard.ReviewCommand -> ReadyReview -> Model -> ( Model, Effect Msg, List Change )
runShortcut settings command ready model =
    let
        again message =
            update settings (ReadyMsg message) model

        onSelected toMessage =
            Route.selectedPath model.location
                |> Maybe.map (toMessage >> again)
                |> Maybe.withDefault (unchanged model)

        selectNeighbour direction =
            neighbour direction (Route.selectedPath model.location) (List.map (FileIndex.change >> .path) (navigableFiles ready))
                |> Maybe.map (SelectedFile >> again)
                |> Maybe.withDefault (unchanged model)

        stepLine direction locations =
            let
                current =
                    case ( Route.selectedPath model.location, model.location.target ) of
                        ( Just path, Just (Selection _ lines) ) ->
                            Just (Navigation.Location path lines.first.side lines.first.number)

                        _ ->
                            Nothing
            in
            neighbour direction current locations |> Maybe.map (\point -> again (SelectedLine point.path point.side point.line)) |> Maybe.withDefault (unchanged model)

        stepFunction direction =
            (FileIndex.navigation (Analysis.files ready.analysis)).symbols
                |> List.filter (.kind >> (==) Navigation.Function)
                |> List.map .location
                |> stepLine direction

        stepMatch direction =
            let
                matching file =
                    (FileIndex.prepared file).hunks
                        |> List.concatMap .lines
                        |> List.filter (Diff.lineText >> DiffView.matchesLine (DiffView.filter ready.diff))
                        |> List.map (Diff.lineAnchor >> (\( side, n ) -> Navigation.Location (FileIndex.change file).path side n))
            in
            navigableFiles ready |> List.concatMap matching |> stepLine direction

        stepThread direction =
            case ready.kind of
                PullReview collaboration ->
                    let
                        matches =
                            Navigator.discussions ready.sidebar collaboration

                        current =
                            case model.location.target of
                                Just (Comment id) ->
                                    matches |> List.filter (.thread >> Collaboration.containsComment id) |> List.head

                                _ ->
                                    Nothing
                    in
                    neighbour direction current matches |> Maybe.map (.comment >> SelectedThread >> again) |> Maybe.withDefault (unchanged model)

                ChangeReview ->
                    unchanged model

        stepUnreviewed direction =
            let
                paths =
                    navigableFiles ready |> List.map (FileIndex.change >> .path)

                current =
                    Route.selectedPath model.location

                eligible path =
                    Just path == current || not (DiffView.fileIsReviewed (DiffView.fileState path ready.diff))
            in
            neighbour direction current (List.filter eligible paths) |> Maybe.map (SelectedFile >> again) |> Maybe.withDefault (unchanged model)

        stepHunk direction =
            case nextHunk settings direction model.location ready of
                Just position ->
                    again (SelectedHunk position)

                Nothing ->
                    unchanged model

        change setting =
            again (ChangedSetting setting)

        cycle control =
            let
                values =
                    List.map .value control.choices
            in
            List.head (after (control.current settings) values ++ values)
                |> Maybe.map (control.change >> change)
                |> Maybe.withDefault (unchanged model)

        onPull message =
            case ready.kind of
                PullReview _ ->
                    again message

                ChangeReview ->
                    unchanged model
    in
    case command of
        Keyboard.ShowTree ->
            again (SelectedSidebar Navigator.Files)

        Keyboard.ShowEdits ->
            again (SelectedSidebar Navigator.Patterns)

        Keyboard.ShowThreads ->
            onPull (SelectedSidebar Navigator.Threads)

        Keyboard.ToggleScope ->
            cycle Settings.scopeSelect

        Keyboard.ToggleInline ->
            cycle Settings.inlineSelect

        Keyboard.ToggleOption control ->
            change (Settings.toggleChange control (not (Settings.toggleIsOn control settings)))

        Keyboard.ShowHighlights ->
            again (SelectedSurface (Route.Overview Route.Deterministic))

        Keyboard.ShowAi ->
            again (SelectedSurface (Route.Overview Route.Ai))

        Keyboard.ShowOutline ->
            again (SelectedSurface (Route.Overview Route.Outline))

        Keyboard.ShowSymbols ->
            again (SelectedSidebar (Navigator.Symbols ""))

        Keyboard.ShowConversation ->
            again (SelectedPullView (PullConversation Nothing))

        Keyboard.NextThread ->
            stepThread Forward

        Keyboard.PreviousThread ->
            stepThread Backward

        Keyboard.NextFunction ->
            stepFunction Forward

        Keyboard.PreviousFunction ->
            stepFunction Backward

        Keyboard.NextMatch ->
            stepMatch Forward

        Keyboard.PreviousMatch ->
            stepMatch Backward

        Keyboard.NextUnreviewed ->
            stepUnreviewed Forward

        Keyboard.PreviousUnreviewed ->
            stepUnreviewed Backward

        Keyboard.NextFile ->
            selectNeighbour Forward

        Keyboard.PreviousFile ->
            selectNeighbour Backward

        Keyboard.NextHunk ->
            stepHunk Forward

        Keyboard.PreviousHunk ->
            stepHunk Backward

        Keyboard.MarkViewed ->
            onSelected ToggledReviewed

        Keyboard.ToggleFile ->
            onSelected (\path -> SetFileVisibility path (opposite (panelVisibility settings ready path)))

        Keyboard.ToggleFullFile ->
            onSelected ToggledFullFile

        Keyboard.ToggleLayout ->
            cycle Settings.layoutSelect

        Keyboard.ToggleWhitespace ->
            change
                (Settings.SetWhitespace
                    (case settings.whitespace of
                        IgnoreWhitespace ->
                            ShowWhitespace

                        ShowWhitespace ->
                            IgnoreWhitespace
                    )
                )

        Keyboard.ToggleComments ->
            onPull
                (ChangedSetting
                    (Settings.SetGitHubReviews
                        (case settings.gitHubReviews of
                            Enabled ->
                                Disabled

                            Disabled ->
                                Enabled
                        )
                    )
                )

        Keyboard.ToggleSidebar ->
            change (Settings.SetSidebar (opposite settings.sidebar))

        Keyboard.FocusFilter ->
            ( model, Effect.Focus ToolbarView.filterId (ReadyMsg FocusSettled), [] )

        Keyboard.ShowCommits ->
            again (SelectedPullView PullCommits)

        Keyboard.ShowDescription ->
            case model.location.subject of
                PullRequest _ (PullConversation _) ->
                    ( model, scroll "pr-description", [] )

                _ ->
                    again (SelectedPullView (PullConversation Nothing))

        Keyboard.ShowFiles ->
            again (SelectedSurface (Route.DiffFiles Nothing))


opposite : Visibility -> Visibility
opposite visibility =
    case visibility of
        Expanded ->
            Collapsed

        Collapsed ->
            Expanded


{-| Whether a file's panel is open: the reviewer's choice, else its role's.
-}
defaultVisibility : Settings -> ReadyReview -> FileChange -> Visibility
defaultVisibility settings ready file =
    let
        state =
            DiffView.fileState file.path ready.diff

        discussion =
            case ready.kind of
                PullReview collaboration ->
                    not (List.isEmpty (Collaboration.unresolved (Collaboration.fileState file.path collaboration)))

                ChangeReview ->
                    False
    in
    if discussion || DiffView.dismissed state then
        Expanded

    else if DiffView.fileIsReviewed state then
        Collapsed

    else
        Settings.roleVisibility settings file.role


panelVisibility : Settings -> ReadyReview -> String -> Visibility
panelVisibility settings ready path =
    case FileIndex.get path (Analysis.files ready.analysis) of
        Just file ->
            DiffView.fileVisibility (defaultVisibility settings ready (FileIndex.change file)) (DiffView.fileState path ready.diff)

        Nothing ->
            Collapsed


{-| The files a reviewer steps through: the filtered review in panel order.
-}
navigableFiles : ReadyReview -> List FileIndex.File
navigableFiles ready =
    Analysis.files ready.analysis
        |> FileIndex.files
        |> List.filter (FileIndex.prepared >> DiffView.matches (DiffView.filter ready.diff))


{-| The path after (or before) `current`; the first one when nothing or a
filtered-out file is selected.
-}
neighbour : Direction -> Maybe a -> List a -> Maybe a
neighbour direction current paths =
    let
        ordered =
            case direction of
                Forward ->
                    paths

                Backward ->
                    List.reverse paths
    in
    case current of
        Just path ->
            if List.member path ordered then
                after path ordered |> List.head

            else
                List.head ordered

        Nothing ->
            List.head ordered


{-| The items following `item`, or none when it is missing.
-}
after : a -> List a -> List a
after item items =
    case items of
        [] ->
            []

        first :: rest ->
            if first == item then
                rest

            else
                after item rest


{-| The next unreviewed file after `path`, wrapping around to the start.
-}
nextUnreviewed : String -> DiffView.Model -> ReadyReview -> Maybe String
nextUnreviewed path diff ready =
    let
        paths =
            List.map (FileIndex.change >> .path) (navigableFiles ready)

        rest =
            after path paths
    in
    (rest ++ List.filter (\candidate -> not (List.member candidate rest)) paths)
        |> List.filter (\candidate -> candidate /= path && not (DiffView.fileIsReviewed (DiffView.fileState candidate diff)))
        |> List.head


{-| The hunk after (or before) the cursor in the open panels, in panel order.
Without a cursor on the selected file, stepping starts at that file.
-}
nextHunk : Settings -> Direction -> ReviewLocation -> ReadyReview -> Maybe HunkPosition
nextHunk settings direction reviewLocation ready =
    let
        files =
            navigableFiles ready

        selected =
            Route.selectedPath reviewLocation

        -- Each hunk sorts by (file index, hunk index) so a cursor and a
        -- file start compare the same way.
        positions =
            files
                |> List.indexedMap
                    (\fileIndex file ->
                        let
                            path =
                                (FileIndex.change file).path
                        in
                        case panelVisibility settings ready path of
                            Expanded ->
                                (FileIndex.prepared file).hunks
                                    |> List.indexedMap (\hunkIndex hunk -> ( ( fileIndex, hunkIndex ), { path = path, hunk = hunk.id } ))

                            Collapsed ->
                                []
                    )
                |> List.concat

        selectedIndex =
            files
                |> List.indexedMap (\index file -> ( (FileIndex.change file).path, index ))
                |> List.filter (\( path, _ ) -> Just path == selected)
                |> List.head
                |> Maybe.map Tuple.second
                |> Maybe.withDefault 0

        cursor =
            ready.hunkCursor
                |> Maybe.andThen
                    (\position ->
                        if Just position.path == selected then
                            positions |> List.filter (Tuple.second >> (==) position) |> List.head |> Maybe.map Tuple.first

                        else
                            Nothing
                    )
    in
    case direction of
        Forward ->
            positions
                |> List.filter (\( key, _ ) -> compare key (Maybe.withDefault ( selectedIndex, -1 ) cursor) == GT)
                |> List.head
                |> Maybe.map Tuple.second

        Backward ->
            positions
                |> List.filter (\( key, _ ) -> compare key (Maybe.withDefault ( selectedIndex, 0 ) cursor) == LT)
                |> List.reverse
                |> List.head
                |> Maybe.map Tuple.second


{-| Builds the ready review for a freshly loaded document and starts every
request it needs: analysis, and for pull requests commits, comments, and the
revision check.
-}
startReady : Settings -> Maybe ( Snapshot, Load ) -> ReviewDocument -> Model -> ( Model, Effect Msg )
startReady settings previous document model =
    let
        session =
            Session.create (Route.diffUrl model.location) document.revision.baseOid document.revision.headOid

        groups =
            case previous of
                Just ( Snapshot saved, _ ) ->
                    saved.groups

                Nothing ->
                    groupFiles document.files

        -- Panels follow the sidebar's order, so scrolling the full diff
        -- walks the groups and their trees top to bottom.
        ordered =
            List.concatMap (.tree >> FileTree.leaves) groups

        canonical =
            -- A link can name a file added after the cached snapshot.
            -- Let the fresh document decide whether that path is missing.
            case ( model.location.target, previous, Route.selectedPath model.location ) of
                ( Just _, _, _ ) ->
                    model.location

                ( _, Just _, Just _ ) ->
                    model.location

                _ ->
                    canonicalLocation ordered model.location

        ( analysis, kind, diff ) =
            case previous of
                Just ( Snapshot saved, _ ) ->
                    ( saved.analysis, saved.kind, saved.diff )

                Nothing ->
                    ( Analysis.init (FileIndex.fromChanges ordered)
                    , case Route.pullRequest model.location of
                        Just pullRequest ->
                            PullReview (Collaboration.init session pullRequest)

                        Nothing ->
                            ChangeReview
                    , DiffView.init session
                    )

        initial =
            { session = session
            , document = document
            , groups = groups
            , analysis = analysis
            , kind = kind
            , diff = revealSelection canonical diff
            , reload = Maybe.map (Tuple.second >> Checking) previous |> Maybe.withDefault Settled
            , definition = NotAsked
            , sidebar = Navigator.Files
            , highlights =
                case previous of
                    Just ( Snapshot saved, _ ) ->
                        Highlights.reuse session settings.highlightModel saved.highlights

                    Nothing ->
                        NotAsked
            , outline = Outline.init session
            , hunkCursor = Nothing
            }

        ( analyzed, analysisEffect ) =
            if Analysis.reusable session (Settings.analysisOptions settings) initial.analysis then
                ( initial, Effect.none )

            else
                beginAnalysis settings { initial | highlights = NotAsked }

        ( checked, collaborationEffect ) =
            refreshPull settings analyzed

        ( landed, selectionEffect ) =
            case model.location.target of
                Just _ ->
                    land model.location checked model

                Nothing ->
                    ( { model | location = canonical, review = ReviewReady checked }, landOnSelection settings model.location )
    in
    ( landed
    , Effect.batch
        [ if canonical == model.location then
            Effect.none

          else
            Effect.ReplaceUrl (Route.toPath (Route.Review canonical))
        , Maybe.map (Tuple.second >> fetch) previous |> Maybe.withDefault Effect.none
        , collaborationEffect
        , analysisEffect
        , selectionEffect
        ]
    )


{-| A full diff opened on a named file lands on that file's panel, as a
GitHub file anchor does. One-file scope already shows only that file.
-}
landOnSelection : Settings -> ReviewLocation -> Effect Msg
landOnSelection settings requested =
    case ( settings.reviewScope, Route.selectedPath requested ) of
        ( FullDiff, Just path ) ->
            Effect.ScrollIntoView (DiffPanelView.fileAnchor path)

        ( FullDiff, Nothing ) ->
            Effect.none

        ( OneFile, _ ) ->
            Effect.none


{-| Check for work when the read completes. A draft could have been opened
while the new base or head was being fetched.
-}
finishReload : Settings -> ReviewDocument -> ReadyReview -> Model -> ( Model, Effect Msg )
finishReload settings document ready model =
    let
        current =
            ready.document.revision
    in
    if document.revision.headOid == current.headOid && document.revision.baseOid == current.baseOid then
        let
            refreshed =
                { ready | document = { document | files = ready.document.files }, reload = Settled }

            canonical =
                case ( model.location.target, Route.selectedPath model.location ) of
                    ( Nothing, Just path ) ->
                        case FileIndex.get path (Analysis.files ready.analysis) of
                            Nothing ->
                                canonicalLocation (List.concatMap (.tree >> FileTree.leaves) ready.groups) model.location

                            Just _ ->
                                model.location

                    _ ->
                        model.location
        in
        if canonical == model.location then
            ( { model | review = ReviewReady refreshed }, Effect.none )

        else
            ( { model | location = canonical, review = ReviewReady { refreshed | diff = revealSelection canonical refreshed.diff } }, Effect.ReplaceUrl (Route.toPath (Route.Review canonical)) )

    else if hasWork ready then
        ( { model | review = ReviewReady { ready | reload = NewRevision } }, Effect.none )

    else
        startReady settings Nothing document model


refreshPull : Settings -> ReadyReview -> ( ReadyReview, Effect Msg )
refreshPull settings ready =
    let
        read begin request current =
            case current.kind of
                PullReview collaboration ->
                    case begin collaboration of
                        Just next ->
                            let
                                updated =
                                    { current | kind = PullReview next }
                            in
                            ( updated, request updated )

                        Nothing ->
                            ( current, Effect.none )

                ChangeReview ->
                    ( current, Effect.none )

        ( activity, activityRequest ) =
            case ready.kind of
                PullReview collaboration ->
                    beginActivity ready collaboration

                ChangeReview ->
                    ( ready, Effect.none )

        ( commits, commitRequest ) =
            read Collaboration.refreshCommits commitsEffect activity

        ( comments, commentRequest ) =
            case ( settings.gitHubReviews, commits.kind ) of
                ( Enabled, PullReview collaboration ) ->
                    if Collaboration.work collaboration /= Collaboration.Idle then
                        ( commits, Effect.none )

                    else
                        loadComments (Collaboration.refreshComments collaboration) commits

                _ ->
                    ( commits, Effect.none )

        ( revision, revisionRequest ) =
            read Collaboration.beginRevision revisionEffect comments

        ( checked, landingRequest ) =
            checkLanding revision
    in
    ( checked, Effect.batch [ activityRequest, commitRequest, commentRequest, revisionRequest, landingRequest ] )


{-| Selects the first file when the location names none or a missing one.
-}
canonicalLocation : List FileChange -> ReviewLocation -> ReviewLocation
canonicalLocation files current =
    let
        exists path =
            List.any (.path >> (==) path) files
    in
    case Route.surface current.subject of
        Just (Route.DiffFiles _) ->
            selectFirst exists files current

        _ ->
            current


selectFirst : (String -> Bool) -> List FileChange -> ReviewLocation -> ReviewLocation
selectFirst exists files current =
    case ( Route.selectedPath current |> Maybe.map exists, files ) of
        ( Just True, _ ) ->
            current

        ( _, first :: _ ) ->
            Route.selectFile first.path current

        ( _, [] ) ->
            current


reloadActivity : ReadyReview -> Collaboration.Model -> Model -> ( Model, Effect Msg )
reloadActivity ready collaboration model =
    let
        ( next, effect ) =
            beginActivity ready collaboration
    in
    ( { model | review = ReviewReady next }, effect )


beginActivity : ReadyReview -> Collaboration.Model -> ( ReadyReview, Effect Msg )
beginActivity ready collaboration =
    case Collaboration.refreshActivity collaboration of
        Just loading ->
            let
                next =
                    { ready | kind = PullReview loading, diff = DiffView.refreshProgress ready.diff }
            in
            ( next, activityEffect next )

        Nothing ->
            ( { ready | kind = PullReview collaboration }, Effect.none )


activityEffect : ReadyReview -> Effect Msg
activityEffect ready =
    case ready.kind of
        PullReview collaboration ->
            Api.fetchActivity (Collaboration.pull collaboration)
                (Session.headOid ready.session)
                (ReadyMsg << LoadedActivity ready.session)
                (ReadyMsg << ActivityFailed ready.session)

        ChangeReview ->
            Effect.none


commitsEffect : ReadyReview -> Effect Msg
commitsEffect ready =
    case ready.kind of
        PullReview collaboration ->
            Api.fetchCommits (Collaboration.pull collaboration)
                (ReadyMsg << CommitsLoaded ready.session)
                (ReadyMsg << CommitsFailed ready.session)

        ChangeReview ->
            Effect.none


beginAnalysis : Settings -> ReadyReview -> ( ReadyReview, Effect Msg )
beginAnalysis settings ready =
    let
        ( analysis, request ) =
            Analysis.begin ready.session (Settings.analysisOptions settings) ready.analysis
    in
    ( { ready | analysis = analysis }
    , request
        |> Maybe.map
            (\identity ->
                Api.fetchAnalysis (Session.diffUrl ready.session)
                    ready.document.revision
                    (Settings.analysisOptions settings)
                    (ReadyMsg << AnalysisLoaded identity)
                    (ReadyMsg << AnalysisFailed identity)
            )
        |> Maybe.withDefault Effect.none
    )


{-| GitHub threads belong to the pull request, so only a review of its head
loads them.
-}
beginComments : Settings -> ReadyReview -> ( ReadyReview, Effect Msg )
beginComments settings ready =
    case ( ready.kind, settings.gitHubReviews ) of
        ( PullReview collaboration, Enabled ) ->
            startComments collaboration ready

        ( PullReview _, Disabled ) ->
            ( ready, Effect.none )

        ( ChangeReview, _ ) ->
            ( ready, Effect.none )


startComments : Collaboration.Model -> ReadyReview -> ( ReadyReview, Effect Msg )
startComments collaboration ready =
    loadComments (Collaboration.beginComments collaboration) ready


loadComments : Maybe ( Collaboration.Model, Session.Id ) -> ReadyReview -> ( ReadyReview, Effect Msg )
loadComments request ready =
    case request of
        Just ( next, session ) ->
            ( { ready | kind = PullReview next }
            , Api.fetchReviewComments (Collaboration.pull next)
                (ReadyMsg << CommentsLoaded session)
                (ReadyMsg << CommentsFailed session)
            )

        Nothing ->
            ( ready, Effect.none )


revisionEffect : ReadyReview -> Effect Msg
revisionEffect ready =
    case ready.kind of
        PullReview collaboration ->
            Api.checkRevision (Collaboration.pull collaboration)
                (Session.headOid ready.session)
                (ReadyMsg << RevisionLoaded ready.session)
                (ReadyMsg << RevisionFailed ready.session)

        ChangeReview ->
            Effect.none


{-| How long typing must pause before the picker searches GitHub.
-}
reviewerSearchPause : Float
reviewerSearchPause =
    250


searchReviewers : Route.PullRequestRef -> ReviewerRequests.SearchRequest -> String -> Effect Msg
searchReviewers pull request query =
    Api.fetchReviewerCandidates pull
        query
        (ReadyMsg << ReviewerCandidatesLoaded request)
        (ReadyMsg << ReviewerCandidatesFailed request)


{-| Reads whether and how the pull request can land, and its stack. It runs
with the revision poll, so a check that passes on GitHub shows up here.
-}
checkLanding : ReadyReview -> ( ReadyReview, Effect Msg )
checkLanding ready =
    case ready.kind of
        PullReview collaboration ->
            case Collaboration.startLanding Landing.beginStatus collaboration of
                Just ( next, request ) ->
                    ( { ready | kind = PullReview next }
                    , Api.fetchPullStatus (Collaboration.pull next)
                        (ReadyMsg << LandingStatusLoaded request)
                        (ReadyMsg << LandingStatusFailed request)
                    )

                Nothing ->
                    ( ready, Effect.none )

        ChangeReview ->
            ( ready, Effect.none )


withoutChanges : ( Model, Effect Msg ) -> ( Model, Effect Msg, List Change )
withoutChanges ( model, effect ) =
    ( model, effect, [] )


unchanged : Model -> ( Model, Effect Msg, List Change )
unchanged model =
    ( model, Effect.none, [] )



-- VIEW


view : Settings -> Model -> Html Msg
view settings model =
    case model.review of
        ReviewLoading (Load url _) ->
            loadingView url

        ReviewFailure _ error ->
            section [ class "review-load-error", attribute "role" "alert" ]
                [ strong [] [ text "Could not load this change" ]
                , p [] [ text (ApiError.message error) ]
                , button [ type_ "button", onClick Refreshed ] [ text "Try again" ]
                ]

        ReviewReady ready ->
            readyView settings model.location ready


loadingView : String -> Html Msg
loadingView url =
    section [ class "review-loading", attribute "role" "status" ]
        [ div [ class "review-loading-card" ]
            [ span [ class "review-loading-spinner" ] []
            , div [ class "review-loading-copy" ]
                [ strong [] [ text "Loading the latest change…" ]
                , code [] [ text (String.replace "https://github.com/" "" url) ]
                , span [] [ text "Resolving metadata and an immutable diff revision." ]
                ]
            ]
        ]


readyView : Settings -> ReviewLocation -> ReadyReview -> Html Msg
readyView settings reviewLocation ready =
    let
        workspace review =
            div []
                [ reviewStatus review
                , DefinitionView.view (ReadyMsg ClosedDiffOptions) (ReadyMsg << ChooseDefinition) review.definition
                , case Route.surface reviewLocation.subject of
                    Just (Route.Overview mode) ->
                        Html.map ReadyMsg
                            (HighlightsView.view
                                { jump = \item -> SelectedLine item.path item.side item.line
                                , generate = GenerateHighlights
                                , change = ChangedSetting
                                , select = SelectedSurface << Route.Overview
                                , toggle = ToggleOutline
                                , collapse = CollapseOutline
                                , definition = FindDefinition
                                }
                                settings
                                mode
                                (Analysis.status review.analysis)
                                (Analysis.files review.analysis)
                                review.highlights
                                review.outline
                            )

                    _ ->
                        reviewWorkspace settings reviewLocation review
                ]
    in
    main_ [ class "review-page review-grid" ]
        [ reviewHeader settings reviewLocation ready
        , reviewToolbar settings reviewLocation ready
        , case reviewLocation.subject of
            PullRequest _ (PullConversation anchor) ->
                div []
                    [ Description.view ready.document.author ready.document.descriptionHtml
                    , case ready.kind of
                        PullReview collaboration ->
                            Conversation.view (\oid -> ReadyMsg (SelectedPullView (PullCommitFiles (Git.oidToString oid) (Route.DiffFiles Nothing)))) anchor (Collaboration.activity collaboration)

                        ChangeReview ->
                            text ""
                    ]

            PullRequest _ (PullSince from _ _) ->
                div [ class "commit-diff-view" ]
                    [ div [ class "commit-detail" ]
                        [ button [ type_ "button", onClick (ReadyMsg (SelectedPullView (PullFiles (Route.DiffFiles Nothing)))) ] [ text "All files" ]
                        , h1 []
                            [ text
                                (if ready.document.revision.baseOid == from then
                                    "Changes since your last review"

                                 else
                                    "History diverged. Showing changes since the common ancestor."
                                )
                            ]
                        ]
                    , if List.isEmpty ready.document.files then
                        pageState "No changes since your last review."

                      else
                        workspace ready
                    ]

            PullRequest _ PullCommits ->
                commitsView ready

            PullRequest _ (PullCommitFiles sha _) ->
                div [ class "commit-diff-view" ]
                    [ div [ class "commit-detail" ]
                        [ button [ type_ "button", onClick (ReadyMsg (SelectedPullView PullCommits)) ] [ text "← All commits" ]
                        , h1 [] [ text ("Commit " ++ String.left 12 sha) ]
                        ]
                    , workspace ready
                    ]

            PullRequest _ (PullFiles _) ->
                workspace ready

            Compare _ _ ->
                workspace ready

            Commit _ _ ->
                workspace ready
        , case ready.kind of
            PullReview collaboration ->
                Html.map ReadyMsg (CollaborationView.reviewComposer collaborationActions collaboration)

            ChangeReview ->
                text ""
        ]


reviewHeader : Settings -> ReviewLocation -> ReadyReview -> Html Msg
reviewHeader settings reviewLocation ready =
    let
        files =
            ready.document.files

        repository =
            Git.repositoryToString reviewLocation.repository

        -- Files whose role starts collapsed are counted apart, so skimming
        -- them never inflates the progress on the code that needs reading.
        ( toRead, lowSignal ) =
            List.partition (\file -> Settings.roleVisibility settings file.role == Expanded) files

        progress group =
            String.fromInt (List.length (List.filter (\file -> DiffView.fileIsReviewed (DiffView.fileState file.path ready.diff)) group))
                ++ "/"
                ++ String.fromInt (List.length group)
    in
    header [ class "review-header" ]
        [ div [ class "review-header-copy" ]
            [ div [ class "review-kicker" ]
                [ a [ href ("/" ++ repository) ] [ text repository ]
                , span [] [ text (Route.reviewLabel reviewLocation) ]
                , backingBadge ready.document
                ]
            , h1 [] [ text ready.document.title ]
            , p []
                ((case ready.kind of
                    PullReview collaboration ->
                        LandingView.state (Collaboration.landing collaboration)

                    ChangeReview ->
                        text ""
                 )
                    :: changeSummary reviewLocation ready.document
                )
            , case ready.kind of
                PullReview collaboration ->
                    LandingView.stack (stackPath reviewLocation) (Collaboration.pull collaboration).number (Collaboration.landing collaboration)

                ChangeReview ->
                    text ""
            , case ready.kind of
                PullReview collaboration ->
                    LandingView.reviewers reviewerActions (Collaboration.reviewerRequests collaboration) (Collaboration.landing collaboration)

                ChangeReview ->
                    text ""
            ]
        , div [ class "review-summary" ]
            [ case ready.kind of
                PullReview collaboration ->
                    case Collaboration.activity collaboration of
                        Success _ data ->
                            case data.lastReview of
                                Nothing ->
                                    text ""

                                Just oid ->
                                    if oid == data.head then
                                        span [ class "inbox-activity" ] [ text "Reviewed latest" ]

                                    else
                                        button [ type_ "button", onClick (ReadyMsg (SelectedPullView (PullSince oid data.head (Route.DiffFiles Nothing)))) ] [ text "Changes since your last review" ]

                        Failure _ error ->
                            span [ class "form-error", attribute "role" "alert" ] [ text (ApiError.message error) ]

                        _ ->
                            text ""

                ChangeReview ->
                    text ""
            , metric (progress toRead) "reviewed" "is-progress"
            , if List.isEmpty lowSignal then
                text ""

              else
                metric (progress lowSignal) "collapsed by role" "is-low-signal"
            , metric ("+" ++ String.fromInt (List.sum (List.map .additions files))) "added" "is-addition"
            , metric ("−" ++ String.fromInt (List.sum (List.map .deletions files))) "removed" "is-deletion"
            , case ready.reload of
                Reloading _ ->
                    button [ type_ "button", disabled True ] [ text "Refreshing…" ]

                Checking _ ->
                    button [ type_ "button", disabled True ] [ text "Refresh", Keyboard.hint (Keyboard.Global Keyboard.Refresh) ]

                _ ->
                    button [ type_ "button", disabled (ready.reload == NewRevision && hasWork ready), attribute "title" "Refresh diff from GitHub", onClick Refreshed ] [ text "Refresh", Keyboard.hint (Keyboard.Global Keyboard.Refresh) ]
            ]
        , case ready.reload of
            ReloadFailed error ->
                div [ class "revision-notice is-error", attribute "role" "alert" ] [ text (ApiError.message error) ]

            NewRevision ->
                div [ class "revision-notice", attribute "role" "status" ]
                    [ text
                        (if hasWork ready then
                            "A newer revision is available. Finish your review edits before refreshing."

                         else
                            "A newer revision is available. Refresh to load it."
                        )
                    ]

            Checking _ ->
                text ""

            Settled ->
                text ""

            Reloading _ ->
                text ""
        , case ready.kind of
            PullReview collaboration ->
                if ready.reload == NewRevision then
                    text ""

                else
                    revisionNotice (Collaboration.revision collaboration)

            ChangeReview ->
                text ""
        , case ready.kind of
            PullReview collaboration ->
                LandingView.controls landingActions (Collaboration.landing collaboration)

            ChangeReview ->
                text ""
        ]


reviewerActions : LandingView.ReviewerActions Msg
reviewerActions =
    { togglePicker = ReadyMsg << ToggledReviewerPicker
    , search = ReadyMsg << ChangedReviewerQuery
    , change = ReadyMsg << SubmittedReviewerChange
    }


landingActions : LandingView.Actions Msg
landingActions =
    { chooseMethod = ReadyMsg << ChoseMergeMethod
    , confirm = ReadyMsg << ConfirmedLanding
    , cancel = ReadyMsg CancelledLanding
    , land = ReadyMsg << SubmittedLanding
    }


{-| A stacked pull request opens on its files, as the current one does.
-}
stackPath : ReviewLocation -> Int -> String
stackPath reviewLocation number =
    Route.toPath (Route.Review { repository = reviewLocation.repository, target = Nothing, subject = PullRequest number (PullFiles (Route.DiffFiles Nothing)) })


{-| Describes the change the way GitHub does for its subject.
-}
changeSummary : ReviewLocation -> ReviewDocument -> List (Html msg)
changeSummary reviewLocation document =
    let
        merge =
            [ text (document.author ++ " wants to merge "), code [] [ text document.head ], text " into ", code [] [ text document.base ] ]

        committed =
            [ text (document.author ++ " committed ")
            , code [] [ text (Git.shortOid document.revision.headOid) ]
            , text " on parent "
            , code [] [ text (Git.shortOid document.revision.baseOid) ]
            ]
    in
    case reviewLocation.subject of
        PullRequest _ (PullFiles _) ->
            merge

        PullRequest _ (PullConversation _) ->
            merge

        PullRequest _ (PullSince from head _) ->
            [ text "Comparing ", code [] [ text (Git.shortOid from) ], text " to ", code [] [ text (Git.shortOid head) ] ]

        PullRequest _ PullCommits ->
            merge

        PullRequest _ (PullCommitFiles _ _) ->
            committed

        Commit _ _ ->
            committed

        Compare _ _ ->
            [ text "Comparing ", code [] [ text document.base ], text " … ", code [] [ text document.head ] ]


{-| Review-wide failures, rendered once instead of per file. Progress is in
the toolbar.
-}
reviewStatus : ReadyReview -> Html Msg
reviewStatus ready =
    div []
        [ div [] (List.map (\( path, error ) -> div [ class "review-comments-error", attribute "role" "alert" ] [ text (path ++ " · " ++ ApiError.message error) ]) (DiffView.saveErrors ready.diff))
        , case Analysis.status ready.analysis of
            Analysis.AnalysisInFlight ->
                text ""

            Analysis.AnalysisFailure error ->
                div [ class "review-analysis-status is-error", attribute "role" "alert" ] [ text (ApiError.message error) ]

            Analysis.AnalysisComplete ->
                text ""

            Analysis.AnalysisDisabled ->
                text ""
        , case ready.kind of
            PullReview collaboration ->
                case Collaboration.comments collaboration of
                    Failure _ error ->
                        div [ class "review-comments-error", attribute "role" "alert" ] [ text ("Could not load GitHub review threads: " ++ ApiError.message error) ]

                    Loading _ ->
                        text ""

                    Success _ _ ->
                        text ""

                    NotAsked ->
                        text ""

            ChangeReview ->
                text ""
        ]


backingBadge : ReviewDocument -> Html Msg
backingBadge document =
    case document.source of
        LocalSource _ ->
            span [ class "backing-badge is-local" ] [ text ("local · " ++ Git.shortOid document.revision.headOid) ]

        GitHubSource ->
            span [ class "backing-badge is-github" ] [ text "GitHub" ]


metric : String -> String -> String -> Html msg
metric amount description extra =
    div [ class ("review-metric " ++ extra) ] [ strong [] [ text amount ], span [] [ text description ] ]


revisionNotice : Remote Session.Id ApiError Revision -> Html Msg
revisionNotice revision =
    case revision of
        Success _ (LocalRevision { head }) ->
            case head of
                HeadCurrent ->
                    text ""

                HeadBehind _ ->
                    div [ class "revision-notice" ]
                        [ span [] [ text "A newer revision is available." ]
                        , button [ type_ "button", onClick Refreshed ] [ text "Load latest" ]
                        ]

        Success _ GitHubRevision ->
            text ""

        Failure _ error ->
            div [ class "revision-notice is-error" ] [ text (ApiError.message error) ]

        Loading _ ->
            text ""

        NotAsked ->
            text ""


reviewToolbar : Settings -> ReviewLocation -> ReadyReview -> Html Msg
reviewToolbar settings reviewLocation ready =
    Html.map ReadyMsg
        (ToolbarView.view
            { settings = settings
            , surface = Route.surface reviewLocation.subject
            , selectSurface = SelectedSurface
            , highlightCount = Navigation.highlightCount (FileIndex.navigation (Analysis.files ready.analysis))
            , pullTabs =
                case reviewLocation.subject of
                    PullRequest _ pullView ->
                        Just
                            { current = pullView, select = SelectedPullView }

                    Compare _ _ ->
                        Nothing

                    Commit _ _ ->
                        Nothing
            , filter = DiffView.filterText ready.diff
            , searchMode = DiffView.searchMode ready.diff
            , changeFilter = ChangedFilter
            , selectSearchMode = SelectedSearchMode
            , changeSetting = ChangedSetting
            , optionsOpen = DiffView.optionsOpen ready.diff
            , toggleOptions = ToggledDiffOptions
            , closeOptions = ClosedDiffOptions
            , progress =
                case Analysis.status ready.analysis of
                    Analysis.AnalysisInFlight ->
                        Just "Analyzing syntax trees…"

                    Analysis.AnalysisFailure _ ->
                        Nothing

                    Analysis.AnalysisComplete ->
                        Nothing

                    Analysis.AnalysisDisabled ->
                        Nothing
            }
        )


reviewWorkspace : Settings -> ReviewLocation -> ReadyReview -> Html Msg
reviewWorkspace settings reviewLocation ready =
    let
        visible =
            visibleFiles settings reviewLocation ready

        collapsed =
            settings.sidebar == Collapsed
    in
    div [ classList [ ( "workspace", True ), ( "sidebar-collapsed", collapsed ) ] ]
        [ aside [ class "file-sidebar", attribute "data-viewport-scroll-region" "" ]
            [ button
                [ type_ "button"
                , class "sidebar-toggle"
                , attribute "title"
                    (if collapsed then
                        "Expand file sidebar"

                     else
                        "Collapse file sidebar"
                    )
                , onClick
                    (ReadyMsg
                        (ChangedSetting
                            (Settings.SetSidebar
                                (if collapsed then
                                    Expanded

                                 else
                                    Collapsed
                                )
                            )
                        )
                    )
                ]
                [ Icon.view
                    (if collapsed then
                        Icon.SidebarExpand

                     else
                        Icon.SidebarCollapse
                    )
                , Keyboard.hint (Keyboard.Review Keyboard.ToggleSidebar)
                ]
            , if collapsed then
                text ""

              else
                div [ class "file-sidebar-content" ]
                    [ header [] [ strong [] [ text "Changed files" ], span [ class "count-badge" ] [ text (String.fromInt (List.length ready.document.files)) ] ]
                    , Html.map ReadyMsg
                        (Navigator.view
                            { select = SelectedSidebar, jump = \location_ -> SelectedLine location_.path location_.side location_.line, comment = SelectedThread, filterThreads = ChangedThreadFilter }
                            ready.sidebar
                            (Analysis.status ready.analysis)
                            (FileIndex.navigation (Analysis.files ready.analysis))
                            (case ready.kind of
                                PullReview collaboration ->
                                    Just collaboration

                                ChangeReview ->
                                    Nothing
                            )
                            (reviewFileTree reviewLocation ready)
                        )
                    ]
            ]
        , Keyed.node "section"
            [ classList
                [ ( "review-diffs", True )
                , ( "full-diff", settings.reviewScope == FullDiff )
                , ( "diff-colors-disabled", settings.diffColors == Disabled )
                ]
            ]
            (case visible of
                [] ->
                    [ ( "empty", div [ class "empty-diff" ] [ h1 [] [ text "No matching files" ], p [] [ text "Change or clear the review search." ] ] ) ]

                _ ->
                    List.map (\file -> ( (FileIndex.change file).path, Html.map ReadyMsg (renderFileDiff settings reviewLocation ready file) )) visible
            )
        ]


visibleFiles : Settings -> ReviewLocation -> ReadyReview -> List FileIndex.File
visibleFiles settings reviewLocation ready =
    let
        searched =
            navigableFiles ready
    in
    case settings.reviewScope of
        FullDiff ->
            searched

        OneFile ->
            case Route.selectedPath reviewLocation of
                Just selected ->
                    List.filter (FileIndex.change >> .path >> (==) selected) searched

                Nothing ->
                    List.take 1 searched


renderFileDiff : Settings -> ReviewLocation -> ReadyReview -> FileIndex.File -> Html ReadyMsg
renderFileDiff settings reviewLocation ready file =
    let
        path =
            (FileIndex.change file).path
    in
    -- Keep both lazy renderer identities stable. Wrapping the target in a
    -- fresh selection value would repaint the active file on every keypress.
    (if Route.selectedPath reviewLocation == Just path then
        Lazy.lazy8 selectedPanel reviewLocation.target

     else
        Lazy.lazy8 otherPanel Nothing
    )
        (DiffPanelView.layout settings.viewMode (isPullReview ready))
        (DiffPanelView.lineOptions settings.whitespace settings.syntaxHighlighting)
        (defaultVisibility settings ready (FileIndex.change file))
        (Route.blobUrl reviewLocation.repository ready.document.revision.headOid path)
        file
        (DiffView.fileState path ready.diff)
        (case ready.kind of
            PullReview collaboration ->
                Collaboration.fileState path collaboration

            ChangeReview ->
                Collaboration.noFileState
        )


isPullReview : ReadyReview -> Bool
isPullReview ready =
    case ready.kind of
        PullReview _ ->
            True

        ChangeReview ->
            False



-- Each role group can contain folders with the same name.


folderKey : FileRole.Group -> String -> String
folderKey group path =
    FileRole.groupLabel group ++ ":" ++ path


revealInTree : FileChange -> DiffView.Model -> DiffView.Model
revealInTree file =
    FileTree.ancestors file.path
        |> List.map (folderKey (FileRole.group file.role))
        |> DiffView.revealFolders


reviewFileTree : ReviewLocation -> ReadyReview -> Html ReadyMsg
reviewFileTree reviewLocation ready =
    let
        groupTree { group, tree } =
            FileTreeView.view
                { selectedPath = Route.selectedPath reviewLocation
                , isReviewed = \path -> DiffView.fileIsReviewed (DiffView.fileState path ready.diff)
                , isCollapsed = folderKey group >> (\key -> DiffView.isFolderCollapsed key ready.diff)
                , toggleFolder = folderKey group >> ToggledFolder
                , selectFile = SelectedFile
                }
                tree
    in
    case ready.groups of
        [ only ] ->
            groupTree only

        groups ->
            div [ class "file-groups" ]
                (List.map
                    (\fileGroup ->
                        section [ class "file-group" ]
                            [ header [ class "file-group-header" ]
                                [ span [] [ text (FileRole.groupLabel fileGroup.group) ]
                                , span [ class "tree-count" ] [ text (String.fromInt (List.length (FileTree.leaves fileGroup.tree))) ]
                                ]
                            , groupTree fileGroup
                            ]
                    )
                    groups
                )


commitsView : ReadyReview -> Html Msg
commitsView ready =
    section [ class "commits-view" ]
        [ case ready.kind of
            PullReview collaboration ->
                case Collaboration.commits collaboration of
                    Loading _ ->
                        pageState "Loading commits…"

                    Failure _ error ->
                        div [ class "page-state is-error" ] [ text (ApiError.message error) ]

                    Success _ commits ->
                        div [ class "pr-commits" ]
                            [ header [ class "overview-heading" ] [ Icon.view Icon.Commit, text "Commits", span [ class "count-badge" ] [ text (String.fromInt (List.length commits)) ] ]
                            , div [ class "pr-commit-list" ] (List.map commitRow commits)
                            ]

                    NotAsked ->
                        pageState "Loading commits…"

            ChangeReview ->
                text ""
        ]


commitRow : PullCommit -> Html Msg
commitRow commit =
    let
        lines =
            String.lines commit.message

        subject =
            List.head lines |> Maybe.withDefault ""

        body =
            String.join "\n" (List.drop 1 lines) |> String.trim

        open =
            ReadyMsg (SelectedPullView (PullCommitFiles (Git.oidToString commit.sha) (Route.DiffFiles Nothing)))
    in
    Html.article [ class "pr-commit-row" ]
        [ div [ class "pr-commit-copy" ]
            [ button [ type_ "button", class "pr-commit-subject", Html.Attributes.title subject, onClick open ] [ text subject ]
            , if String.isEmpty body then
                text ""

              else
                Html.details [ class "pr-commit-message" ]
                    [ Html.summary [ attribute "aria-label" ("Commit message for " ++ Git.shortOid commit.sha) ] [ text "…" ]
                    , Html.pre [] [ text body ]
                    ]
            , div [ class "pr-commit-author" ]
                [ case commit.avatarUrl of
                    Just avatar ->
                        Html.img [ Html.Attributes.src avatar, Html.Attributes.alt "" ] []

                    Nothing ->
                        Icon.view Icon.Commit
                , span [] [ text commit.author ]
                , case commit.authoredAt of
                    Just authoredAt ->
                        span [] [ text "committed ", TimeView.view authoredAt ]

                    Nothing ->
                        text ""
                ]
            ]
        , button [ type_ "button", class "pr-commit-sha", onClick open, Html.Attributes.title (Git.oidToString commit.sha) ]
            [ code [] [ text (Git.shortOid commit.sha) ], Icon.view Icon.Code ]
        ]


collaborationActions : CollaborationView.Actions ReadyMsg
collaborationActions =
    { toggleThread = ToggledThread
    , toggleResolution = ToggledResolution
    , changeReply = ChangedReply
    , submitReply = SubmittedReply
    , changeInlineBody = ChangedInlineBody
    , cancelInline = CancelledInlineComposer
    , submitInline = SubmittedInlineComment
    , changeReviewBody = ChangedReviewBody
    , submitReview = SubmittedReview
    }


selectedPanel : DiffPanelView.Panel ReadyMsg
selectedPanel =
    DiffPanelView.view panelActions DiffPanelView.Selected


otherPanel : DiffPanelView.Panel ReadyMsg
otherPanel =
    DiffPanelView.view panelActions DiffPanelView.Unselected


panelActions : DiffPanelView.Actions ReadyMsg
panelActions =
    { visibleFile = ScrolledToFile
    , setFileVisibility = SetFileVisibility
    , toggleFullFile = ToggledFullFile
    , toggleReviewed = ToggledReviewed
    , setHunkVisibility = SetHunkVisibility
    , toggleSourceFold = ToggledSourceFold
    , selectLine = SelectedLine
    , definition = FindDefinition
    , selectGutter = SelectedGutter
    , openInlineComposer = OpenedInlineComposer
    , collaboration = collaborationActions
    }


pageState : String -> Html msg
pageState message =
    div [ class "page-state" ] [ span [ class "loading-spinner" ] [], text message ]
