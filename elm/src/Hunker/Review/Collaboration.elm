module Hunker.Review.Collaboration exposing
    ( Anchor
    , FileState
    , Inline(..)
    , InlineError(..)
    , InlineRequest
    , InlineSubmission
    , Model
    , Participation(..)
    , ReplyDraft(..)
    , ReplyRequest
    , ReplySubmission
    , ResolutionRequest
    , ReviewDraft(..)
    , ReviewOutcome(..)
    , ReviewRequest
    , ReviewSubmission
    , ReviewThreads(..)
    , Thread
    , ThreadFilter
    , ThreadMatch
    , ThreadStatus(..)
    , Work(..)
    , activity
    , activityFailed
    , activityLoaded
    , beginComments
    , beginReply
    , beginResolution
    , beginReview
    , beginRevision
    , cancelInline
    , changeInlineBody
    , changeReply
    , changeReviewBody
    , comments
    , commentsFailed
    , commentsLoaded
    , commits
    , commitsFailed
    , commitsLoaded
    , containsComment
    , defaultFilter
    , detachedThreads
    , fileState
    , finishResolution
    , init
    , inline
    , inlineAnchor
    , inlineFailed
    , inlineLoaded
    , isThreadCollapsed
    , landing
    , mapLanding
    , mapReviewerRequests
    , matchingThreads
    , noFileState
    , openInline
    , pull
    , readingActivity
    , refreshActivity
    , refreshComments
    , refreshCommits
    , replyDraft
    , replyFailed
    , replyLoaded
    , resolution
    , revealComment
    , reviewDraft
    , reviewFailed
    , reviewLoaded
    , reviewRequestAction
    , reviewThreads
    , reviewerRequests
    , revision
    , revisionFailed
    , revisionLoaded
    , session
    , setThreadFilter
    , snapshot
    , startLanding
    , startReviewerRequests
    , submitInline
    , threadFilter
    , threadsAt
    , toggleThread
    , unresolved
    , work
    )

{-| GitHub collaboration for one pull-request review.

Every draft owns its in-flight state: a reply draft per thread, one inline
composer per file, and one review summary. A draft that is sending cannot be
edited or resubmitted, and a response only settles the draft that sent it.

Per-file state is stored, not derived, so each lazily rendered file panel
receives a stable value.

-}

import Dict exposing (Dict)
import Hunker.ApiError exposing (ApiError)
import Hunker.Diff as Diff
import Hunker.Domain.Activity exposing (Activity, Resolution(..))
import Hunker.Domain.Review exposing (CommentAnchor(..), CommentSide(..), PullCommit, ReviewAction(..), ReviewComment, Revision)
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Landing as Landing
import Hunker.Review.ReviewerRequests as ReviewerRequests
import Hunker.Review.Session as Session
import Hunker.Route exposing (PullRequestRef)
import Hunker.Target as Target
import Set exposing (Set)


type Model
    = Model Details


type alias Details =
    { session : Session.Id
    , pull : PullRequestRef
    , activity : Read Activity
    , commits : Read (List PullCommit)
    , revision : Read Revision
    , comments : Read ()
    , threadFilter : ThreadFilter
    , files : Dict String FileState
    , review : ReviewDraft
    , landing : Landing.Model
    , reviewers : ReviewerRequests.Model
    }


type FileState
    = FileState FileDetails


type alias FileDetails =
    { threads : FileThreads
    , collapsed : Set Int
    , resolutions : Dict Int (Remote ResolutionRequest ApiError ())
    , replies : Dict Int ReplyDraft
    , inline : Inline
    }


{-| Threads indexed once by side and line, so rendering a line never scans
the file's comments.
-}
type alias FileThreads =
    { left : Dict Int (List Thread)
    , right : Dict Int (List Thread)
    , detached : List Thread
    }


type ThreadStatus
    = AllThreads
    | Unresolved
    | Resolved


