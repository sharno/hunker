module ReviewSessionTest exposing (suite)

import Dict
import Expect exposing (Expectation)
import Hunker.ApiError as ApiError
import Hunker.Diff as Diff
import Hunker.Domain.Activity as Activity
import Hunker.Domain.FileRole as FileRole
import Hunker.Domain.Git as Git
import Hunker.Domain.Landing exposing (Access(..), Approval(..), Candidate, CandidateSource(..), Landing(..), MergeAction(..), MergeMethod(..), MergeState(..), PullStatus, Readiness(..), Requestable(..), ReviewerChange(..))
import Hunker.Domain.Navigation as Navigation
import Hunker.Domain.Review exposing (CommentAnchor(..), CommentSide(..), FileChange, FileStatus(..), ReviewAction(..), ReviewComment)
import Hunker.Domain.Settings exposing (AnalysisOptions, Feature(..), HighlightModel(..), InlineDiffMode(..), Visibility(..), Whitespace(..))
import Hunker.Domain.Source as Source
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Analysis as Analysis
import Hunker.Review.Collaboration as Collaboration exposing (Inline(..), Participation(..), ReplyDraft(..), ThreadStatus(..))
import Hunker.Review.DiffView as DiffView
import Hunker.Review.FileIndex as FileIndex
import Hunker.Review.Highlights as Highlights
import Hunker.Review.Landing as Landing
import Hunker.Review.Outline as Outline
import Hunker.Review.ReviewerRequests as ReviewerRequests exposing (Picker(..))
import Hunker.Review.Session as Session
import Hunker.Route as Route
import Hunker.SemanticMove exposing (Endpoint(..))
import Hunker.Target as Target
import Test exposing (Test, describe, test)
import Time


