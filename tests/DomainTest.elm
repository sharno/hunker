module DomainTest exposing (suite)

import Dict
import Expect
import Hunker.Diff as Diff exposing (DiffLine(..), Kind(..))
import Hunker.Domain.Activity as Activity
import Hunker.Domain.Definition as Definition
import Hunker.Domain.FileRole as FileRole
import Hunker.Domain.Git as Git
import Hunker.Domain.Landing as Landing exposing (Access(..), Approval(..), ApprovalBlock(..), Blocker(..), CandidateSource(..), Landing(..), MergeMethod(..), MergeState(..), Readiness(..), Requestable(..), ReviewerChange(..), ReviewerName(..), ReviewerState(..))
import Hunker.Domain.Repository as Repository exposing (PullRequestState(..), SearchMode(..))
import Hunker.Domain.Review as Review exposing (MovedBlock)
import Hunker.Domain.ReviewRequests as Requests
import Hunker.Domain.Settings as Settings
import Hunker.Domain.Signal as Signal
import Hunker.Domain.Source as Source
import Hunker.FileTree as FileTree exposing (Tree(..))
import Hunker.Generated.ContractFixtures as ContractFixtures
import Hunker.GitHub as GitHub
import Hunker.Remote as Remote
import Hunker.Review.View.DiffPanel as DiffPanel
import Hunker.Review.View.Signals as Signals
import Hunker.Route as Route exposing (PullView(..), RepositoryView(..), Route(..), Search(..))
import Hunker.SemanticMove as SemanticMove exposing (Endpoint(..))
import Hunker.Target as Target
import Json.Decode as Decode
import Json.Encode as Encode
import Set
import Test exposing (Test, describe, test)
import Time
import Url