type Participation
    = Everyone
    | Mine


type alias ThreadFilter =
    { status : ThreadStatus, participation : Participation }


type alias ThreadMatch =
    { thread : Thread, comment : ReviewComment }


type alias Thread =
    { root : ReviewComment
    , replies : List ReviewComment
    }


type alias Anchor =
    { path : String
    , lines : Target.Lines
    }


type ReplyDraft
    = EditingReply String (Maybe ApiError)
    | SendingReply ReplyRequest String


type Inline
    = InlineClosed
    | Composing Anchor String (Maybe InlineError)
    | SubmittingInline InlineRequest Anchor String


type InlineError
    = DraftInUse
    | PostFailed ApiError


type ReviewDraft
    = DraftingReview String (Maybe ReviewOutcome)
    | SubmittingReview ReviewRequest String


type ReviewOutcome
    = ReviewAccepted ReviewAction
    | ReviewRejected ApiError


type ReplyRequest
    = ReplyRequest Session.Id String Int


type InlineRequest
    = InlineRequest Session.Id Anchor


type ReviewRequest
    = ReviewRequest Session.Id ReviewAction


type alias ReplySubmission =
    { request : ReplyRequest
    , pull : PullRequestRef
    , commentId : Int
    , body : String
    }


type alias InlineSubmission =
    { request : InlineRequest
    , anchor : Anchor
    , body : String
    }


type alias ReviewSubmission =
    { request : ReviewRequest
    , pull : PullRequestRef
    , action : ReviewAction
    , body : String
    }


init : Session.Id -> PullRequestRef -> Model
init sessionId pullRequest =
    Model
        { session = sessionId
        , pull = pullRequest
        , activity = Unread
        , commits = Unread
        , revision = Unread
        , comments = Unread
        , threadFilter = defaultFilter
        , files = Dict.empty
        , review = DraftingReview "" Nothing
        , landing = Landing.init sessionId pullRequest
        , reviewers = ReviewerRequests.init sessionId
        }


{-| File state for files without collaboration, shared so lazy panels keep a
stable argument.
-}
noFileState : FileState
noFileState =
    emptyFileState


emptyFileState : FileState
emptyFileState =
    FileState
        { threads = emptyThreads
        , collapsed = Set.empty
        , resolutions = Dict.empty
        , replies = Dict.empty
        , inline = InlineClosed
        }


session : Model -> Session.Id
session (Model details) =
    details.session


pull : Model -> PullRequestRef
pull (Model details) =
    details.pull


fileState : String -> Model -> FileState
fileState path (Model details) =
    Dict.get path details.files |> Maybe.withDefault emptyFileState


updateFile : String -> (FileDetails -> FileDetails) -> Model -> Model
updateFile path transform ((Model details) as model) =
    let
        (FileState current) =
            fileState path model
    in
    Model { details | files = Dict.insert path (FileState (transform current)) details.files }


{-| Only the pending read can settle. A refresh carries its last success
so readers don't flash a loading state or lose content on network failure.
-}
type Read value
    = Unread
    | Pending Session.Id (Maybe value)
    | ReadFailed Session.Id ApiError
    | Received Session.Id value


visible : Read value -> Remote Session.Id ApiError value
visible read =
    case read of
        Unread ->
            NotAsked

        Pending id Nothing ->
            Loading id

        Pending id (Just value) ->
            Success id value

        Received id value ->
            Success id value

        ReadFailed id error ->
            Failure id error


snapshotRead : Read value -> Read value
snapshotRead read =
    case visible read of
        Success id value ->
            Received id value

        _ ->
            Unread


startRead : Session.Id -> Read value -> Maybe (Read value)
startRead id read =
    case read of
        Pending _ _ ->
            Nothing

        Received _ value ->
            Just (Pending id (Just value))

        Unread ->
            Just (Pending id Nothing)

        ReadFailed _ _ ->
            Just (Pending id Nothing)