suite : Test
suite =
    describe "review session isolation"
        [ test "an AI highlight belongs to one model and revision and cannot replace a later result" <|
            \() ->
                withSessions <|
                    \first second ->
                        expectJust "first request" (Highlights.begin first Qwen2B NotAsked) <|
                            \request ->
                                expectJust "second request" (Highlights.begin second Qwen2B NotAsked) <|
                                    \other ->
                                        expectJust "other model" (Highlights.begin first Qwen4B NotAsked) <|
                                            \changed ->
                                                let
                                                    pending =
                                                        Loading request

                                                    report =
                                                        { sampled = 1, eligible = 2, items = [] }

                                                    loaded =
                                                        Success request report

                                                    error =
                                                        ApiError.transport "unavailable"
                                                in
                                                Expect.all
                                                    [ \_ -> Expect.equal Nothing (Highlights.begin first Qwen2B pending)
                                                    , \_ -> Expect.equal NotAsked (Highlights.settle request (Ok report) NotAsked)
                                                    , \_ -> Expect.equal pending (Highlights.settle other (Ok report) pending)
                                                    , \_ -> Expect.equal pending (Highlights.settle changed (Err error) pending)
                                                    , \_ -> Expect.equal (Failure request error) (Highlights.settle request (Err error) pending)
                                                    , \_ -> Expect.equal loaded (Highlights.settle request (Ok report) pending)
                                                    , \_ -> Expect.equal loaded (Highlights.settle request (Err error) loaded)
                                                    , \_ -> Expect.equal Nothing (Highlights.begin first Qwen2B loaded)
                                                    , \_ -> Expect.equal Nothing (Highlights.begin first Qwen2B (Failure request error))
                                                    ]
                                                    ()
        , test "a review owns the threads it opened, and one that only replied owns none" <|
            \() ->
                withSessions <|
                    \first _ ->
                        let
                            inReview id posted =
                                { posted | reviewId = Just id }

                            later =
                                inReview 5 (comment 11 "src/b.elm")

                            earlier =
                                inReview 5 (comment 3 "src/a.elm")

                            answer =
                                inReview 6 (reply 12 11 "src/b.elm")

                            model =
                                loadedCollaboration first [ later, earlier, answer ]
                        in
                        Expect.all
                            [ \_ -> Expect.equal (Collaboration.Opened [ ( "src/a.elm", { root = earlier, replies = [] } ), ( "src/b.elm", { root = later, replies = [ answer ] } ) ]) (Collaboration.reviewThreads 5 model)
                            , \_ -> Expect.equal Collaboration.RepliesOnly (Collaboration.reviewThreads 6 model)
                            , \_ -> Expect.equal Collaboration.NoThreads (Collaboration.reviewThreads 7 model)
                            ]
                            ()
        , test "outline shares a file, discards stale results and keeps a closed body closed when the response arrives" <|
            \() ->
                withSessions <|
                    \first second ->
                        let
                            symbol name =
                                { label = name
                                , name = name
                                , kind = Navigation.Function
                                , signals = []
                                , declaration = Nothing
                                , location = { path = "a.ts", side = Diff.NewSide, line = 1 }
                                }

                            a =
                                symbol "a"

                            b =
                                symbol "b"

                            ( pending, request ) =
                                Outline.toggle a (Outline.init first)

                            ( another, shared ) =
                                Outline.toggle b pending

                            ( other, _ ) =
                                Outline.toggle a (Outline.init second)

                            full =
                                { oldText = "old", newText = "new", presentation = Source.filePresentation Source.unsupported Source.unsupported }
                        in
                        expectJust "outline request" request <|
                            \started ->
                                let
                                    loaded =
                                        Outline.settle started (Ok full) (Outline.collapse another)

                                    ( reopened, repeat ) =
                                        Outline.toggle b loaded

                                    failed =
                                        Outline.settle started (Err (ApiError.transport "offline")) pending
                                in
                                Expect.all
                                    [ \_ -> Expect.equal Nothing shared
                                    , \_ -> Expect.equal NotAsked (Outline.content b pending)
                                    , \_ -> Expect.equal other (Outline.settle started (Ok full) other)
                                    , \_ -> Expect.equal NotAsked (Outline.content b loaded)
                                    , \_ -> Expect.equal Nothing repeat
                                    , \_ -> Expect.equal NotAsked (Outline.content a reopened)
                                    , \_ -> Expect.equal (Just started) (Tuple.second (Outline.toggle a failed))
                                    , \_ ->
                                        case Outline.content b reopened of
                                            Success _ _ ->
                                                Expect.pass

                                            _ ->
                                                Expect.fail "missing cached source"
                                    ]
                                    ()
        , test "viewed writes ignore late loads and other sessions, reject duplicates and roll back on failure" <|
            \() ->
                withSessions <|
                    \first second ->
                        let
                            path =
                                firstComment.path

                            initial =
                                DiffView.init first |> DiffView.restoreProgress [ ( path, Activity.Dismissed ) ]
                        in
                        expectJust "begin viewed" (DiffView.beginViewed path initial) <|
                            \( saving, viewed ) ->
                                let
                                    error =
                                        ApiError.transport "failed to save"

                                    failed =
                                        DiffView.finishViewed first path (Err error) saving
                                in
                                Expect.all
                                    [ \_ -> Expect.equal True viewed
                                    , \_ -> Expect.equal Nothing (DiffView.beginViewed path saving)
                                    , \_ -> Expect.equal saving (DiffView.restoreProgress [ ( path, Activity.Unviewed ) ] saving)
                                    , \_ -> Expect.equal saving (DiffView.finishViewed second path (Ok True) saving)
                                    , \_ -> Expect.equal True (DiffView.dismissed (DiffView.fileState path failed))
                                    , \_ -> Expect.equal [ ( path, error ) ] (DiffView.saveErrors failed)
                                    ]
                                    ()
        , test "status and participation filter whole threads, including my replies, once" <|
            \() ->
                withSessions <|
                    \session _ ->
                        let
                            myReply id =
                                let
                                    response =
                                        reply id firstComment.id firstComment.path
                                in
                                { response | viewerDidAuthor = True }

                            loaded =
                                loadedCollaboration session
                                    [ { firstComment | resolved = True, anchor = OutdatedLines (Target.single Diff.NewSide 1) }
                                    , myReply 12
                                    , myReply 13
                                    , { secondComment | viewerDidAuthor = True }
                                    , comment 33 "src/third.elm"
                                    ]

                            ids status participation =
                                Collaboration.matchingThreads { status = status, participation = participation } loaded
                                    |> List.map (.comment >> .id)
                        in
                        Expect.equal
                            [ [ 11, 22, 33 ], [ 22, 33 ], [ 11 ], [ 12, 22 ], [ 22 ], [ 12 ] ]
                            [ ids AllThreads Everyone
                            , ids Unresolved Everyone
                            , ids Resolved Everyone
                            , ids AllThreads Mine
                            , ids Unresolved Mine
                            , ids Resolved Mine
                            ]
        , test "only the active request resolves a thread and reopening reveals its replies" <|
            \() ->
                withSessions <|
                    \first second ->
                        let
                            loaded session =
                                loadedCollaboration session [ firstComment, reply 12 11 firstComment.path ]

                            toggle =
                                Collaboration.beginResolution firstComment.path firstComment.id
                        in
                        expectJust "resolve" (toggle (loaded first)) <|
                            \( sending, request ) ->
                                let
                                    done =
                                        Collaboration.finishResolution request (Ok True) sending
                                in
                                expectJust "reopen" (toggle done) <|
                                    \( opening, reopen ) ->
                                        let
                                            restored =
                                                Collaboration.finishResolution reopen (Ok False) opening
                                        in
                                        Expect.all
                                            [ \_ -> Expect.equal Nothing (toggle sending)
                                            , \_ -> Expect.equal (loaded second) (Collaboration.finishResolution request (Ok True) (loaded second))
                                            , \_ -> Expect.equal [] (Collaboration.matchingThreads Collaboration.defaultFilter done |> List.map .comment)
                                            , \_ -> Expect.equal Activity.Reopen reopen.action
                                            , \_ -> Expect.equal opening (Collaboration.finishResolution request (Ok True) opening)
                                            , \_ -> Expect.equal [ firstComment ] (Collaboration.matchingThreads Collaboration.defaultFilter restored |> List.map .comment)
                                            , \_ -> Expect.equal False (Collaboration.isThreadCollapsed 11 (Collaboration.fileState firstComment.path restored))
                                            ]
                                            ()
        , test "an old reply cannot mutate the next review" <|
            \() ->
                withSessions <|
                    \firstSession secondSession ->
                        let
                            first =
                                loadedCollaboration firstSession [ firstComment ]
                                    |> Collaboration.changeReply "src/first.elm" 11 "reply from the first review"

                            second =
                                loadedCollaboration secondSession [ secondComment ]
                        in
                        expectJust "a reply submission" (Collaboration.beginReply "src/first.elm" 11 first) <|
                            \( _, submission ) ->
                                Collaboration.replyLoaded submission.request (reply 99 11 "src/first.elm") second
                                    |> Expect.equal second
        , test "replying on one thread keeps another thread's reply in flight" <|
            \() ->
                withSessions <|
                    \firstSession secondSession ->
                        let
                            loaded =
                                loadedCollaboration firstSession [ firstComment, comment 12 "src/first.elm" ]
                                    |> Collaboration.changeReply "src/first.elm" 11 "first"
                                    |> Collaboration.changeReply "src/first.elm" 12 "second"
                        in
                        expectJust "the first reply" (Collaboration.beginReply "src/first.elm" 11 loaded) <|
                            \( sending, firstSubmission ) ->
                                expectJust "the second reply" (Collaboration.beginReply "src/first.elm" 12 sending) <|
                                    \( bothSending, _ ) ->
                                        let
                                            settled =
                                                Collaboration.replyLoaded firstSubmission.request (reply 99 11 "src/first.elm") bothSending
                                        in
                                        Expect.all
                                            [ \_ -> Expect.equal (EditingReply "" Nothing) (Collaboration.replyDraft 11 (Collaboration.fileState "src/first.elm" settled))
                                            , \_ ->
                                                case Collaboration.replyDraft 12 (Collaboration.fileState "src/first.elm" settled) of
                                                    SendingReply _ body ->
                                                        Expect.equal "second" body

                                                    EditingReply _ _ ->
                                                        Expect.fail "the second reply lost its in-flight state"
                                            , \_ ->
                                                Collaboration.threadsAt RightSide 1 (Collaboration.fileState "src/first.elm" settled)
                                                    |> List.concatMap .replies
                                                    |> List.map .id
                                                    |> Expect.equal [ 99 ]
                                            ]
                                            ()
        , test "an outdated thread is listed with the file, not on a current line" <|
            \() ->
                withSessions <|
                    \firstSession _ ->
                        let
                            outdated =
                                { firstComment | anchor = OutdatedLines (Target.single Diff.NewSide 1) }

                            file =
                                loadedCollaboration firstSession [ outdated ]
                                    |> Collaboration.fileState "src/first.elm"
                        in
                        Expect.all
                            [ \_ -> Expect.equal [] (Collaboration.threadsAt RightSide 1 file)
                            , \_ -> Expect.equal [ outdated.id ] (List.map (.root >> .id) (Collaboration.detachedThreads file))
                            ]
                            ()
        , test "a review in flight cannot be submitted twice" <|
            \() ->
                withSessions <|
                    \firstSession secondSession ->
                        let
                            drafted =
                                Collaboration.init firstSession firstPull
                                    |> Collaboration.changeReviewBody "Looks good"
                        in
                        expectJust "a review submission" (Collaboration.beginReview ApproveReview drafted) <|
                            \( submitting, _ ) ->
                                Collaboration.beginReview CommentReview submitting
                                    |> Expect.equal Nothing
        , test "only approvals may submit without a summary" <|
            \() ->
                withSessions <|
                    \firstSession secondSession ->
                        let
                            empty =
                                Collaboration.init firstSession firstPull
                        in
                        Expect.all
                            [ \_ -> Expect.equal Nothing (Collaboration.beginReview CommentReview empty)
                            , \_ -> Expect.notEqual Nothing (Collaboration.beginReview ApproveReview empty)
                            ]
                            ()
        , test "an old inline comment cannot close the next review's composer" <|
            \() ->
                withSessions <|
                    \firstSession secondSession ->
                        let
                            first =
                                Collaboration.init firstSession firstPull
                                    |> Collaboration.openInline { path = "src/first.elm", lines = Target.single Diff.NewSide 10 }
                                    |> Collaboration.changeInlineBody "src/first.elm" "comment from the first review"

                            second =
                                Collaboration.init secondSession secondPull
                                    |> Collaboration.openInline { path = "src/first.elm", lines = Target.single Diff.NewSide 20 }
                        in
                        expectJust "an inline submission" (Collaboration.submitInline "src/first.elm" first) <|
                            \( _, submission ) ->
                                Collaboration.inlineLoaded submission.request firstComment second
                                    |> Collaboration.fileState "src/first.elm"
                                    |> Collaboration.inline
                                    |> Expect.equal (Composing { path = "src/first.elm", lines = Target.single Diff.NewSide 20 } "" Nothing)
        , test "extending an inline selection retains the draft and submits both endpoints" <|
            \() ->
                withSessions <|
                    \firstSession _ ->
                        let
                            point =
                                Target.Point Diff.NewSide

                            range =
                                { path = "src/first.elm", lines = Target.Lines (point 10) (point 13) }

                            composing =
                                Collaboration.init firstSession firstPull
                                    |> Collaboration.openInline { path = range.path, lines = Target.single Diff.NewSide 10 }
                                    |> Collaboration.changeInlineBody range.path "review these"
                                    |> Collaboration.openInline range
                        in
                        expectJust "an inline submission" (Collaboration.submitInline range.path composing) <|
                            \( _, submission ) ->
                                Expect.equal ( range, "review these" ) ( submission.anchor, submission.body )
        , test "an inline comment in flight cannot be replaced by another composer" <|
            \() ->
                withSessions <|
                    \firstSession secondSession ->
                        let
                            composing =
                                Collaboration.init firstSession firstPull
                                    |> Collaboration.openInline { path = "src/first.elm", lines = Target.single Diff.NewSide 10 }
                                    |> Collaboration.changeInlineBody "src/first.elm" "keep me"
                        in
                        expectJust "an inline submission" (Collaboration.submitInline "src/first.elm" composing) <|
                            \( submitting, _ ) ->
                                submitting
                                    |> Collaboration.openInline { path = "src/second.elm", lines = Target.single Diff.OldSide 3 }
                                    |> Collaboration.fileState "src/second.elm"
                                    |> Collaboration.inline
                                    |> Expect.equal InlineClosed
        , test "an old full-file response cannot populate the next review" <|
            \() ->
                withSessions <|
                    \firstSession secondSession ->
                        expectJust "a full-file request" (DiffView.init firstSession |> DiffView.toggleFullFile "src/shared.elm" |> Tuple.second) <|
                            \request ->
                                DiffView.init secondSession
                                    |> DiffView.fileLoaded request
                                        { oldText = "old"
                                        , newText = "new"
                                        , presentation = Source.filePresentation Source.unsupported Source.unsupported
                                        }
                                    |> DiffView.fileState "src/shared.elm"
                                    |> DiffView.fileFullFile
                                    |> Expect.equal NotAsked
        , test "an old analysis cannot separate a snapshot from its prepared files" <|
            \() ->
                withSessions <|
                    \firstSession secondSession ->
                        let
                            ( _, stale ) =
                                Analysis.begin secondSession analysisOptions (Analysis.init (FileIndex.fromChanges [ changedFile ]))

                            ( inFlight, _ ) =
                                Analysis.begin firstSession analysisOptions (Analysis.init (FileIndex.fromChanges [ changedFile ]))
                        in
                        expectJust "a stale analysis identity" stale <|
                            \staleIdentity ->
                                let
                                    state =
                                        Analysis.complete staleIdentity { files = Dict.empty, navigation = Navigation.empty, moves = [] } inFlight
                                in
                                Expect.all
                                    [ \_ -> Expect.equal Analysis.AnalysisInFlight (Analysis.status state)
                                    , \_ -> Expect.equal [ "src/shared.elm" ] (Analysis.files state |> FileIndex.changes |> List.map .path)
                                    ]
                                    ()
        , test "a file UI transition preserves unrelated file state" <|
            \() ->
                withSessions <|
                    \firstSession secondSession ->
                        let
                            initial =
                                DiffView.init firstSession

                            updated =
                                DiffView.setHunkVisibility "src/first.elm" "hunk-1" Collapsed initial
                        in
                        Expect.equal (DiffView.fileState "src/second.elm" initial) (DiffView.fileState "src/second.elm" updated)
        , test "a reply draft preserves unrelated file collaboration" <|
            \() ->
                withSessions <|
                    \firstSession secondSession ->
                        let
                            initial =
                                loadedCollaboration firstSession [ firstComment, secondComment ]

                            updated =
                                Collaboration.changeReply "src/first.elm" firstComment.id "only the first file" initial
                        in
                        Expect.equal (Collaboration.fileState "src/second.elm" initial) (Collaboration.fileState "src/second.elm" updated)
        , test "semantic moves are indexed by file endpoint and line" <|
            \() ->
                withSessions <|
                    \firstSession secondSession ->
                        let
                            move =
                                { fromPath = "src/first.elm"
                                , toPath = "src/second.elm"
                                , fromLine = 4
                                , toLine = 20
                                , fromLineCount = 3
                                , toLineCount = 2
                                , preview = "view model"
                                , kind = "function_declaration"
                                , label = "view"
                                , matched = Hunker.Domain.Review.ExactMove
                                }

                            analyzed =
                                FileIndex.fromChanges [ { changedFile | path = "src/first.elm" }, { changedFile | path = "src/second.elm" } ]
                                    |> FileIndex.withAnalysis { files = Dict.empty, navigation = Navigation.empty, moves = [ move ] }

                            labelAt path endpoint line =
                                FileIndex.get path analyzed
                                    |> Maybe.andThen (FileIndex.moveAt endpoint line)
                                    |> Maybe.map .label
                        in
                        Expect.all
                            [ \_ -> Expect.equal (Just "view") (labelAt "src/first.elm" Source 6)
                            , \_ -> Expect.equal (Just "view") (labelAt "src/second.elm" Destination 21)
                            , \_ -> Expect.equal Nothing (labelAt "src/first.elm" Source 7)
                            ]
                            ()
        , test "a status check started before a landing cannot put the old state back" <|
            \() ->
                withSessions <|
                    \session _ ->
                        expectJust "a status check" (Landing.beginStatus (Landing.init session firstPull)) <|
                            \( loading, first ) ->
                                expectJust "a recheck" (Landing.beginStatus (Landing.statusLoaded first openStatus loading)) <|
                                    \( rechecking, stale ) ->
                                        expectJust "a landing" (Landing.beginLanding (MergeWith Squash) rechecking) <|
                                            \( sending, submission ) ->
                                                case
                                                    Landing.landed submission.request (withMerge Merged) sending
                                                        |> Landing.statusLoaded stale openStatus
                                                        |> Landing.status
                                                of
                                                    Success _ status ->
                                                        Expect.equal Merged status.merge

                                                    _ ->
                                                        Expect.fail "expected the landed status"
        , test "a landing is pinned to the reviewed head and refuses a second one" <|
            \() ->
                withSessions <|
                    \session _ ->
                        expectJust "a landing" (Landing.beginLanding AddToQueue (Landing.init session firstPull)) <|
                            \( sending, submission ) ->
                                Expect.all
                                    [ \_ -> Expect.equal (Session.headOid session) submission.headOid
                                    , \_ -> Expect.equal Nothing (Landing.beginLanding RemoveFromQueue sending)
                                    , \_ -> Expect.equal Nothing (Landing.beginStatus sending)
                                    ]
                                    ()
        , test "a refused landing keeps the status and reports the refusal" <|
            \() ->
                withSessions <|
                    \session _ ->
                        expectJust "a status check" (Landing.beginStatus (Landing.init session firstPull)) <|
                            \( loading, first ) ->
                                expectJust "a landing" (Landing.beginLanding (MergeWith Squash) (Landing.statusLoaded first openStatus loading)) <|
                                    \( sending, submission ) ->
                                        let
                                            refused =
                                                Landing.landingFailed submission.request (ApiError.transport "Head moved") sending
                                        in
                                        case ( Landing.landingAction refused, Landing.status refused ) of
                                            ( Landing.Idle (Just error), Success _ status ) ->
                                                Expect.equal ( "Head moved", openStatus ) ( ApiError.message error, status )

                                            _ ->
                                                Expect.fail "expected the refusal beside the loaded status"
        , test "only the latest paused search reaches GitHub and settles the picker" <|
            \() ->
                withSessions <|
                    \session _ ->
                        expectJust "an opened picker" (ReviewerRequests.open (ReviewerRequests.init session)) <|
                            \( opened, first ) ->
                                let
                                    listed =
                                        ReviewerRequests.searchLoaded first [ grace ] opened
                                in
                                case ReviewerRequests.search "l" listed of
                                    ( typing, stale ) ->
                                        case ReviewerRequests.search "li" typing of
                                            ( typed, latest ) ->
                                                Expect.all
                                                    [ \_ -> Expect.equal Nothing (ReviewerRequests.open opened |> Maybe.map Tuple.second)
                                                    , \_ -> Expect.equal Nothing (ReviewerRequests.searchDue stale typed |> Maybe.map Tuple.second)
                                                    , \_ -> Expect.equal (Just "li") (ReviewerRequests.searchDue latest typed |> Maybe.map Tuple.second)
                                                    , \_ ->
                                                        -- Earlier results stay on screen while the search runs.
                                                        case ReviewerRequests.searchDue latest typed |> Maybe.map (Tuple.first >> ReviewerRequests.picker) of
                                                            Just (Shown "li" (Success _ [ found ])) ->
                                                                Expect.equal grace found

                                                            _ ->
                                                                Expect.fail "expected the earlier results while searching"
                                                    , \_ ->
                                                        case
                                                            typed
                                                                |> ReviewerRequests.searchLoaded latest [ linus ]
                                                                |> ReviewerRequests.searchLoaded stale [ grace ]
                                                                |> ReviewerRequests.picker
                                                        of
                                                            Shown "li" (Success _ [ found ]) ->
                                                                Expect.equal linus found

                                                            _ ->
                                                                Expect.fail "expected the latest results"
                                                    , \_ ->
                                                        typed
                                                            |> ReviewerRequests.close
                                                            |> ReviewerRequests.searchLoaded latest [ linus ]
                                                            |> ReviewerRequests.picker
                                                            |> Expect.equal Hidden
                                                    , \_ ->
                                                        -- Typing can beat the popover's toggle event.
                                                        ReviewerRequests.close typed
                                                            |> ReviewerRequests.search "x"
                                                            |> Tuple.first
                                                            |> ReviewerRequests.picker
                                                            |> Expect.equal (Shown "x" NotAsked)
                                                    ]
                                                    ()
        , test "one reviewer change is in flight and a refusal names it" <|
            \() ->
                withSessions <|
                    \session _ ->
                        let
                            request =
                                RequestReview (User "grace")
                        in
                        expectJust "a change" (ReviewerRequests.beginChange request (ReviewerRequests.init session)) <|
                            \( sending, active ) ->
                                Expect.all
                                    [ \_ -> Expect.equal Nothing (ReviewerRequests.beginChange (WithdrawRequest (Team "acme/web")) sending |> Maybe.map Tuple.second)
                                    , \_ ->
                                        ReviewerRequests.changed active sending
                                            |> Maybe.map ReviewerRequests.change
                                            |> Expect.equal (Just (ReviewerRequests.Idle Nothing))
                                    , \_ ->
                                        ReviewerRequests.changed active (ReviewerRequests.init session)
                                            |> Maybe.map ReviewerRequests.change
                                            |> Expect.equal Nothing
                                    , \_ ->
                                        case ReviewerRequests.change (ReviewerRequests.changeFailed active (ApiError.transport "No access") sending) of
                                            ReviewerRequests.Idle (Just ( failed, error )) ->
                                                Expect.equal ( request, "No access" ) ( failed, ApiError.message error )

                                            _ ->
                                                Expect.fail "expected the refused change"
                                    ]
                                    ()
        , test "a status another action answers with retires older checks" <|
            \() ->
                withSessions <|
                    \session _ ->
                        expectJust "a status check" (Landing.beginStatus (Landing.init session firstPull)) <|
                            \( loading, stale ) ->
                                case
                                    Landing.replaceStatus (withMerge Merged) loading
                                        |> Landing.statusLoaded stale openStatus
                                        |> Landing.status
                                of
                                    Success _ status ->
                                        Expect.equal Merged status.merge

                                    _ ->
                                        Expect.fail "expected the replaced status"
        ]