suite : Test
suite =
    describe "Hunker Elm domain"
        [ describe "GitHub-shaped routes"
            [ test "the global review requests URL is not a repository" <|
                \() ->
                    Route.fromGithubString "https://github.com/pulls/review-requested"
                        |> Expect.equal (Ok (ReviewRequests Requests.All))
            , test "conversation and files share one PR revision" <|
                \() ->
                    let
                        repository =
                            Git.repositoryId "example" "hunker"

                        description =
                            { repository = repository, target = Nothing, subject = Route.PullRequest 42 (PullConversation Nothing) }

                        files =
                            Route.selectFile "src/main.rs" description
                    in
                    Expect.all
                        [ \_ -> Expect.equal (Review description) (routeFrom ("http://localhost:8787" ++ Route.toPath (Review description)))
                        , \_ -> Expect.equal True (Route.sameDiff description files)
                        , \_ -> Expect.equal False (Route.sameScreen (Review description) (Review files))
                        , \_ -> Expect.equal Nothing (Route.selectedPath description)
                        ]
                        ()
            , test "preserves GitHub review targets through paste and canonical paths" <|
                \() ->
                    let
                        hash =
                            "diff-" ++ String.repeat 64 "a"

                        canonical url =
                            Route.fromGithubString ("https://github.com/acme/demo/" ++ url) |> Result.map Route.toPath

                        cases =
                            [ ( "pull/7#discussion_r4902107544", "pull/7/files#discussion_r4902107544" )
                            , ( "pull/7/changes#r4902107544", "pull/7/files#discussion_r4902107544" )
                            , ( "pull/7#issuecomment-5000001234", "pull/7/conversation#issuecomment-5000001234" )
                            , ( "pull/7#pullrequestreview-321", "pull/7/conversation#pullrequestreview-321" )
                            , ( "pull/7#issue-928", "pull/7/conversation" )
                            , ( "pull/7/changes#" ++ hash, "pull/7/files#" ++ hash )
                            , ( "pull/7/commits/abc#" ++ hash ++ "L5", "pull/7/commits/abc#" ++ hash ++ "L5" )
                            , ( "commit/abc#" ++ hash ++ "L5-R10", "commit/abc#" ++ hash ++ "L5-R10" )
                            , ( "compare/main...feature/foo#" ++ hash ++ "R8-R9", "compare/main...feature%2Ffoo#" ++ hash ++ "R8-R9" )
                            , ( "pull/7#r-5", "pull/7/files" )
                            , ( "pull/7#diff-invalidR20", "pull/7/files" )
                            ]
                    in
                    Expect.equal (List.map (Tuple.second >> (++) "/acme/demo/" >> Ok) cases) (List.map (Tuple.first >> canonical) cases)
            , test "outbound GitHub links open the view without a file, line or comment" <|
                \() ->
                    let
                        anchor =
                            "#diff-" ++ String.repeat 64 "a" ++ "L5-R10"

                        cases =
                            [ ( "/pull/7/description", "/pull/7" )
                            , ( "/pull/7/conversation#issuecomment-42", "/pull/7" )
                            , ( "/pull/7/commits", "/pull/7/commits" )
                            , ( "/pull/7/commits/abc?file=a" ++ anchor, "/pull/7/commits/abc" )
                            , ( "/pull/7/files/a#discussion_r27", "/pull/7/changes" )
                            , ( "/pull/7/files/a" ++ anchor, "/pull/7/changes" )
                            , ( "/commit/abc?file=a" ++ anchor, "/commit/abc" )
                            , ( "/compare/main...dev?file=a" ++ anchor, "/compare/main...dev" )
                            , ( "/blob/main/a%20b.rs?q=x#L1-L3", "/blob/main/a%20b.rs#L1-L3" )
                            , ( "/pulls?state=closed", "/pulls?q=is%3Apr%20is%3Aclosed" )
                            ]

                        destination path =
                            routeFrom ("http://localhost:5173/acme/demo" ++ path) |> GitHub.url
                    in
                    Expect.equal (List.map (Tuple.second >> (++) "https://github.com/acme/demo" >> Just) cases) (List.map (Tuple.first >> destination) cases)
            , test "round trips a selected PR file" <|
                \() ->
                    routeFrom "http://localhost:8787/oven-sh/bun/pull/36745/files/src/cli.ts"
                        |> Expect.equal
                            (Review
                                { repository = Git.repositoryId "oven-sh" "bun"
                                , target = Nothing
                                , subject = Route.PullRequest 36745 (PullFiles (Route.DiffFiles (Just "src/cli.ts")))
                                }
                            )
            , test "reads GitHub's changes tab as the files view" <|
                \() ->
                    routeFrom "http://localhost:8787/oven-sh/bun/pull/36745/changes"
                        |> Expect.equal
                            (Review
                                { repository = Git.repositoryId "oven-sh" "bun"
                                , target = Nothing
                                , subject = Route.PullRequest 36745 (PullFiles (Route.DiffFiles Nothing))
                                }
                            )
            , test "represents repository commits and branch paths without UI state" <|
                \() ->
                    Route.toPath (Repository { repository = Git.repositoryId "sharno" "hunker", view = CommitsView (Just "feature/elm") })
                        |> Expect.equal "/sharno/hunker/commits/feature/elm"
            , test "round trips a repository search with its mode" <|
                \() ->
                    let
                        route =
                            Repository
                                { repository = Git.repositoryId "sharno" "hunker"
                                , view = FilesView { ref = Just "main", file = Nothing, search = Search "fn main" RegexSearch }
                                }
                    in
                    Expect.equal route (routeFrom ("http://localhost:8787" ++ Route.toPath route))
            , test "round trips a file line as GitHub's #L fragment" <|
                \() ->
                    let
                        route =
                            Repository
                                { repository = Git.repositoryId "acme" "demo"
                                , view = FilesView { ref = Just "main", file = Just { path = "src/a.rs", line = Just { first = 42, last = 50 } }, search = Search "needle" LiteralSearch }
                                }
                    in
                    Expect.all
                        [ \_ -> Expect.equal "/acme/demo/blob/main/src/a.rs?q=needle#L42-L50" (Route.toPath route)
                        , \_ -> Expect.equal route (routeFrom ("http://localhost:8787" ++ Route.toPath route))
                        , \_ -> Expect.equal (Ok route) (Route.fromGithubString "https://github.com/acme/demo/blob/main/src/a.rs?q=needle#L42-L50")
                        ]
                        ()
            , test "round trips a selected commit file through the canonical query" <|
                \() ->
                    let
                        route =
                            Review { repository = Git.repositoryId "sharno" "hunker", target = Nothing, subject = Route.Commit "6b0dfa8" (Route.DiffFiles (Just "elm/src/Hunker/Page/Review.elm")) }

                        path =
                            Route.toPath route
                    in
                    Expect.all
                        [ \_ -> Expect.equal "/sharno/hunker/commit/6b0dfa8?file=elm%2Fsrc%2FHunker%2FPage%2FReview.elm" path
                        , \_ -> Expect.equal route (routeFrom ("http://localhost:8787" ++ path))
                        ]
                        ()
            , test "overviews round trip, preserve the selected revision and have their own history entry" <|
                \() ->
                    let
                        check route =
                            case routeFrom ("http://localhost:8787/org/repo/" ++ route) of
                                Review location ->
                                    let
                                        diff =
                                            Route.selectFile "src/main.rs" location
                                    in
                                    Expect.all
                                        [ \_ -> Expect.equal ("/org/repo/" ++ route) (Route.toPath (Review location))
                                        , \_ -> Expect.equal Nothing (Route.selectedPath location)
                                        , \_ -> Expect.equal True (Route.sameDiff location diff)
                                        , \_ -> Expect.equal False (Route.sameScreen (Review location) (Review diff))
                                        ]
                                        ()

                                _ ->
                                    Expect.fail route
                    in
                    Expect.all
                        (List.map (\path _ -> check path) [ "pull/7/highlights", "pull/7/highlights/ai", "pull/7/outline", "pull/7/commits/abc1234?view=outline", "commit/abc1234?view=highlights", "compare/main...next?view=highlights/ai" ])
                        ()
            , test "keeps a selected file inside a pull request commit" <|
                \() ->
                    let
                        location =
                            Route.selectFile "src/a.rs"
                                { repository = Git.repositoryId "acme" "demo", target = Nothing, subject = Route.PullRequest 7 (PullCommitFiles "abc1234" (Route.DiffFiles Nothing)) }
                    in
                    Expect.all
                        [ \_ -> Expect.equal (Route.PullRequest 7 (PullCommitFiles "abc1234" (Route.DiffFiles (Just "src/a.rs")))) location.subject
                        , \_ -> Expect.equal (Review location) (routeFrom ("http://localhost:8787" ++ Route.toPath (Review location)))
                        ]
                        ()
            , test "treats a file selection as the same screen and a tab switch as a new one" <|
                \() ->
                    let
                        pull view =
                            Review { repository = Git.repositoryId "acme" "demo", target = Nothing, subject = Route.PullRequest 7 view }
                    in
                    Expect.all
                        [ \_ -> Expect.equal True (Route.sameScreen (pull (PullFiles (Route.DiffFiles (Just "a.rs")))) (pull (PullFiles (Route.DiffFiles (Just "b.rs")))))
                        , \_ -> Expect.equal False (Route.sameScreen (pull (PullFiles (Route.DiffFiles (Just "a.rs")))) (pull PullCommits))
                        , \_ -> Expect.equal False (Route.sameScreen (pull (PullCommitFiles "abc1234" (Route.DiffFiles Nothing))) (pull (PullCommitFiles "def5678" (Route.DiffFiles Nothing))))
                        , \_ -> Expect.equal False (Route.sameScreen Home Route.Settings)
                        ]
                        ()
            , test "round trips a selected compare file through the canonical query" <|
                \() ->
                    let
                        route =
                            Review { repository = Git.repositoryId "sharno" "hunker", target = Nothing, subject = Route.Compare "main...feature/elm" (Route.DiffFiles (Just "server/src/main.rs")) }
                    in
                    Expect.equal route (routeFrom ("http://localhost:8787" ++ Route.toPath route))
            , test "accepts only repository and review locations from pasted URLs" <|
                \() ->
                    Expect.all
                        [ \_ -> Expect.equal (Err Route.UnsupportedLocation) (Route.fromGithubString "https://github.com/settings")
                        , \_ -> Expect.equal (Err Route.ForeignHost) (Route.fromGithubString "https://gitlab.com/acme/demo")
                        , \_ -> Expect.equal (Err Route.UnparseableUrl) (Route.fromGithubString "not a url")
                        ]
                        ()
            ]
        , describe "diff parsing"
            [ test "aligns deletion and addition runs in split rows" <|
                \() ->
                    Diff.parsePatch "@@ -8,2 +8,2 @@\n-old name\n-old value\n+new name\n+new value"
                        |> List.concatMap (Diff.splitRows False)
                        |> List.map (\row -> ( Maybe.map .kind row.left, Maybe.map .kind row.right ))
                        |> Expect.equal
                            [ ( Just Deletion, Just Addition )
                            , ( Just Deletion, Just Addition )
                            ]
            , test "assigns immutable old and new line numbers" <|
                \() ->
                    Diff.parsePatch "@@ -3 +9 @@\n-old\n+new"
                        |> List.concatMap .lines
                        |> Expect.equal [ RemovedLine { old = 3, text = "old" }, AddedLine { new = 9, text = "new" } ]
            , test "does not render a trailing newline as a context line" <|
                \() ->
                    Diff.parsePatch "@@ -1 +1 @@\n-old\n+new\n"
                        |> List.concatMap .lines
                        |> List.length
                        |> Expect.equal 2
            , test "hides whitespace-only replacements in unified order too" <|
                \() ->
                    Diff.parsePatch "@@ -1,2 +1,2 @@\n-a  b\n-old\n+a b\n+new"
                        |> List.concatMap (Diff.splitRows True >> Diff.unifiedLines)
                        |> List.map Diff.lineText
                        |> Expect.equal [ "old", "new" ]
            , test "keeps multi-line change blocks in file order in unified view" <|
                \() ->
                    Diff.parsePatch "@@ -47,4 +47,4 @@\n ctx\n-old 48\n-old 49\n+new 48\n+new 49\n ctx"
                        |> List.concatMap (Diff.splitRows False >> Diff.unifiedLines)
                        |> List.map Diff.lineText
                        |> Expect.equal [ "ctx", "old 48", "old 49", "new 48", "new 49", "ctx" ]
            , test "anchors the footer comment on the last new-side line" <|
                \() ->
                    Expect.all
                        [ \_ -> Expect.equal (Just ( Diff.NewSide, 9 )) (Diff.lastAnchor (Diff.parsePatch "@@ -3 +9 @@\n-old\n+new"))
                        , \_ -> Expect.equal (Just ( Diff.OldSide, 4 )) (Diff.lastAnchor (Diff.parsePatch "@@ -3,2 +0,0 @@\n-gone\n-also gone"))
                        ]
                        ()
            , test "stitches zero-width insertion hunks into full-file context" <|
                \() ->
                    Diff.fullFileRows False
                        (Diff.parsePatch "@@ -2,0 +3 @@\n+inserted")
                        "alpha\nbeta\ntail"
                        "alpha\nbeta\ninserted\ntail"
                        |> List.map
                            (\row ->
                                ( Maybe.map (\line -> ( line.number, line.text, line.kind )) row.left
                                , Maybe.map (\line -> ( line.number, line.text, line.kind )) row.right
                                )
                            )
                        |> Expect.equal
                            [ ( Just ( 1, "alpha", Context ), Just ( 1, "alpha", Context ) )
                            , ( Just ( 2, "beta", Context ), Just ( 2, "beta", Context ) )
                            , ( Nothing, Just ( 3, "inserted", Addition ) )
                            , ( Just ( 3, "tail", Context ), Just ( 4, "tail", Context ) )
                            ]
            , test "renders ten thousand added lines without exhausting the stack" <|
                \() ->
                    ("@@ -0,0 +1,10000 @@\n" ++ String.join "\n" (List.repeat 10000 "+line"))
                        |> Diff.parsePatch
                        |> List.concatMap (Diff.splitRows False >> Diff.unifiedLines)
                        |> List.length
                        |> Expect.equal 10000
            ]
        , test "builds a directory-first nested file tree" <|
            \() ->
                FileTree.build .path
                    [ { path = "README.md" }
                    , { path = "src/view/app.ts" }
                    , { path = "src/index.ts" }
                    , { path = "docs/guide.md" }
                    ]
                    |> List.map treeName
                    |> Expect.equal [ "docs", "src", "README.md" ]
        , test "merges single-child folders as GitHub's changed-files tree does" <|
            \() ->
                FileTree.build .path
                    [ { path = "crates/uv/src/lib.rs" }
                    , { path = "crates/uv/src/main.rs" }
                    , { path = "docs/a/b/guide.md" }
                    , { path = "docs/readme.md" }
                    ]
                    |> FileTree.compact
                    |> List.map treeShape
                    |> Expect.equal [ "crates/uv/src(lib.rs main.rs)", "docs(a/b(guide.md) readme.md)" ]
        , test "lists tree leaves in sidebar order" <|
            \() ->
                FileTree.build .path
                    [ { path = "README.md" }
                    , { path = "src/view/app.ts" }
                    , { path = "src/index.ts" }
                    , { path = "docs/guide.md" }
                    ]
                    |> FileTree.leaves
                    |> List.map .path
                    |> Expect.equal [ "docs/guide.md", "src/view/app.ts", "src/index.ts", "README.md" ]
        , test "gives every file path a distinct DOM anchor" <|
            \() ->
                List.map DiffPanel.fileAnchor [ "a_b.ts", "a-b.ts", "a/b.ts", "a.b.ts" ]
                    |> Set.fromList
                    |> Set.size
                    |> Expect.equal 4
        , test "gives both semantic move endpoints stable identities" <|
            \() ->
                Expect.all
                    [ \_ -> Expect.notEqual (SemanticMove.anchor semanticMove Source) (SemanticMove.anchor semanticMove Destination)
                    , \_ -> Expect.equal True (SemanticMove.tone semanticMove >= 0 && SemanticMove.tone semanticMove < 3)
                    ]
                    ()
        , test "decodes Rust source annotations and derives fold visibility" <|
            \() ->
                expectDecodes Source.decoder sourcePresentationFixture <|
                    \presentation ->
                        Expect.all
                            [ \_ ->
                                Source.highlightsAt 1 presentation
                                    |> List.map (.kind >> Source.highlightClass)
                                    |> Expect.equal [ "syntax-keyword", "syntax-function" ]
                            , \_ ->
                                Source.foldAt 1 presentation
                                    |> Maybe.map (Source.foldKey "new")
                                    |> Expect.equal (Just "new::function:1:3:greet")
                            , \_ -> Expect.equal True (Source.isLineHidden ((==) "new::function:1:3:greet") "new" 2 presentation)
                            , \_ -> Expect.equal False (Source.isLineHidden ((==) "new::function:1:3:greet") "new" 1 presentation)
                            ]
                            ()
        , test "only the active definition request or a displayed candidate can navigate" <|
            \() ->
                let
                    origin =
                        Definition.Origin "src/lib.rs" Diff.NewSide 9 4

                    request =
                        Definition.Request 1 origin

                    other =
                        Definition.Request 2 origin

                    target =
                        Definition.Target "src/lib.rs" 3 "fn work() {"

                    pending =
                        Remote.Loading request

                    loaded =
                        Remote.Success request { name = "work", targets = [ target ] }

                    jump =
                        Ok (Definition.Jump target)
                in
                Expect.all
                    [ \_ -> Expect.equal (Definition.Show Remote.NotAsked) (Definition.settle request jump Remote.NotAsked)
                    , \_ -> Expect.equal (Definition.Show pending) (Definition.settle other jump pending)
                    , \_ -> Expect.equal (Definition.Open origin target) (Definition.settle request jump pending)
                    , \_ -> Expect.equal (Definition.Show loaded) (Definition.settle request (Ok (Definition.Candidates "work" [ target ])) pending)
                    , \_ -> Expect.equal (Definition.Show loaded) (Definition.choose { target | line = 4 } loaded)
                    , \_ -> Expect.equal (Definition.Open origin target) (Definition.choose target loaded)
                    ]
                    ()
        , describe "Rust-produced API contracts"
            [ test "definition links and ambiguous matches keep their source locations" <|
                \() ->
                    let
                        target =
                            Definition.Target "src/lib.rs" 12 "fn compute() {"
                    in
                    Expect.all
                        [ \_ -> expectDecodes Definition.decoder ContractFixtures.definitionJump (Expect.equal (Definition.Jump target))
                        , \_ -> expectDecodes Definition.decoder ContractFixtures.definitionCandidates (Expect.equal (Definition.Candidates "compute" [ target ]))
                        ]
                        ()
            , test "decodes a typed review document with a renamed file" <|
                \() ->
                    expectDecodes Review.reviewDecoder ContractFixtures.reviewDocument <|
                        \document ->
                            Expect.all
                                [ \_ -> Expect.equal [ Review.FileModified, Review.FileRenamed "src/old.rs" ] (List.map .status document.files)
                                , \_ -> Expect.equal (Just "<h2>Summary</h2><p>Verify <strong>typed</strong> fixtures.</p>") document.descriptionHtml
                                , \_ -> Expect.equal (String.repeat 40 "2") (Git.oidToString document.revision.headOid)
                                , \_ -> Expect.equal (Review.LocalSource "/Users/example/src/hunker") document.source
                                ]
                                ()
            , test "decodes a typed GitHub pull-request page" <|
                \() ->
                    expectDecodes Repository.pullRequestsDecoder ContractFixtures.repositoryPulls <|
                        \page ->
                            Expect.all
                                [ \_ -> Expect.equal OpenPulls page.state
                                , \_ -> Expect.equal [ Repository.DraftPull, Repository.MergedPull ] (List.map .status page.pullRequests)
                                , \_ -> Expect.equal [ Just "https://avatars.example/agent", Nothing ] (List.map .avatarUrl page.pullRequests)
                                ]
                                ()
            , test "decodes typed local source-control state" <|
                \() ->
                    expectDecodes Repository.sourceControlDecoder ContractFixtures.sourceControl <|
                        \status ->
                            case status.checkout of
                                Repository.TrackingBranch checkout ->
                                    Expect.all
                                        [ \_ -> Expect.equal "main" (Git.branchToString checkout.name)
                                        , \_ -> Expect.equal 2 checkout.behind
                                        , \_ -> Expect.equal [ Repository.LocalAndRemoteBranch, Repository.RemoteBranch ] (List.map .presence status.branches)
                                        , \_ -> Expect.equal (Repository.RemoteUnavailable 1786363200000 "Could not resolve host") status.remote
                                        ]
                                        ()

                                _ ->
                                    Expect.fail "Expected the Rust fixture to remain a tracking branch"
            , test "orders comment ranges by patch position, maps context to RIGHT, and rejects gaps" <|
                \() ->
                    let
                        hunks =
                            Diff.parsePatch "@@ -12,3 +4,3 @@\n common\n-old\n-removed\n+new\n+added\n@@ -30 +22 @@\n-later\n+last"

                        left =
                            Target.Point Diff.OldSide

                        right =
                            Target.Point Diff.NewSide

                        range first last =
                            Target.commentRange hunks (Target.Lines first last)
                    in
                    Expect.all
                        [ \_ -> Expect.equal (Just (Target.Lines (left 13) (left 14))) (range (left 14) (left 13))
                        , \_ -> Expect.equal (Just (Target.Lines (left 14) (right 5))) (range (right 5) (left 14))
                        , \_ -> Expect.equal (Just (Target.Lines (right 4) (right 6))) (range (left 12) (right 6))
                        , \_ -> Expect.equal Nothing (range (right 4) (right 22))
                        , \_ -> Expect.equal Nothing (range (right 7) (right 8))
                        ]
                        ()
            , test "decodes typed GitHub review comments" <|
                \() ->
                    expectDecodes Review.commentsDecoder ContractFixtures.reviewComments <|
                        \comments ->
                            Expect.equal
                                [ ( 7, Review.OnLines (Target.single Diff.NewSide 12), True )
                                , ( 8, Review.OutdatedLines (Target.single Diff.OldSide 3), False )
                                , ( 9, Review.OnFile, False )
                                , ( 10, Review.OnLines (Target.Lines (Target.Point Diff.OldSide 5) (Target.Point Diff.NewSide 7)), False )
                                , ( 11, Review.OutdatedLines (Target.Lines (Target.Point Diff.OldSide 8) (Target.Point Diff.OldSide 10)), True )
                                ]
                                (List.map (\comment -> ( comment.id, comment.anchor, comment.resolved )) comments)
            , test "decodes a stale local revision" <|
                \() ->
                    expectDecodes Review.revisionDecoder ContractFixtures.revisionBehind <|
                        \revision ->
                            case revision of
                                Review.LocalRevision { head } ->
                                    case head of
                                        Review.HeadBehind latest ->
                                            Expect.equal (String.repeat 40 "3") (Git.oidToString latest)

                                        Review.HeadCurrent ->
                                            Expect.fail "Expected a newer head"

                                Review.GitHubRevision ->
                                    Expect.fail "Expected a local revision"
            , test "review request filters match repository, PR number, title and author" <|
                \() ->
                    expectDecodes Requests.decoder ContractFixtures.reviewRequests <|
                        \inbox ->
                            [ " Example/ ", "#42", "greeting", "@Agent", "unrelated" ]
                                |> List.map (\query -> Requests.filter { query = query, team = Nothing } inbox.pullRequests |> List.map .number)
                                |> Expect.equal [ [ 42 ], [ 42 ], [ 42 ], [ 42 ], [] ]
            , test "decodes a mergeable pull request and its stack" <|
                \() ->
                    expectDecodes Landing.pullStatusDecoder ContractFixtures.pullStatus <|
                        \status ->
                            Expect.equal
                                ( Open Ready (MergeNow { default = Squash, others = [ Rebase ] }), "main", [ 41, 42, 43 ] )
                                ( status.merge, status.stack.trunk, List.map .number status.stack.pulls )
            , test "decodes queued, auto-merge, and waiting pull requests" <|
                \() ->
                    Expect.all
                        [ \_ -> expectDecodes Landing.pullStatusDecoder ContractFixtures.pullStatusQueued (.merge >> Expect.equal (Queued (Just 2)))
                        , \_ -> expectDecodes Landing.pullStatusDecoder ContractFixtures.pullStatusAutoMerge (.merge >> Expect.equal (AutoMergeEnabled (Just Squash)))
                        , \_ -> expectDecodes Landing.pullStatusDecoder ContractFixtures.pullStatusWaiting (.merge >> Expect.equal (Open (Blocked [ ReviewRequired, ChecksFailing ]) EnqueueWhenReady))
                        , \_ -> expectDecodes Landing.pullStatusDecoder ContractFixtures.pullStatusHeldByRule (.merge >> Expect.equal (Open (Blocked [ BranchRule ]) Unavailable))
                        , \_ -> expectDecodes Landing.pullStatusDecoder ContractFixtures.pullStatusMerged (.merge >> Expect.equal Merged)
                        , \_ -> expectDecodes Landing.pullStatusDecoder ContractFixtures.pullStatusClosed (.merge >> Expect.equal Closed)
                        ]
                        ()
            , test "decodes reviewers, access and whether the viewer can approve" <|
                \() ->
                    Expect.all
                        [ \_ ->
                            expectDecodes Landing.pullStatusDecoder ContractFixtures.pullStatus <|
                                \status ->
                                    Expect.equal
                                        ( Write
                                        , ApprovalAllowed
                                        , [ ( Requestable (User "ada"), Approved ), ( Requestable (User "grace"), RequestedChanges ), ( Requestable (User "linus"), Commented ), ( Bot "review-bot", Commented ), ( Requestable (Team "acme/platform"), Requested ), ( Requestable (User "ken"), Dismissed ) ]
                                        )
                                        ( status.access, status.approval, List.map (\reviewer -> ( reviewer.name, reviewer.state )) status.reviewers )
                        , \_ ->
                            expectDecodes Landing.pullStatusDecoder ContractFixtures.pullStatusReadOnly <|
                                \status ->
                                    Expect.equal
                                        ( ReadOnly, ApprovalUnavailable OwnPullRequest, Open (Blocked [ ChangesRequested, ChecksPending ]) Unavailable )
                                        ( status.access, status.approval, status.merge )
                        , \_ -> expectDecodes Landing.pullStatusDecoder ContractFixtures.pullStatusWaiting (.approval >> Expect.equal (ApprovalUnavailable AlreadyApproved))
                        , \_ -> expectDecodes Landing.pullStatusDecoder ContractFixtures.pullStatusQueued (.approval >> Expect.equal (ApprovalUnavailable InMergeQueue))
                        , \_ -> expectDecodes Landing.pullStatusDecoder ContractFixtures.pullStatusMerged (.approval >> Expect.equal (ApprovalUnavailable AlreadyMerged))
                        , \_ -> expectDecodes Landing.pullStatusDecoder ContractFixtures.pullStatusClosed (.approval >> Expect.equal (ApprovalUnavailable AlreadyClosed))
                        ]
                        ()
            , test "decodes reviewer candidates and encodes reviewer changes" <|
                \() ->
                    Expect.all
                        [ \_ ->
                            expectDecodes Landing.candidatesDecoder ContractFixtures.reviewerCandidates <|
                                List.map (\candidate -> ( candidate.reviewer, candidate.title, candidate.source ))
                                    >> Expect.equal
                                        [ ( User "grace", Just "Grace Hopper", Suggested )
                                        , ( User "linus", Nothing, Match )
                                        , ( Team "acme/web", Just "Web Team", YourTeam )
                                        ]
                        , \_ ->
                            Landing.encodeReviewerChange (WithdrawRequest (Team "acme/web"))
                                |> Encode.encode 0
                                |> Expect.equal """{"_tag":"Withdraw","reviewer":{"_tag":"Team","slug":"acme/web"}}"""
                        , \_ ->
                            Landing.encodeReviewerChange (RequestReview (User "grace"))
                                |> Encode.encode 0
                                |> Expect.equal """{"_tag":"Request","reviewer":{"_tag":"User","login":"grace"}}"""
                        ]
                        ()
            , test "decodes pull request commits with optional author details" <|
                \() ->
                    expectDecodes Review.commitsDecoder ContractFixtures.pullCommits <|
                        \commits ->
                            Expect.equal [ ( Nothing, Just (Time.millisToPosix 1786363200000) ) ] (List.map (\commit -> ( commit.avatarUrl, commit.authoredAt )) commits)
            , test "decodes repository commit history" <|
                \() ->
                    expectDecodes Repository.commitsDecoder ContractFixtures.repositoryCommits <|
                        \commits ->
                            Expect.all
                                [ \_ -> Expect.equal Repository.ShallowHistory commits.history
                                , \_ -> Expect.equal [ "Keep history typed" ] (List.map .subject commits.commits)
                                ]
                                ()
            , test "decodes GitHub progress, timeline, checks and mutation responses" <|
                \() ->
                    Expect.all
                        [ \_ ->
                            expectDecodes Activity.decoder ContractFixtures.activity <|
                                \activity ->
                                    Expect.equal ( [ Activity.Viewed, Activity.Dismissed, Activity.Unviewed ], 4, 1 )
                                        ( List.map Tuple.second activity.files, List.length activity.events, List.length activity.checks )
                        , \_ -> expectDecodes Activity.viewedDecoder ContractFixtures.viewResult (Expect.equal True)
                        , \_ -> expectDecodes Activity.resolvedDecoder ContractFixtures.threadStatus (Expect.equal True)
                        ]
                        ()
            , test "decodes an analysis snapshot" <|
                \() ->
                    expectDecodes Review.analysisSnapshotDecoder ContractFixtures.analysisSnapshot <|
                        \snapshot ->
                            Expect.all
                                [ \_ -> Expect.equal [ "run" ] (List.map .name snapshot.navigation.symbols)
                                , \_ -> Expect.equal [ ( Just "version: 1", "version: 2", 7 ) ] (List.map (\edit -> ( edit.before, edit.after, edit.location.line )) snapshot.navigation.edits)
                                , \_ -> Expect.equal [ [ Signal.SignatureChanged ] ] (List.map .signals snapshot.navigation.symbols)
                                , \_ ->
                                    case Dict.get "src/main.rs" snapshot.files |> Maybe.map .hunks of
                                        Just (Review.FeatureComplete notes) ->
                                            Expect.equal
                                                [ [ Signal.Added Signal.Unsafe 1
                                                  , Signal.Added Signal.Panic 1
                                                  , Signal.Added Signal.Unwrap 2
                                                  , Signal.Added Signal.NonNull 1
                                                  , Signal.Removed Signal.Catch 1
                                                  , Signal.Added Signal.Lock 1
                                                  , Signal.VisibilityChanged { from = Signal.Public, to = Signal.Restricted }
                                                  , Signal.VisibilityChanged { from = Signal.Restricted, to = Signal.Private }
                                                  , Signal.SignatureChanged
                                                  ]
                                                ]
                                                (List.concatMap (.functions >> List.map .signals) notes)

                                        _ ->
                                            Expect.fail "Expected completed hunk notes"
                                , \_ ->
                                    Expect.equal
                                        [ "unsafe +1", "catch −1", "signature", "catch +1", "unwrap −1" ]
                                        (Signals.ordered
                                            [ ( "f", Signal.SignatureChanged )
                                            , ( "f", Signal.Added Signal.Unsafe 1 )
                                            , ( "f", Signal.Added Signal.Catch 1 )
                                            , ( "f", Signal.Removed Signal.Catch 1 )
                                            , ( "f", Signal.Removed Signal.Unwrap 1 )
                                            ]
                                            |> List.map (Tuple.second >> Signals.label)
                                        )
                                , \_ -> Expect.equal (Just 4) (Dict.get "run" snapshot.navigation.references |> Maybe.map List.length)
                                , \_ -> Expect.equal [ 1 ] (List.map (.exceptions >> List.length) snapshot.navigation.groups)
                                , \_ -> Expect.equal [ "moved", "run" ] (List.map .label snapshot.moves)
                                , \_ ->
                                    case Dict.get "src/main.rs" snapshot.files |> Maybe.map .wordDiff of
                                        Just (Review.FeatureComplete changes) ->
                                            Expect.equal [ 1 ] (List.map .line changes.old)

                                        _ ->
                                            Expect.fail "Expected a completed word diff"
                                , \_ ->
                                    case Dict.get "src/main.rs" snapshot.files |> Maybe.map .hunks of
                                        Just (Review.FeatureComplete notes) ->
                                            Expect.equal
                                                [ ( 1, Review.ImportHunk { added = 2, removed = 1 } )
                                                , ( 20, Review.TestHunk )
                                                , ( 30, Review.FormattingHunk )
                                                , ( 35, Review.CodeHunk )
                                                , ( 40, Review.MovedHunk "src/a.rs" )
                                                ]
                                                (List.map (\note -> ( note.oldStart, note.kind )) notes)

                                        _ ->
                                            Expect.fail "Expected completed hunk notes"
                                , \_ ->
                                    case Dict.get "Cargo.lock" snapshot.files |> Maybe.map .dependencies of
                                        Just (Review.FeatureComplete changes) ->
                                            Expect.equal
                                                [ Review.DependencyUpdated "serde" { from = [ "1.0.200" ], to = [ "1.0.210" ] }
                                                , Review.DependencyAdded "tokio-util" [ "0.7.0" ]
                                                , Review.DependencyRemoved "old" [ "0.1.0" ]
                                                ]
                                                changes

                                        _ ->
                                            Expect.fail "Expected completed dependency changes"
                                ]
                                ()
            , test "decodes file roles on review files" <|
                \() ->
                    expectDecodes Review.reviewDecoder ContractFixtures.reviewDocument <|
                        \document -> Expect.equal [ FileRole.Source, FileRole.Test ] (List.map .role document.files)
            , test "decodes default collapsed roles and edits them in table order" <|
                \() ->
                    expectDecodes Settings.documentDecoder ContractFixtures.settingsDocument <|
                        \document ->
                            let
                                settings =
                                    document.settings

                                docsCollapsed =
                                    Settings.apply (Settings.SetRoleVisibility FileRole.Docs Settings.Collapsed) settings

                                testsExpanded =
                                    Settings.apply (Settings.SetRoleVisibility FileRole.Test Settings.Expanded) docsCollapsed
                            in
                            Expect.all
                                [ \_ -> Expect.equal [ FileRole.Test, FileRole.Fixture, FileRole.Snapshot, FileRole.Lockfile, FileRole.Generated, FileRole.Vendored ] settings.collapsedRoles
                                , \_ -> Expect.equal Settings.Expanded (Settings.roleVisibility settings FileRole.Source)
                                , \_ -> Expect.equal [ FileRole.Fixture, FileRole.Snapshot, FileRole.Lockfile, FileRole.Generated, FileRole.Vendored, FileRole.Docs ] testsExpanded.collapsedRoles
                                , \_ ->
                                    expectDecodes Settings.decoder (Encode.encode 0 (Settings.encode testsExpanded)) <|
                                        \roundTrip -> Expect.equal testsExpanded roundTrip
                                ]
                                ()
            ]
        ]