pending : Session.Id -> Read value -> Bool
pending requested read =
    case read of
        Pending active _ ->
            requested == active

        _ ->
            False


settle : Session.Id -> Result ApiError value -> Read value -> Read value
settle requested result current =
    if pending requested current then
        case result of
            Ok value ->
                Received requested value

            Err error ->
                case current of
                    Pending _ (Just value) ->
                        Received requested value

                    _ ->
                        ReadFailed requested error

    else
        current


snapshot : Model -> Model
snapshot (Model details) =
    Model { details | activity = snapshotRead details.activity, commits = snapshotRead details.commits, comments = snapshotRead details.comments, revision = snapshotRead details.revision, landing = Landing.snapshot details.landing, reviewers = ReviewerRequests.init details.session }


{-| Unsent edits may be restored on a warm visit. Sending a write twice
would be unsafe, so a review with an outstanding write is never cached.
-}
type Work
    = Idle
    | Editing
    | Sending


work : Model -> Work
work (Model details) =
    let
        combine item rest =
            case ( item, rest ) of
                ( Sending, _ ) ->
                    Sending

                ( _, Sending ) ->
                    Sending

                ( Editing, _ ) ->
                    Editing

                ( _, Editing ) ->
                    Editing

                ( Idle, Idle ) ->
                    Idle

        draft body =
            if String.isEmpty body then
                Idle

            else
                Editing

        replyWork reply =
            case reply of
                EditingReply body _ ->
                    draft body

                SendingReply _ _ ->
                    Sending

        fileWork (FileState file) =
            let
                inlineWork =
                    case file.inline of
                        InlineClosed ->
                            Idle

                        Composing _ _ _ ->
                            Editing

                        SubmittingInline _ _ _ ->
                            Sending

                resolutionWork state =
                    case state of
                        Loading _ ->
                            Sending

                        _ ->
                            Idle
            in
            List.foldl combine
                inlineWork
                (List.map replyWork (Dict.values file.replies) ++ List.map resolutionWork (Dict.values file.resolutions))

        landingWork =
            case Landing.landingAction details.landing of
                Landing.Idle _ ->
                    Idle

                Landing.Sending _ ->
                    Sending

                Landing.Confirming _ ->
                    Editing

        reviewerWork =
            case ReviewerRequests.change details.reviewers of
                ReviewerRequests.Idle _ ->
                    Idle

                ReviewerRequests.Sending _ ->
                    Sending
    in
    case details.review of
        SubmittingReview _ _ ->
            Sending

        DraftingReview body _ ->
            Dict.foldl (\_ file -> combine (fileWork file)) (combine (draft body) (combine landingWork reviewerWork)) details.files



-- LANDING


landing : Model -> Landing.Model
landing (Model details) =
    details.landing


mapLanding : (Landing.Model -> Landing.Model) -> Model -> Model
mapLanding transform (Model details) =
    Model { details | landing = transform details.landing }


reviewerRequests : Model -> ReviewerRequests.Model
reviewerRequests (Model details) =
    details.reviewers


mapReviewerRequests : (ReviewerRequests.Model -> ReviewerRequests.Model) -> Model -> Model
mapReviewerRequests transform (Model details) =
    Model { details | reviewers = transform details.reviewers }


startReviewerRequests : (ReviewerRequests.Model -> Maybe ( ReviewerRequests.Model, start )) -> Model -> Maybe ( Model, start )
startReviewerRequests start (Model details) =
    start details.reviewers
        |> Maybe.map (Tuple.mapFirst (\next -> Model { details | reviewers = next }))


startLanding : (Landing.Model -> Maybe ( Landing.Model, start )) -> Model -> Maybe ( Model, start )
startLanding start (Model details) =
    start details.landing
        |> Maybe.map (Tuple.mapFirst (\next -> Model { details | landing = next }))



-- COMMITS AND REVISION