grace : Candidate
grace =
    { reviewer = User "grace", title = Just "Grace Hopper", source = Suggested }


linus : Candidate
linus =
    { reviewer = User "linus", title = Nothing, source = Match }


expectJust : String -> Maybe a -> (a -> Expectation) -> Expectation
expectJust description maybe expectation =
    case maybe of
        Just value ->
            expectation value

        Nothing ->
            Expect.fail ("expected " ++ description)


loadedCollaboration : Session.Id -> List ReviewComment -> Collaboration.Model
loadedCollaboration session comments =
    case Collaboration.beginComments (Collaboration.init session firstPull) of
        Just ( loading, requested ) ->
            Collaboration.commentsLoaded requested comments loading

        Nothing ->
            Collaboration.init session firstPull


analysisOptions : AnalysisOptions
analysisOptions =
    { whitespace = IgnoreWhitespace, semantic = Enabled, testHunks = Enabled, importHunks = Enabled, formatting = Enabled, moveHunks = Enabled, syntax = Enabled, inlineDiff = Token }


{-| Runs a test with two sessions on different pull requests and heads.
-}
withSessions : (Session.Id -> Session.Id -> Expectation) -> Expectation
withSessions test =
    case ( Git.oidFromString (String.repeat 40 "1"), Git.oidFromString (String.repeat 40 "2") ) of
        ( Just firstHead, Just secondHead ) ->
            test (Session.create (Route.pullRequestUrl firstPull) secondHead firstHead) (Session.create (Route.pullRequestUrl secondPull) firstHead secondHead)

        _ ->
            Expect.fail "fixture OIDs should be valid"