expectDecodes : Decode.Decoder a -> String -> (a -> Expect.Expectation) -> Expect.Expectation
expectDecodes decoder json expectation =
    case Decode.decodeString decoder json of
        Ok value ->
            expectation value

        Err error ->
            Expect.fail (Decode.errorToString error)


routeFrom : String -> Route
routeFrom raw =
    raw
        |> Url.fromString
        |> Maybe.map Route.fromUrl
        |> Maybe.withDefault (NotFound raw)


treeName : Tree value -> String
treeName tree =
    case tree of
        Folder name _ _ ->
            name

        Leaf name _ ->
            name


semanticMove : MovedBlock
semanticMove =
    { fromPath = "src/old.ts"
    , toPath = "src/new.ts"
    , fromLine = 10
    , toLine = 30
    , fromLineCount = 4
    , toLineCount = 5
    , preview = "function calculate()"
    , kind = "function_declaration"
    , label = "calculate"
    , matched = Review.ExactMove
    }


sourcePresentationFixture : String
sourcePresentationFixture =
    """{"_tag":"Complete","value":{"language":"Rust","highlights":[{"line":1,"startCharacter":0,"endCharacter":2,"kind":"keyword"},{"line":1,"startCharacter":3,"endCharacter":8,"kind":"function"}],"folds":[{"id":"function:1:3:greet","kind":"function","label":"greet","startLine":1,"endLine":3}]}}"""


treeShape : FileTree.Tree item -> String
treeShape tree =
    case tree of
        Folder name _ children ->
            name ++ "(" ++ String.join " " (List.map treeShape children) ++ ")"

        Leaf name _ ->
            name