activity : Model -> Remote Session.Id ApiError Activity
activity (Model details) =
    visible details.activity


readingActivity : Session.Id -> Model -> Bool
readingActivity requested (Model details) =
    pending requested details.activity


refreshActivity : Model -> Maybe Model
refreshActivity (Model details) =
    startRead details.session details.activity |> Maybe.map (\read -> Model { details | activity = read })


refreshCommits : Model -> Maybe Model
refreshCommits (Model details) =
    startRead details.session details.commits |> Maybe.map (\read -> Model { details | commits = read })


activityLoaded : Session.Id -> Activity -> Model -> Model
activityLoaded requested value (Model details) =
    Model { details | activity = settle requested (Ok value) details.activity }


activityFailed : Session.Id -> ApiError -> Model -> Model
activityFailed requested error (Model details) =
    Model { details | activity = settle requested (Err error) details.activity }


commits : Model -> Remote Session.Id ApiError (List PullCommit)
commits (Model details) =
    visible details.commits


commitsLoaded : Session.Id -> List PullCommit -> Model -> Model
commitsLoaded requested value (Model details) =
    Model { details | commits = settle requested (Ok value) details.commits }


commitsFailed : Session.Id -> ApiError -> Model -> Model
commitsFailed requested error (Model details) =
    Model { details | commits = settle requested (Err error) details.commits }


revision : Model -> Remote Session.Id ApiError Revision
revision (Model details) =
    visible details.revision


beginRevision : Model -> Maybe Model
beginRevision (Model details) =
    startRead details.session details.revision |> Maybe.map (\read -> Model { details | revision = read })


revisionLoaded : Session.Id -> Revision -> Model -> Model
revisionLoaded requested value (Model details) =
    Model { details | revision = settle requested (Ok value) details.revision }


revisionFailed : Session.Id -> ApiError -> Model -> Model
revisionFailed requested error (Model details) =
    Model { details | revision = settle requested (Err error) details.revision }



-- COMMENTS


{-| Review-wide comment loading, rendered once near the review toolbar.
-}
comments : Model -> Remote Session.Id ApiError ()
comments (Model details) =
    visible details.comments


{-| Starts loading comments unless they are already loading or loaded.
-}
beginComments : Model -> Maybe ( Model, Session.Id )
beginComments ((Model details) as model) =
    case details.comments of
        Received _ _ ->
            Nothing

        _ ->
            refreshComments model


refreshComments : Model -> Maybe ( Model, Session.Id )
refreshComments (Model details) =
    startRead details.session details.comments |> Maybe.map (\read -> ( Model { details | comments = read }, details.session ))


commentsLoaded : Session.Id -> List ReviewComment -> Model -> Model
commentsLoaded requested values ((Model details) as model) =
    if pending requested details.comments then
        let
            incoming =
                indexThreads values

            replace threads ((FileState file) as original) =
                if file.threads == threads then
                    original

                else
                    FileState { file | threads = threads, collapsed = Set.union file.collapsed (Set.diff (resolvedRoots threads) (resolvedRoots file.threads)) }

            -- An absent path means its last thread disappeared. Keep the
            -- local composer and collapse choices on that file.
            files =
                Dict.merge
                    (\path threads -> Dict.insert path (replace threads emptyFileState))
                    (\path threads file -> Dict.insert path (replace threads file))
                    (\path file -> Dict.insert path (replace emptyThreads file))
                    incoming
                    details.files
                    Dict.empty
        in
        Model { details | comments = Received requested (), files = files }

    else
        model


{-| A thread write is newer than any read started before its response.
-}
wroteComment : Model -> Model
wroteComment (Model details) =
    Model { details | comments = Received details.session () }


commentsFailed : Session.Id -> ApiError -> Model -> Model
commentsFailed requested error (Model details) =
    Model { details | comments = settle requested (Err error) details.comments }