firstPull : Route.PullRequestRef
firstPull =
    { repository = Git.repositoryId "example" "one", number = 1 }


secondPull : Route.PullRequestRef
secondPull =
    { repository = Git.repositoryId "example" "two", number = 2 }


firstComment : ReviewComment
firstComment =
    comment 11 "src/first.elm"


secondComment : ReviewComment
secondComment =
    comment 22 "src/second.elm"


comment : Int -> String -> ReviewComment
comment id path =
    reply id id path


reply : Int -> Int -> String -> ReviewComment
reply id rootId path =
    { id = id
    , rootId = rootId
    , reviewId = Nothing
    , path = path
    , diffHunk = Nothing
    , bodyText = "comment"
    , bodyHtml = "<p>comment</p>"
    , author = "reviewer"
    , avatarUrl = Nothing
    , htmlUrl = ""
    , createdAt = Time.millisToPosix 0
    , anchor = OnLines (Target.single Diff.NewSide 1)
    , resolved = False
    , viewerDidAuthor = False
    }


changedFile : FileChange
changedFile =
    { path = "src/shared.elm"
    , diffAnchor = "diff-test"
    , status = FileModified
    , additions = 1
    , deletions = 1
    , patch = "@@ -1 +1 @@\n-old\n+new"
    , role = FileRole.Source
    }


openStatus : PullStatus
openStatus =
    withMerge (Open Ready (MergeNow { default = Squash, others = [ Rebase ] }))


withMerge : MergeState -> PullStatus
withMerge merge =
    { merge = merge
    , access = Write
    , reviewers = []
    , approval = ApprovalAllowed
    , stack = { trunk = "main", pulls = [] }
    }