indexThreads : List ReviewComment -> Dict String FileThreads
indexThreads values =
    let
        repliesByRoot =
            List.foldr
                (\comment ->
                    if comment.id == comment.rootId then
                        identity

                    else
                        Dict.update comment.rootId (Maybe.withDefault [] >> (::) comment >> Just)
                )
                Dict.empty
                values

        threadsByPath =
            values
                |> List.filter (\comment -> comment.id == comment.rootId)
                |> List.foldr
                    (\root ->
                        Dict.update root.path
                            (Maybe.withDefault [] >> (::) { root = root, replies = Dict.get root.id repliesByRoot |> Maybe.withDefault [] } >> Just)
                    )
                    Dict.empty
    in
    Dict.map (\_ threads -> List.foldr placeThread emptyThreads threads) threadsByPath


emptyThreads : FileThreads
emptyThreads =
    { left = Dict.empty, right = Dict.empty, detached = [] }


placeThread : Thread -> FileThreads -> FileThreads
placeThread thread threads =
    let
        atLine line =
            Dict.update line (Maybe.withDefault [] >> (::) thread >> Just)
    in
    case thread.root.anchor of
        OnLines lines ->
            case lines.last.side of
                Diff.OldSide ->
                    { threads | left = atLine lines.last.number threads.left }

                Diff.NewSide ->
                    { threads | right = atLine lines.last.number threads.right }

        -- Outdated and file-level threads have no line in the current diff.
        OutdatedLines _ ->
            { threads | detached = thread :: threads.detached }

        OnFile ->
            { threads | detached = thread :: threads.detached }


resolvedRoots : FileThreads -> Set Int
resolvedRoots threads =
    allThreads threads
        |> List.filter (.root >> .resolved)
        |> List.map (.root >> .id)
        |> Set.fromList


allThreads : FileThreads -> List Thread
allThreads threads =
    List.concat (Dict.values threads.left) ++ List.concat (Dict.values threads.right) ++ threads.detached


{-| Adds a newly posted comment: a root opens a thread, a reply joins its
root's thread.
-}
addComment : ReviewComment -> FileThreads -> FileThreads
addComment comment threads =
    if comment.id == comment.rootId then
        placeThread { root = comment, replies = [] } threads

    else
        let
            join thread =
                if thread.root.id == comment.rootId then
                    { thread | replies = thread.replies ++ [ comment ] }

                else
                    thread
        in
        { left = Dict.map (\_ -> List.map join) threads.left
        , right = Dict.map (\_ -> List.map join) threads.right
        , detached = List.map join threads.detached
        }


threadsAt : CommentSide -> Int -> FileState -> List Thread
threadsAt side line (FileState file) =
    Dict.get line
        (case side of
            LeftSide ->
                file.threads.left

            RightSide ->
                file.threads.right
        )
        |> Maybe.withDefault []


detachedThreads : FileState -> List Thread
detachedThreads (FileState file) =
    file.threads.detached


{-| What a submitted review posted inline. GitHub lists the threads a review
opened under it in the conversation, and a review that only replied to
threads opened elsewhere has nothing of its own to show there.
-}
type ReviewThreads
    = Opened (List ( String, Thread ))
    | RepliesOnly
    | NoThreads


reviewThreads : Int -> Model -> ReviewThreads
reviewThreads reviewId (Model details) =
    let
        posted comment =
            comment.reviewId == Just reviewId

        threads =
            Dict.toList details.files
                |> List.concatMap (\( path, FileState file ) -> List.map (Tuple.pair path) (allThreads file.threads))
    in
    case threads |> List.filter (Tuple.second >> .root >> posted) |> List.sortBy (Tuple.second >> .root >> .id) of
        [] ->
            if List.any (Tuple.second >> .replies >> List.any posted) threads then
                RepliesOnly

            else
                NoThreads

        opened ->
            Opened opened


{-| Replies inherit the root's placement, even if the original line is outdated.
-}
revealComment : Int -> Model -> Maybe ( ReviewComment, Model )
revealComment id ((Model details) as model) =
    details.files
        |> Dict.values
        |> List.concatMap (\(FileState file) -> allThreads file.threads)
        |> List.filter (containsComment id)
        |> List.head
        |> Maybe.map (\{ root } -> ( root, updateFile root.path (\file -> { file | collapsed = Set.remove root.id file.collapsed }) model ))


containsComment : Int -> Thread -> Bool
containsComment id thread =
    thread.root.id == id || List.any (.id >> (==) id) thread.replies


defaultFilter : ThreadFilter
defaultFilter =
    { status = Unresolved, participation = Everyone }


threadFilter : Model -> ThreadFilter
threadFilter (Model details) =
    details.threadFilter


setThreadFilter : ThreadFilter -> Model -> Model
setThreadFilter filter (Model details) =
    Model { details | threadFilter = filter }


{-| Keep each conversation once. A participant who replied to someone
else's thread should land on their own comment, even after resolution.
-}
matchingThreads : ThreadFilter -> Model -> List ThreadMatch
matchingThreads filter (Model details) =
    let
        matches { root } =
            case filter.status of
                AllThreads ->
                    True

                Unresolved ->
                    not root.resolved

                Resolved ->
                    root.resolved

        preview thread =
            case filter.participation of
                Everyone ->
                    Just (ThreadMatch thread thread.root)

                Mine ->
                    (thread.root :: thread.replies)
                        |> List.filter .viewerDidAuthor
                        |> List.head
                        |> Maybe.map (ThreadMatch thread)
    in
    details.files
        |> Dict.values
        |> List.concatMap (\(FileState file) -> allThreads file.threads)
        |> List.filter matches
        |> List.filterMap preview


unresolved : FileState -> List ReviewComment
unresolved (FileState file) =
    allThreads file.threads |> List.map .root |> List.filter (.resolved >> not)


type alias ResolutionRequest =
    { session : Session.Id, path : String, rootId : Int, action : Resolution }


resolution : Int -> FileState -> Remote ResolutionRequest ApiError ()
resolution id (FileState file) =
    Dict.get id file.resolutions |> Maybe.withDefault NotAsked


beginResolution : String -> Int -> Model -> Maybe ( Model, ResolutionRequest )
beginResolution path id model =
    let
        ((FileState file) as current) =
            fileState path model

        start { root } =
            let
                request =
                    ResolutionRequest (session model)
                        path
                        id
                        (if root.resolved then
                            Reopen

                         else
                            Resolve
                        )
            in
            ( updateFile path (\f -> { f | resolutions = Dict.insert id (Loading request) f.resolutions }) model, request )
    in
    case resolution id current of
        Loading _ ->
            Nothing

        _ ->
            allThreads file.threads |> List.filter (.root >> .id >> (==) id) |> List.head |> Maybe.map start


finishResolution : ResolutionRequest -> Result ApiError Bool -> Model -> Model
finishResolution request result model =
    let
        id =
            request.rootId

        change thread =
            let
                root =
                    thread.root
            in
            if root.id == id then
                { thread | root = { root | resolved = Result.withDefault root.resolved result } }

            else
                thread

        finish file =
            case result of
                Err error ->
                    { file | resolutions = Dict.insert id (Failure request error) file.resolutions }

                Ok resolved ->
                    { file
                        | resolutions = Dict.remove id file.resolutions
                        , threads = allThreads file.threads |> List.map change |> List.foldr placeThread emptyThreads
                        , collapsed =
                            (if resolved then
                                Set.insert

                             else
                                Set.remove
                            )
                                id
                                file.collapsed
                    }
    in
    if session model == request.session && resolution id (fileState request.path model) == Loading request then
        updateFile request.path finish model |> wroteComment

    else
        model


toggleThread : String -> Int -> Model -> Model
toggleThread path threadId =
    updateFile path
        (\file ->
            { file
                | collapsed =
                    if Set.member threadId file.collapsed then
                        Set.remove threadId file.collapsed

                    else
                        Set.insert threadId file.collapsed
            }
        )


isThreadCollapsed : Int -> FileState -> Bool
isThreadCollapsed threadId (FileState file) =
    Set.member threadId file.collapsed



-- REPLIES


replyDraft : Int -> FileState -> ReplyDraft
replyDraft threadId (FileState file) =
    Dict.get threadId file.replies |> Maybe.withDefault (EditingReply "" Nothing)


changeReply : String -> Int -> String -> Model -> Model
changeReply path threadId body model =
    case replyDraft threadId (fileState path model) of
        EditingReply _ _ ->
            updateFile path (\file -> { file | replies = Dict.insert threadId (EditingReply body Nothing) file.replies }) model

        SendingReply _ _ ->
            model


beginReply : String -> Int -> Model -> Maybe ( Model, ReplySubmission )
beginReply path threadId ((Model details) as model) =
    case replyDraft threadId (fileState path model) of
        EditingReply body _ ->
            if String.trim body == "" then
                Nothing

            else
                let
                    request =
                        ReplyRequest details.session path threadId
                in
                Just
                    ( updateFile path (\file -> { file | replies = Dict.insert threadId (SendingReply request body) file.replies }) model
                    , { request = request, pull = details.pull, commentId = threadId, body = body }
                    )

        SendingReply _ _ ->
            Nothing


replyLoaded : ReplyRequest -> ReviewComment -> Model -> Model
replyLoaded ((ReplyRequest _ path threadId) as request) comment model =
    case replyDraft threadId (fileState path model) of
        SendingReply active _ ->
            if active == request then
                updateFile path
                    (\file -> { file | replies = Dict.remove threadId file.replies, threads = addComment comment file.threads })
                    model
                    |> wroteComment

            else
                model

        EditingReply _ _ ->
            model


replyFailed : ReplyRequest -> ApiError -> Model -> Model
replyFailed ((ReplyRequest _ path threadId) as request) error model =
    case replyDraft threadId (fileState path model) of
        SendingReply active body ->
            if active == request then
                updateFile path (\file -> { file | replies = Dict.insert threadId (EditingReply body (Just error)) file.replies }) model

            else
                model

        EditingReply _ _ ->
            model



-- INLINE COMMENTS


inline : FileState -> Inline
inline (FileState file) =
    file.inline


inlineAnchor : FileState -> Maybe Anchor
inlineAnchor file =
    case inline file of
        InlineClosed ->
            Nothing

        Composing anchor _ _ ->
            Just anchor

        SubmittingInline _ anchor _ ->
            Just anchor


isSubmittingInline : Model -> Bool
isSubmittingInline (Model details) =
    details.files
        |> Dict.values
        |> List.any
            (\(FileState file) ->
                case file.inline of
                    SubmittingInline _ _ _ ->
                        True

                    Composing _ _ _ ->
                        False

                    InlineClosed ->
                        False
            )


{-| Extending a selection keeps its draft. Leave drafts in other files
alone, and refuse to move a composer while a submission is in flight.
-}
openInline : Anchor -> Model -> Model
openInline anchor model =
    if isSubmittingInline model then
        model

    else
        updateFile anchor.path
            (\file ->
                case file.inline of
                    InlineClosed ->
                        { file | inline = Composing anchor "" Nothing }

                    Composing previous body _ ->
                        if previous == anchor then
                            file

                        else if String.trim body /= "" && not (Target.contains anchor.lines previous.lines.first.side previous.lines.first.number) then
                            { file | inline = Composing previous body (Just DraftInUse) }

                        else
                            { file | inline = Composing anchor body Nothing }

                    SubmittingInline _ _ _ ->
                        file
            )
            model


changeInlineBody : String -> String -> Model -> Model
changeInlineBody path body model =
    case inline (fileState path model) of
        Composing anchor _ _ ->
            updateFile path (\file -> { file | inline = Composing anchor body Nothing }) model

        SubmittingInline _ _ _ ->
            model

        InlineClosed ->
            model


cancelInline : String -> Model -> Model
cancelInline path model =
    case inline (fileState path model) of
        Composing _ _ _ ->
            updateFile path (\file -> { file | inline = InlineClosed }) model

        SubmittingInline _ _ _ ->
            model

        InlineClosed ->
            model


submitInline : String -> Model -> Maybe ( Model, InlineSubmission )
submitInline path ((Model details) as model) =
    case inline (fileState path model) of
        Composing anchor body _ ->
            if String.trim body == "" then
                Nothing

            else
                let
                    request =
                        InlineRequest details.session anchor
                in
                Just
                    ( updateFile path (\file -> { file | inline = SubmittingInline request anchor body }) model
                    , { request = request, anchor = anchor, body = body }
                    )

        SubmittingInline _ _ _ ->
            Nothing

        InlineClosed ->
            Nothing


inlineLoaded : InlineRequest -> ReviewComment -> Model -> Model
inlineLoaded ((InlineRequest _ requested) as request) comment model =
    case inline (fileState requested.path model) of
        SubmittingInline active _ _ ->
            if active == request then
                updateFile requested.path (\file -> { file | inline = InlineClosed, threads = addComment comment file.threads }) model |> wroteComment

            else
                model

        Composing _ _ _ ->
            model

        InlineClosed ->
            model


inlineFailed : InlineRequest -> ApiError -> Model -> Model
inlineFailed ((InlineRequest _ requested) as request) error model =
    case inline (fileState requested.path model) of
        SubmittingInline active anchor body ->
            if active == request then
                updateFile requested.path (\file -> { file | inline = Composing anchor body (Just (PostFailed error)) }) model

            else
                model

        Composing _ _ _ ->
            model

        InlineClosed ->
            model



-- REVIEW SUMMARY


reviewRequestAction : ReviewRequest -> ReviewAction
reviewRequestAction (ReviewRequest _ action) =
    action


reviewDraft : Model -> ReviewDraft
reviewDraft (Model details) =
    details.review


changeReviewBody : String -> Model -> Model
changeReviewBody body ((Model details) as model) =
    case details.review of
        DraftingReview _ _ ->
            Model { details | review = DraftingReview body Nothing }

        SubmittingReview _ _ ->
            model


{-| Starts a review submission. Only approvals may omit the summary, and a
review in flight is never submitted twice.
-}
beginReview : ReviewAction -> Model -> Maybe ( Model, ReviewSubmission )
beginReview action (Model details) =
    case details.review of
        DraftingReview body _ ->
            if action /= ApproveReview && String.trim body == "" then
                Nothing

            else
                let
                    request =
                        ReviewRequest details.session action
                in
                Just
                    ( Model { details | review = SubmittingReview request body }
                    , { request = request, pull = details.pull, action = action, body = body }
                    )

        SubmittingReview _ _ ->
            Nothing


reviewLoaded : ReviewRequest -> ReviewAction -> Model -> Model
reviewLoaded request accepted ((Model details) as model) =
    case details.review of
        SubmittingReview active _ ->
            if active == request then
                Model { details | review = DraftingReview "" (Just (ReviewAccepted accepted)) }

            else
                model

        DraftingReview _ _ ->
            model


reviewFailed : ReviewRequest -> ApiError -> Model -> Model
reviewFailed request error ((Model details) as model) =
    case details.review of
        SubmittingReview active body ->
            if active == request then
                Model { details | review = DraftingReview body (Just (ReviewRejected error)) }

            else
                model

        DraftingReview _ _ ->
            model
