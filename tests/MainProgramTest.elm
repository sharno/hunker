module MainProgramTest exposing (suite)

import Browser.Events
import Expect
import Html.Attributes
import Hunker.Domain.FileRole as FileRole
import Hunker.Domain.Git as Git
import Hunker.Domain.Settings as Settings
import Hunker.Effect as AppEffect
import Hunker.Generated.ContractFixtures as ContractFixtures
import Hunker.Page.Repository as Repository
import Hunker.Page.Review as Review
import Hunker.Page.Settings as SettingsPage
import Hunker.Review.View.DiffPanel as DiffPanel
import Json.Encode as Encode
import Main
import ProgramTest
import SimulatedEffect.Cmd as SimulatedCmd
import SimulatedEffect.Http as SimulatedHttp
import SimulatedEffect.Navigation as SimulatedNavigation
import SimulatedEffect.Process as SimulatedProcess
import SimulatedEffect.Task as SimulatedTask
import Test exposing (Test, describe, test)
import Test.Html.Query as Query
import Test.Html.Selector exposing (attribute, class, containing, disabled, tag, text)
import Test.Http as TestHttp


suite : Test
suite =
    describe "Hunker Elm program"
        [ test "boots from server settings and renders the local repository catalog" <|
            \() ->
                started
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" "/api/repositories" repositoriesJson
                    |> ProgramTest.expectViewHas [ text "Repositories", text "sharno/hunker" ]
        , test "Home shows the previous catalog on return and replaces it on success" <|
            \() ->
                started
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" "/api/repositories" repositoriesJson
                    |> pressKeys [ "g", "r", "g", "h" ]
                    |> ProgramTest.ensureViewHas [ text "sharno/hunker" ]
                    |> ProgramTest.ensureViewHasNot [ text "Reading local repositories…" ]
                    |> ProgramTest.simulateHttpOk "GET" "/api/repositories" (String.replace "hunker" "newrepo" repositoriesJson)
                    |> ProgramTest.expectViewHas [ text "sharno/newrepo" ]
        , test "hidden pages stop polling and visibility and timer events coalesce" <|
            \() ->
                started
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" "/api/repositories" repositoriesJson
                    |> ProgramTest.update (Main.VisibilityChanged Browser.Events.Hidden)
                    |> ProgramTest.update Main.Revalidate
                    |> ProgramTest.ensureHttpRequests "GET" "/api/repositories" (List.length >> Expect.equal 0)
                    |> ProgramTest.update (Main.VisibilityChanged Browser.Events.Visible)
                    |> ProgramTest.ensureHttpRequestWasMade "GET" "/api/repositories"
                    |> ProgramTest.update Main.Revalidate
                    |> ProgramTest.ensureHttpRequests "GET" "/api/repositories" (List.length >> Expect.equal 1)
                    |> ProgramTest.simulateHttpResponse "GET" "/api/repositories" (TestHttp.httpResponse { statusCode = 500, headers = [], body = "" })
                    |> ProgramTest.expectViewHas [ text "sharno/hunker" ]
        , test "a settings check merges with unsaved inputs and cannot override a save" <|
            \() ->
                startedAt "/settings"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.update Main.Revalidate
                    |> ProgramTest.update (Main.SettingsMsg (SettingsPage.Changed (Settings.SetRepositoriesRoot "/draft")))
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" (String.replace "/tmp/hunker/repositories" "/updated" settingsJson)
                    |> ProgramTest.ensureViewHas [ attribute (Html.Attributes.value "/draft"), attribute (Html.Attributes.value "/updated") ]
                    |> ProgramTest.update Main.Revalidate
                    |> ProgramTest.update (Main.SettingsMsg SettingsPage.Submitted)
                    |> ProgramTest.simulateHttpOk "PUT" "/api/settings" (String.replace "~/src" "/draft" settingsJson)
                    |> ProgramTest.update Main.Revalidate
                    |> ProgramTest.simulateHttpResponseAdvanced "GET" "/api/settings" 2 (TestHttp.httpResponse { statusCode = 200, headers = [], body = settingsJson })
                    |> ProgramTest.ensureViewHas [ attribute (Html.Attributes.value "/draft") ]
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" (String.replace "~/src" "/fresh" settingsJson)
                    |> ProgramTest.expectViewHas [ attribute (Html.Attributes.value "/fresh") ]
        , test "the inbox keeps each scope separate while checking it again" <|
            \() ->
                startedAt "/pulls/reviews"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" "/api/review-requests" ContractFixtures.reviewRequests
                    |> ProgramTest.clickLink "Teams" "/pulls/reviews?scope=teams"
                    |> ProgramTest.ensureViewHasNot [ text "example/hunker#42" ]
                    |> ProgramTest.clickLink "All" "/pulls/reviews"
                    |> ProgramTest.ensureViewHas [ text "example/hunker#42" ]
                    |> ProgramTest.simulateHttpOk "GET" "/api/review-requests" """{"total":0,"pullRequests":[]}"""
                    |> ProgramTest.expectViewHasNot [ text "example/hunker#42" ]
        , test "a warm PR keeps prepared analysis and updates metadata without waiting for another analysis" <|
            \() ->
                greetingReview
                    |> ProgramTest.simulateHttpOk "GET" analysisRequest analysisJson
                    |> pressKeys [ "g", "r" ]
                    |> ProgramTest.simulateHttpOk "GET" "/api/review-requests" ContractFixtures.reviewRequests
                    |> ProgramTest.clickLink "Improve the greeting" "/example/hunker/pull/42/files"
                    |> ProgramTest.ensureViewHas [ text "Improve the greeting", class "diff-panel" ]
                    |> ProgramTest.ensureViewHasNot [ class "review-loading" ]
                    |> ProgramTest.update Main.Revalidate
                    |> ProgramTest.ensureHttpRequests "GET" reviewRequest (List.length >> Expect.equal 1)
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest (String.replace "Improve the greeting" "Updated title" reviewJson)
                    |> ProgramTest.ensureViewHas [ text "Updated title" ]
                    |> ProgramTest.expectHttpRequests "GET" analysisRequest (List.length >> Expect.equal 0)
        , test "a base-only update rebuilds the prepared diff" <|
            \() ->
                greetingReview
                    |> ProgramTest.update Main.Revalidate
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest (String.replace (String.repeat 40 "1") featureOid reviewJson)
                    |> ProgramTest.expectHttpRequestWasMade "GET" (String.replace (String.repeat 40 "1") featureOid analysisRequest)
        , test "a draft started during a background read pins the current review until cleared" <|
            \() ->
                let
                    draft body =
                        Main.ReviewMsg (Review.ReadyMsg (Review.ChangedReviewBody body))

                    changed =
                        reviewJson |> String.replace headOid featureOid |> String.replace "Improve the greeting" "New head"
                in
                greetingReview
                    |> ProgramTest.update Main.Revalidate
                    |> ProgramTest.update (draft "Please add tests")
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest changed
                    |> ProgramTest.ensureViewHas [ text "Finish your review edits", text "Improve the greeting", attribute (Html.Attributes.value "Please add tests") ]
                    |> ProgramTest.update (draft "")
                    |> ProgramTest.update Main.Revalidate
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest changed
                    |> ProgramTest.expectViewHas [ text "New head" ]
        , test "a cached draft stays on the original revision after navigation and a failed refresh" <|
            \() ->
                greetingReview
                    |> ProgramTest.update (Main.ReviewMsg (Review.ReadyMsg (Review.ChangedReviewBody "Review in progress")))
                    |> pressKeys [ "g", "r" ]
                    |> ProgramTest.simulateHttpOk "GET" "/api/review-requests" ContractFixtures.reviewRequests
                    |> ProgramTest.clickLink "Improve the greeting" "/example/hunker/pull/42/files"
                    |> ProgramTest.simulateHttpResponse "GET" reviewRequest (TestHttp.httpResponse { statusCode = 503, headers = [], body = "" })
                    |> ProgramTest.ensureViewHas [ text "Improve the greeting", attribute (Html.Attributes.value "Review in progress") ]
                    |> ProgramTest.update Main.Revalidate
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest (String.replace headOid featureOid reviewJson)
                    |> ProgramTest.expectViewHas [ text "Finish your review edits", attribute (Html.Attributes.value "Review in progress") ]
        , test "the same checkout reuses file contents and commits when switching tabs" <|
            \() ->
                startedAt "/sharno/hunker/blob/main/README.md"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" sourceControlRequest (sourceControlJson 0)
                    |> ProgramTest.simulateHttpOk "GET" repositoryFilesRequest repositoryFilesJson
                    |> ProgramTest.simulateHttpOk "GET" repositoryFileRequest repositoryFileJson
                    |> ProgramTest.clickButton "Commits"
                    |> ProgramTest.simulateHttpOk "GET" repositoryCommitsRequest repositoryCommitsJson
                    |> ProgramTest.clickButton "Code"
                    |> ProgramTest.update (Main.RepositoryMsg (Repository.SelectedFile "README.md"))
                    |> ProgramTest.ensureViewHas [ text "# Local file contents" ]
                    |> ProgramTest.ensureHttpRequests "GET" repositoryFileRequest (List.length >> Expect.equal 0)
                    |> ProgramTest.clickButton "Commits"
                    |> ProgramTest.ensureViewHas [ text "A stale commit" ]
                    |> ProgramTest.expectHttpRequests "GET" repositoryCommitsRequest (List.length >> Expect.equal 0)
        , test "an unchanged PR refresh removes deleted review threads" <|
            \() ->
                let
                    comments =
                        String.replace "/api/diff?" "/api/reviews?" reviewRequest
                in
                greetingReview
                    |> ProgramTest.simulateHttpOk "GET" comments resolvedCommentsJson
                    |> ProgramTest.update Main.Revalidate
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.ensureViewHas [ text "Resolved", text "reviewer" ]
                    |> ProgramTest.simulateHttpOk "GET" comments """{"comments":[]}"""
                    |> ProgramTest.expectViewHasNot [ text "reviewer" ]
        , test "a changed checkout keeps the current tree until its replacement loads" <|
            \() ->
                startedAt "/sharno/hunker"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" sourceControlRequest (sourceControlJson 0)
                    |> ProgramTest.simulateHttpOk "GET" repositoryFilesRequest repositoryFilesJson
                    |> ProgramTest.simulateHttpOk "POST" fetchRequest (sourceControlAt "main" featureOid 0)
                    |> ProgramTest.ensureViewHas [ text "README.md" ]
                    |> ProgramTest.simulateHttpOk "GET" featureFilesRequest featureFilesJson
                    |> ProgramTest.ensureViewHasNot [ text "README.md" ]
                    |> ProgramTest.expectViewHas [ text "feature.txt" ]
        , test "a repository pull list swaps every loaded page together" <|
            \() ->
                let
                    request =
                        "/api/repository/pulls?repository=example%2Fmissing&state=open&page="

                    first title =
                        repositoryPullsJson |> String.replace "Remote pull request" title |> String.replace "false" "true"

                    second title =
                        repositoryPullsJson |> String.replace "Remote pull request" title |> String.replace "\"page\":1" "\"page\":2" |> String.replace "\"number\":7" "\"number\":8"
                in
                startedAt "/example/missing/pulls"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" (request ++ "1") (first "Old first")
                    |> ProgramTest.clickButton "Load more"
                    |> ProgramTest.simulateHttpOk "GET" (request ++ "2") (second "Old second")
                    |> ProgramTest.update Main.Revalidate
                    |> ProgramTest.simulateHttpOk "GET" (request ++ "1") (first "Updated first")
                    |> ProgramTest.ensureViewHas [ text "Old first", text "Old second" ]
                    |> ProgramTest.simulateHttpOk "GET" (request ++ "2") (second "Updated second")
                    |> ProgramTest.ensureViewHasNot [ text "Old first", text "Old second" ]
                    |> ProgramTest.expectViewHas [ text "Updated first", text "Updated second" ]
        , test "review requests link to the diff without a local repository lookup" <|
            \() ->
                startedAt "/pulls/review-requested"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.ensureViewHas [ text "Loading review requests…" ]
                    |> ProgramTest.simulateHttpOk "GET" "/api/review-requests" ContractFixtures.reviewRequests
                    |> ProgramTest.ensureViewHas [ text "You", text "@example/platform", text "example/hunker#42", text "by @agent", text "+12", text "−3" ]
                    |> ProgramTest.ensureViewHasNot [ text "@alex" ]
                    |> ProgramTest.fillIn "review-request-filter" "Filter review requests" "missing"
                    |> ProgramTest.ensureViewHas [ text "No review requests match this filter." ]
                    |> ProgramTest.fillIn "review-request-filter" "Filter review requests" "Hunker"
                    |> ProgramTest.clickLink "Improve the greeting" "/example/hunker/pull/42/files"
                    |> ProgramTest.expectHttpRequestWasMade "GET" reviewRequest
        , test "team filtering survives refresh and can be cleared with no visible rows" <|
            \() ->
                startedAt "/pulls/reviews?scope=teams"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" "/api/review-requests?scope=teams" ContractFixtures.reviewRequests
                    |> ProgramTest.ensureViewHasNot [ class "reviewer-you" ]
                    |> ProgramTest.clickButton "@example/platform"
                    |> ProgramTest.ensureViewHas [ text "example/hunker#42", text "Clear @example/platform" ]
                    |> ProgramTest.clickButton "Refresh"
                    |> ProgramTest.simulateHttpOk "GET" "/api/review-requests?scope=teams" ContractFixtures.reviewRequests
                    |> ProgramTest.fillIn "review-request-filter" "Filter review requests" "missing"
                    |> ProgramTest.ensureViewHas [ text "No review requests match this filter." ]
                    |> ProgramTest.clickButton "Clear @example/platform"
                    |> ProgramTest.ensureViewHasNot [ class "clear-team" ]
                    |> ProgramTest.expectViewHas [ text "No review requests match this filter." ]
        , test "switching to Direct clears the team filter and only shows the direct request" <|
            \() ->
                startedAt "/pulls/reviews"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" "/api/review-requests" ContractFixtures.reviewRequests
                    |> ProgramTest.clickButton "@example/platform"
                    |> ProgramTest.clickLink "Direct" "/pulls/reviews?scope=direct"
                    |> ProgramTest.simulateHttpOk "GET" "/api/review-requests?scope=direct" ContractFixtures.reviewRequests
                    |> ProgramTest.ensureViewHasNot [ text "@example/platform" ]
                    |> ProgramTest.expectViewHas [ class "reviewer-you", text "example/hunker#42" ]
        , test "a failed refresh keeps the last list visible and retry replaces it" <|
            \() ->
                greetingReview
                    |> pressKeys [ "g", "r" ]
                    |> ProgramTest.ensureBrowserUrl (Expect.equal "http://localhost:8787/pulls/reviews")
                    |> ProgramTest.simulateHttpOk "GET" "/api/review-requests" ContractFixtures.reviewRequests
                    |> ProgramTest.clickButton "Refresh"
                    |> ProgramTest.ensureViewHas [ text "Refreshing…", text "example/hunker#42" ]
                    |> ProgramTest.ensureView (Query.find [ tag "button", containing [ text "Refreshing…" ] ] >> Query.has [ disabled True ])
                    |> ProgramTest.simulateHttpResponse "GET"
                        "/api/review-requests"
                        (TestHttp.httpResponse
                            { statusCode = 401
                            , headers = []
                            , body = """{"code":"unauthorized","message":"Run gh auth login.","retryable":false}"""
                            }
                        )
                    |> ProgramTest.ensureViewHas [ text "Run gh auth login.", text "example/hunker#42" ]
                    |> ProgramTest.clickButton "Try again"
                    |> ProgramTest.simulateHttpOk "GET" "/api/review-requests" """{"total":0,"pullRequests":[]}"""
                    |> ProgramTest.ensureViewHasNot [ text "example/hunker#42" ]
                    |> ProgramTest.expectViewHas [ text "No pull requests waiting for your review." ]
        , test "switching review request scopes ignores a late response and preserves the filter" <|
            \() ->
                startedAt "/pulls/reviews"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.fillIn "review-request-filter" "Filter review requests" "hunker"
                    |> ProgramTest.clickLink "Teams" "/pulls/reviews?scope=teams"
                    |> ProgramTest.simulateHttpOk "GET" "/api/review-requests" """{"total":0,"pullRequests":[]}"""
                    |> ProgramTest.ensureViewHas [ text "Loading review requests…" ]
                    |> ProgramTest.simulateHttpOk "GET" "/api/review-requests?scope=teams" ContractFixtures.reviewRequests
                    |> ProgramTest.ensureViewHas [ text "example/hunker#42", attribute (Html.Attributes.value "hunker") ]
                    |> ProgramTest.clickLink "Direct" "/pulls/reviews?scope=direct"
                    |> ProgramTest.ensureViewHasNot [ text "example/hunker#42" ]
                    |> ProgramTest.expectHttpRequestWasMade "GET" "/api/review-requests?scope=direct"
        , test "a late review request list cannot replace a subsequent visit" <|
            \() ->
                startedAt "/pulls/review-requested"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> pressKeys [ "g", "h", "g", "r" ]
                    |> ProgramTest.simulateHttpResponseAdvanced "GET"
                        "/api/review-requests"
                        2
                        (TestHttp.httpResponse { statusCode = 200, headers = [], body = ContractFixtures.reviewRequests })
                    |> ProgramTest.ensureViewHas [ text "Loading review requests…" ]
                    |> ProgramTest.simulateHttpOk "GET" "/api/review-requests" """{"total":0,"pullRequests":[]}"""
                    |> ProgramTest.expectViewHas [ text "No pull requests waiting for your review." ]
        , test "keeps boot failure as an explicit state and can retry" <|
            \() ->
                started
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" "{}"
                    |> ProgramTest.ensureViewHas [ text "Could not load Hunker settings" ]
                    |> ProgramTest.clickButton "Try again"
                    |> ProgramTest.expectHttpRequestWasMade "GET" "/api/settings"
        , test "parses a pasted GitHub pull request into the canonical Hunker route" <|
            \() ->
                started
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" "/api/repositories" repositoriesJson
                    |> ProgramTest.update (Main.ChangedGitHubInput "https://github.com/example/hunker/pull/42")
                    |> ProgramTest.clickButton "Open"
                    |> ProgramTest.ensureViewHas [ text "Loading the latest change…", text "example/hunker/pull/42" ]
                    |> ProgramTest.expectHttpRequestWasMade "GET" reviewRequest
        , test "renders a loaded review and moves on from a reviewed file" <|
            \() ->
                startedAt "/example/hunker/pull/42/files/src/greet.ts"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.ensureViewHas [ text "Loading the latest change…" ]
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.ensureViewHas
                        [ text "Improve the greeting"
                        , text "src/greet.ts"
                        , text "hello"
                        ]
                    |> ProgramTest.clickButton "Mark reviewed"
                    |> ProgramTest.ensureBrowserUrl (Expect.equal (fileUrl "src/other.ts"))
                    |> ProgramTest.expectViewHas [ class "review-metric", text "1/2" ]
        , test "description opens from the diff without losing review progress" <|
            \() ->
                greetingReview
                    |> ProgramTest.clickButton "Mark reviewed"
                    |> ProgramTest.clickButton "Conversation"
                    |> ProgramTest.ensureBrowserUrl (Expect.equal "http://localhost:8787/example/hunker/pull/42/conversation")
                    |> ProgramTest.ensureViewHas [ class "pr-description" ]
                    |> ProgramTest.ensureViewHasNot [ class "diff-panel" ]
                    |> pressKeys [ "f" ]
                    |> ProgramTest.ensureViewHas [ text "1/2", class "diff-panel" ]
                    |> pressKeys [ "d" ]
                    |> ProgramTest.ensureViewHas [ class "pr-description" ]
                    |> ProgramTest.expectHttpRequests "GET" reviewRequest (List.length >> Expect.equal 0)
        , test "a deep-linked PR without a description opens the combined conversation" <|
            \() ->
                startedAt "/example/hunker/pull/42/description"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest rolesReviewJson
                    |> ProgramTest.ensureBrowserUrl (Expect.equal "http://localhost:8787/example/hunker/pull/42/description")
                    |> ProgramTest.expectViewHas [ text "No description provided." ]
        , test "a commit inside a pull request is pinned: no head check, threads, or composer" <|
            \() ->
                startedAt ("/example/hunker/pull/42/commits/" ++ headOid)
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" ("/api/diff?url=https%3A%2F%2Fgithub.com%2Fexample%2Fhunker%2Fcommit%2F" ++ headOid) reviewJson
                    |> ProgramTest.ensureViewHas [ text "agent committed ", text "2222222" ]
                    |> ProgramTest.ensureViewHasNot [ text "Submit review" ]
                    |> ProgramTest.ensureHttpRequests "GET" ("/api/revision?url=https%3A%2F%2Fgithub.com%2Fexample%2Fhunker%2Fpull%2F42&headOid=" ++ headOid) (List.length >> Expect.equal 0)
                    |> ProgramTest.ensureHttpRequests "GET" "/api/commits?url=https%3A%2F%2Fgithub.com%2Fexample%2Fhunker%2Fpull%2F42" (List.length >> Expect.equal 0)
                    |> ProgramTest.expectHttpRequests "GET" "/api/reviews?url=https%3A%2F%2Fgithub.com%2Fexample%2Fhunker%2Fpull%2F42" (List.length >> Expect.equal 0)
        , test "turning off diff colors marks the diff section" <|
            \() ->
                startedAt "/example/hunker/pull/42/files/src/greet.ts"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.update (reviewSetting (Settings.SetDiffColors Settings.Disabled))
                    |> ProgramTest.expectView (Query.find [ class "review-diffs" ] >> Query.has [ class "diff-colors-disabled" ])
        , test "the full-diff scope renders every file panel" <|
            \() ->
                startedAt "/example/hunker/pull/42/files/src/greet.ts"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.ensureView (Query.findAll [ class "diff-panel" ] >> Query.count (Expect.equal 1))
                    |> ProgramTest.update (reviewSetting (Settings.SetReviewScope Settings.FullDiff))
                    |> ProgramTest.expectView (Query.findAll [ class "diff-panel" ] >> Query.count (Expect.equal 2))
        , test "renders review analysis progress once and clears it when the snapshot arrives" <|
            \() ->
                startedAt "/example/hunker/pull/42/files/src/greet.ts"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.update (reviewSetting (Settings.SetReviewScope Settings.FullDiff))
                    |> ProgramTest.ensureView (Query.findAll [ class "review-analysis-status" ] >> Query.count (Expect.equal 1))
                    |> ProgramTest.simulateHttpOk "GET" analysisRequest analysisJson
                    |> ProgramTest.expectView (Query.findAll [ class "review-analysis-status" ] >> Query.count (Expect.equal 0))
        , test "highlights stay local and require model opt-in" <|
            \() ->
                greetingReview
                    |> ProgramTest.simulateHttpOk "GET" analysisRequest analysisJson
                    |> pressKeys [ "h" ]
                    |> ProgramTest.ensureViewHas [ text "Deterministic", text "No function badges or file previews in this change." ]
                    |> pressKeys [ "H" ]
                    |> ProgramTest.ensureViewHas [ text "Local model" ]
                    |> ProgramTest.ensureViewHasNot [ class "highlight-generate" ]
                    |> ProgramTest.update (Main.ReviewMsg (Review.ReadyMsg Review.GenerateHighlights))
                    |> ProgramTest.expectHttpRequests "POST" highlightsRequest (List.length >> Expect.equal 0)
        , test "a cold AI link starts once after analysis and preserves pending work across tabs" <|
            \() ->
                startedAt "/example/hunker/pull/42/highlights/ai"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" aiSettingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.ensureHttpRequests "POST" highlightsRequest (List.length >> Expect.equal 0)
                    |> ProgramTest.simulateHttpOk "GET" analysisRequest analysisJson
                    |> ProgramTest.ensureViewHas [ text "Summarizing changes locally…" ]
                    |> pressKeys [ "h", "H" ]
                    |> ProgramTest.ensureHttpRequests "POST" highlightsRequest (List.length >> Expect.equal 1)
                    |> ProgramTest.simulateHttpOk "POST" highlightsRequest ContractFixtures.highlights
                    |> pressKeys [ "h", "H" ]
                    |> ProgramTest.ensureHttpRequests "POST" highlightsRequest (List.length >> Expect.equal 0)
                    |> ProgramTest.clickButton "Rerun"
                    |> ProgramTest.expectHttpRequests "POST" highlightsRequest (List.length >> Expect.equal 1)
        , test "opening the AI tab starts a saved model, ordinary diffs and deterministic highlights do not" <|
            \() ->
                startedAt "/example/hunker/pull/42/files/src/greet.ts"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" aiSettingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.simulateHttpOk "GET" analysisRequest analysisJson
                    |> pressKeys [ "h" ]
                    |> ProgramTest.ensureHttpRequests "POST" highlightsRequest (List.length >> Expect.equal 0)
                    |> pressKeys [ "H" ]
                    |> ProgramTest.simulateHttpOk "POST" highlightsRequest """{"sampled":0,"eligible":0,"items":[]}"""
                    |> ProgramTest.ensureViewHasNot [ class "highlight-generate" ]
                    |> ProgramTest.expectViewHas [ text "No eligible code or configuration edits." ]
        , test "a failed inference can retry and only model changes invalidate the result" <|
            \() ->
                greetingReview
                    |> ProgramTest.simulateHttpOk "GET" analysisRequest analysisJson
                    |> ProgramTest.update (reviewSetting (Settings.SetHighlightModel (Just Settings.Qwen2B)))
                    |> pressKeys [ "H" ]
                    |> ProgramTest.ensureHttpRequests "POST" highlightsRequest (List.length >> Expect.equal 0)
                    |> ProgramTest.simulateHttpOk "PUT" "/api/settings" aiSettingsJson
                    |> ProgramTest.ensureViewHas [ text "Summarizing changes locally…" ]
                    |> ProgramTest.update (Main.ReviewMsg (Review.ReadyMsg Review.GenerateHighlights))
                    |> ProgramTest.simulateHttpResponse "POST" highlightsRequest (TestHttp.httpResponse { statusCode = 502, headers = [], body = """{"code":"upstream","message":"Start Ollama.","retryable":true}""" })
                    |> ProgramTest.ensureViewHas [ text "Start Ollama." ]
                    |> ProgramTest.clickButton "Retry"
                    |> ProgramTest.simulateHttpOk "POST" highlightsRequest ContractFixtures.highlights
                    |> pressKeys [ "h", "H" ]
                    |> ProgramTest.ensureViewHas [ text "let guard = writer.lock();", text "The writer now acquires a lock." ]
                    |> ProgramTest.update (reviewSetting (Settings.SetHighlightModel (Just Settings.Qwen4B)))
                    |> ProgramTest.expectViewHasNot [ text "The writer now acquires a lock." ]
        , test "collapses resolved GitHub review threads by default" <|
            \() ->
                startedAt "/example/hunker/pull/42/files/src/greet.ts"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.simulateHttpOk "GET" "/api/reviews?url=https%3A%2F%2Fgithub.com%2Fexample%2Fhunker%2Fpull%2F42" resolvedCommentsJson
                    |> ProgramTest.expectViewHas [ text "Resolved", text "reviewer" ]
        , test "lists the conversation newest first with each review's inline threads, and replies there" <|
            \() ->
                startedAt "/example/hunker/pull/42/conversation#pullrequestreview-7"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.simulateHttpOk "GET" "/api/reviews?url=https%3A%2F%2Fgithub.com%2Fexample%2Fhunker%2Fpull%2F42" ContractFixtures.reviewComments
                    |> ProgramTest.simulateHttpOk "GET" ("/api/activity?url=https%3A%2F%2Fgithub.com%2Fexample%2Fhunker%2Fpull%2F42&headOid=" ++ headOid) ContractFixtures.activity
                    |> ProgramTest.ensureView (Query.find [ attribute (Html.Attributes.id "pullrequestreview-7") ] >> Query.findAll [ class "conversation-thread" ] >> Query.count (Expect.equal 5))
                    |> ProgramTest.ensureViewHas [ class "conversation-hunk", containing [ text "+    new(value);" ] ]
                    |> ProgramTest.ensureView (Query.find [ class "timeline" ] >> Query.children [] >> Query.first >> Query.has [ attribute (Html.Attributes.id "pullrequestreview-7") ])
                    |> ProgramTest.within (Query.find [ attribute (Html.Attributes.id "discussion_r8") ])
                        (ProgramTest.fillInTextarea "Thanks, typed now."
                            >> ProgramTest.clickButton "Reply"
                        )
                    |> ProgramTest.ensureViewHas [ tag "button", containing [ text "Replying…" ], disabled True ]
                    |> ProgramTest.expectHttpRequestWasMade "POST" "/api/reviews/reply"
        , test "disables full-file expansion while its request is active" <|
            \() ->
                startedAt "/example/hunker/pull/42/files/src/greet.ts"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.clickButton "Full file"
                    |> ProgramTest.expectViewHas
                        [ tag "button"
                        , containing [ text "Loading…" ]
                        , disabled True
                        ]
        , test "exposes approval progress and success instead of submitting invisibly" <|
            \() ->
                startedAt "/example/hunker/pull/42/files/src/greet.ts"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.clickButton "Approve"
                    |> ProgramTest.ensureViewHas
                        [ tag "button"
                        , containing [ text "Approving…" ]
                        , disabled True
                        ]
                    |> ProgramTest.ensureViewHas
                        [ tag "button"
                        , containing [ text "Comment" ]
                        , disabled True
                        ]
                    |> ProgramTest.ensureHttpRequests "POST" "/api/reviews/submit" (List.length >> Expect.equal 1)
                    |> ProgramTest.simulateHttpOk "POST" "/api/reviews/submit" "{\"event\":\"APPROVE\"}"
                    |> ProgramTest.expectViewHas [ text "Review approved on GitHub." ]
        , test "lists reviewers and disables Approve when approving cannot change the pull request" <|
            \() ->
                startedAt "/example/hunker/pull/42/files/src/greet.ts"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.ensureViewHas [ tag "button", containing [ text "Approve" ], disabled False ]
                    |> ProgramTest.simulateHttpOk "GET" pullStatusRequest ContractFixtures.pullStatusWaiting
                    |> ProgramTest.ensureView
                        (Query.find [ class "pull-reviewers" ]
                            >> Query.has [ text "ada", text "grace", text "platform" ]
                        )
                    |> ProgramTest.ensureView
                        (Query.find [ class "pull-state" ] >> Query.has [ text "Open" ])
                    |> ProgramTest.expectViewHas
                        [ tag "button"
                        , containing [ text "Approve" ]
                        , disabled True
                        , attribute (Html.Attributes.title "You already approved the latest commit.")
                        ]
        , test "requests a review from the picker and reports a refused withdrawal" <|
            \() ->
                let
                    reviewersRequest query =
                        "/api/pull/reviewers?url=https%3A%2F%2Fgithub.com%2Fexample%2Fhunker%2Fpull%2F42&query=" ++ query

                    picker =
                        Query.find [ attribute (Html.Attributes.id "reviewer-picker") ]
                in
                startedAt "/example/hunker/pull/42/files/src/greet.ts"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.simulateHttpOk "GET" pullStatusRequest ContractFixtures.pullStatus
                    |> ProgramTest.simulateDomEvent picker ( "toggle", Encode.object [ ( "newState", Encode.string "open" ) ] )
                    |> ProgramTest.simulateHttpOk "GET" (reviewersRequest "") ContractFixtures.reviewerCandidates
                    |> ProgramTest.fillIn "reviewer-picker-search" "Search people and teams" "l"
                    |> ProgramTest.fillIn "reviewer-picker-search" "Search people and teams" "li"
                    |> ProgramTest.advanceTime 250
                    -- The pause sends only the latest query.
                    |> ProgramTest.ensureHttpRequests "GET" (reviewersRequest "l") (List.length >> Expect.equal 0)
                    |> ProgramTest.simulateHttpOk "GET" (reviewersRequest "li") ContractFixtures.reviewerCandidates
                    |> ProgramTest.within picker (ProgramTest.clickButton "@linus")
                    |> ProgramTest.ensureViewHas [ tag "button", containing [ text "Updating…" ] ]
                    |> ProgramTest.ensureView (picker >> Query.has [ tag "button", containing [ text "@grace" ], disabled True ])
                    |> ProgramTest.ensureHttpRequest "POST"
                        "/api/pull/reviewers"
                        (.body
                            >> Expect.equal
                                "{\"url\":\"https://github.com/example/hunker/pull/42\",\"change\":{\"_tag\":\"Request\",\"reviewer\":{\"_tag\":\"User\",\"login\":\"linus\"}}}"
                        )
                    |> ProgramTest.simulateHttpOk "POST" "/api/pull/reviewers" ContractFixtures.pullStatusWaiting
                    -- The answer is the status read afterwards.
                    |> ProgramTest.ensureViewHas [ text "Review required" ]
                    |> ProgramTest.clickButton "Withdraw review request from @acme/platform"
                    |> ProgramTest.ensureHttpRequest "POST"
                        "/api/pull/reviewers"
                        (.body >> String.contains "{\"_tag\":\"Withdraw\",\"reviewer\":{\"_tag\":\"Team\",\"slug\":\"acme/platform\"}}" >> Expect.equal True)
                    |> ProgramTest.simulateHttpResponse "POST"
                        "/api/pull/reviewers"
                        (TestHttp.httpResponse
                            { statusCode = 502
                            , headers = []
                            , body = """{"code":"upstream","message":"GitHub refused the request.","retryable":true}"""
                            }
                        )
                    |> ProgramTest.expectViewHas [ text "Could not withdraw the request from @acme/platform: GitHub refused the request." ]
        , test "lists app reviewers without request actions and hides requests from read-only viewers" <|
            \() ->
                startedAt "/example/hunker/pull/42/files/src/greet.ts"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.simulateHttpOk "GET" pullStatusRequest ContractFixtures.pullStatusReadOnly
                    |> ProgramTest.ensureViewHas [ text "@review-bot" ]
                    |> ProgramTest.ensureViewHasNot [ class "reviewer-picker-toggle" ]
                    |> ProgramTest.expectViewHasNot [ attribute (Html.Attributes.attribute "aria-label" "Withdraw review request from @acme/platform") ]
        , test "merges a pull request after a confirming click, pinned to the reviewed head" <|
            \() ->
                startedAt "/example/hunker/pull/42/files/src/greet.ts"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.simulateHttpOk "GET" pullStatusRequest ContractFixtures.pullStatus
                    |> ProgramTest.ensureView
                        (Query.find [ class "pull-stack" ]
                            >> Query.has [ tag "a", attribute (Html.Attributes.href "/example/hunker/pull/41/files"), containing [ text "Decode the boundary" ] ]
                        )
                    |> ProgramTest.clickButton "Squash and merge"
                    |> ProgramTest.ensureHttpRequests "POST" "/api/pull/land" (List.length >> Expect.equal 0)
                    |> ProgramTest.clickButton "Confirm: Squash and merge"
                    |> ProgramTest.ensureViewHas [ tag "button", containing [ text "Working…" ], disabled True ]
                    |> ProgramTest.ensureHttpRequest "POST"
                        "/api/pull/land"
                        (.body
                            >> Expect.equal
                                ("{\"url\":\"https://github.com/example/hunker/pull/42\",\"headOid\":\""
                                    ++ headOid
                                    ++ "\",\"action\":{\"_tag\":\"Merge\",\"method\":\"SQUASH\"}}"
                                )
                        )
                    |> ProgramTest.simulateHttpOk "POST" "/api/pull/land" ContractFixtures.pullStatusMerged
                    |> ProgramTest.expectView
                        (Query.find [ class "pull-state" ] >> Query.has [ text "Merged" ])
        , test "keeps the merge box and shows GitHub's refusal when a landing fails" <|
            \() ->
                startedAt "/example/hunker/pull/42/files/src/greet.ts"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.simulateHttpOk "GET" pullStatusRequest ContractFixtures.pullStatusWaiting
                    |> ProgramTest.ensureViewHas [ text "Review required", text "Checks failing" ]
                    |> ProgramTest.clickButton "Merge when ready"
                    |> ProgramTest.clickButton "Confirm: Merge when ready"
                    |> ProgramTest.simulateHttpResponse "POST"
                        "/api/pull/land"
                        (TestHttp.httpResponse
                            { statusCode = 409
                            , headers = []
                            , body = """{"code":"conflict","message":"Head branch was modified.","retryable":false}"""
                            }
                        )
                    |> ProgramTest.expectViewHas
                        [ text "Head branch was modified."
                        , text "Merge when ready"
                        ]
        , test "serializes rapid review setting changes and coalesces the latest document" <|
            \() ->
                startedAt "/example/hunker/pull/42/files/src/greet.ts"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.update (reviewSetting (Settings.SetSemantic Settings.Disabled))
                    |> ProgramTest.update (reviewSetting (Settings.SetWhitespace Settings.ShowWhitespace))
                    |> ProgramTest.ensureHttpRequests "PUT" "/api/settings" (List.length >> Expect.equal 1)
                    |> ProgramTest.simulateHttpOk "PUT" "/api/settings" settingsSemanticOffJson
                    |> ProgramTest.ensureHttpRequests "PUT" "/api/settings" (List.length >> Expect.equal 1)
                    |> ProgramTest.simulateHttpOk "PUT" "/api/settings" settingsSemanticAndWhitespaceOffJson
                    |> ProgramTest.expectViewHas [ text "Improve the greeting" ]
        , test "keeps pull disabled until a separate Git status refresh replaces the stale count" <|
            \() ->
                startedAt "/sharno/hunker"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" sourceControlRequest (sourceControlJson 2)
                    |> ProgramTest.simulateHttpOk "GET" repositoryFilesRequest repositoryFilesJson
                    |> ProgramTest.simulateHttpOk "POST" fetchRequest (sourceControlJson 2)
                    |> ProgramTest.clickButton "Pull 2 ↓"
                    |> ProgramTest.update Main.Revalidate
                    |> ProgramTest.ensureViewHas
                        [ tag "button"
                        , containing [ text "Pulling…" ]
                        , disabled True
                        ]
                    |> ProgramTest.simulateHttpOk "POST" "/api/repository/pull" "{\"pulledCommits\":2}"
                    |> ProgramTest.ensureViewHas
                        [ tag "button"
                        , containing [ text "Pulled 2 commits. Refreshing status…" ]
                        , disabled True
                        ]
                    |> ProgramTest.ensureHttpRequestWasMade "GET" sourceControlRequest
                    |> ProgramTest.simulateHttpOk "GET" sourceControlRequest (sourceControlAt "main" featureOid 1)
                    |> ProgramTest.ensureViewHas
                        [ tag "button"
                        , containing [ text "Pulled 2 commits. Refreshing status…" ]
                        , disabled True
                        ]
                    |> ProgramTest.simulateHttpOk "GET" featureFilesRequest featureFilesJson
                    |> ProgramTest.expectViewHas
                        [ text "Pulled 2 commits."
                        , tag "button"
                        , containing [ text "Pull 1 ↓" ]
                        , disabled False
                        ]
        , test "opens the file tree from local Git while origin is fetched in the background" <|
            \() ->
                startedAt "/sharno/hunker"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" sourceControlRequest (sourceControlWith "main" repositoryOid 0 remoteNotChecked)
                    |> ProgramTest.simulateHttpOk "GET" repositoryFilesRequest repositoryFilesJson
                    |> ProgramTest.ensureViewHas [ text "README.md" ]
                    |> ProgramTest.ensureViewHas
                        [ tag "button"
                        , attribute (Html.Attributes.attribute "aria-label" "Fetching from origin")
                        , disabled True
                        ]
                    |> ProgramTest.simulateHttpOk "POST"
                        fetchRequest
                        (sourceControlWith "main"
                            repositoryOid
                            0
                            (Encode.object
                                [ ( "_tag", Encode.string "Unavailable" )
                                , ( "checkedAt", Encode.int 1 )
                                , ( "error", Encode.string "Could not resolve host" )
                                ]
                            )
                        )
                    |> ProgramTest.expectViewHas [ text "Origin unreachable", text "README.md" ]
        , test "opens a repository file without reloading the tree or Git status" <|
            \() ->
                startedAt "/sharno/hunker"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" sourceControlRequest (sourceControlJson 2)
                    |> ProgramTest.simulateHttpOk "GET" repositoryFilesRequest repositoryFilesJson
                    |> ProgramTest.simulateHttpOk "POST" fetchRequest (sourceControlJson 2)
                    |> ProgramTest.clickButton "README.md"
                    |> ProgramTest.ensureViewHas
                        [ text "Opening README.md…"
                        , text "README.md"
                        , text "Pull 2 ↓"
                        ]
                    |> ProgramTest.ensureHttpRequestWasMade "GET" repositoryFileRequest
                    |> ProgramTest.simulateHttpOk "GET" repositoryFileRequest repositoryFileJson
                    |> ProgramTest.ensureViewHasNot [ text "Could not open file" ]
                    |> ProgramTest.expectViewHas
                        [ text "README.md"
                        , text "# Local file contents"
                        , text "Pull 2 ↓"
                        ]
        , test "opens a content search hit at its matched line" <|
            \() ->
                startedAt "/sharno/hunker/tree/main?q=Local"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" sourceControlRequest (sourceControlJson 0)
                    |> ProgramTest.simulateHttpOk "GET" repositoryFilesRequest repositoryFilesJson
                    |> ProgramTest.simulateHttpOk "POST" fetchRequest (sourceControlJson 0)
                    |> ProgramTest.simulateHttpOk "GET"
                        ("/api/repository/search?repository=sharno%2Fhunker&oid=" ++ repositoryOid ++ "&query=Local&mode=literal")
                        """{"files":[],"matches":[{"path":"README.md","line":1,"column":3,"lineContent":"# Local file contents","contextBefore":[],"contextAfter":[],"ranges":[[2,7]]}]}"""
                    |> ProgramTest.ensureViewHas [ tag "mark", containing [ text "Local" ] ]
                    |> ProgramTest.clickButton ":1"
                    |> ProgramTest.ensureBrowserUrl (Expect.equal "http://localhost:8787/sharno/hunker/blob/main/README.md?q=Local#L1")
                    |> ProgramTest.simulateHttpOk "GET" repositoryFileRequest repositoryFileJson
                    |> ProgramTest.expectView (Query.find [ class "is-target" ] >> Query.has [ text "# Local file contents" ])
        , test "a background status poll keeps the open file and its tree" <|
            \() ->
                startedAt "/sharno/hunker/blob/main/README.md"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" sourceControlRequest (sourceControlJson 0)
                    |> ProgramTest.simulateHttpOk "GET" repositoryFilesRequest repositoryFilesJson
                    |> ProgramTest.simulateHttpOk "POST" fetchRequest (sourceControlJson 0)
                    |> ProgramTest.simulateHttpOk "GET" repositoryFileRequest repositoryFileJson
                    |> ProgramTest.update Main.Revalidate
                    |> ProgramTest.simulateHttpOk "POST" fetchRequest (sourceControlJson 0)
                    |> ProgramTest.ensureViewHasNot [ text "Repository refreshed.", text "Could not open file" ]
                    |> ProgramTest.expectViewHas [ text "# Local file contents" ]
        , test "a refused branch switch keeps the checkout controls" <|
            \() ->
                startedAt "/sharno/hunker"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" sourceControlRequest (sourceControlJson 0)
                    |> ProgramTest.simulateHttpOk "GET" repositoryFilesRequest repositoryFilesJson
                    |> ProgramTest.simulateHttpOk "POST" fetchRequest (sourceControlJson 0)
                    |> ProgramTest.update (Main.RepositoryMsg (Repository.SelectedBranch (Git.branchName "feature")))
                    |> ProgramTest.simulateHttpResponse "POST"
                        "/api/repository/branch"
                        (TestHttp.httpResponse
                            { statusCode = 409
                            , headers = []
                            , body = """{"code":"conflict","message":"Your local changes would be overwritten.","retryable":false}"""
                            }
                        )
                    |> ProgramTest.expectViewHas
                        [ text "Could not switch to feature: Your local changes would be overwritten."
                        , text "README.md"
                        ]
        , test "reports a failed settings save outside the settings page" <|
            \() ->
                startedAt "/example/hunker/pull/42/files/src/greet.ts"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                    |> ProgramTest.update (reviewSetting (Settings.SetDiffColors Settings.Disabled))
                    |> ProgramTest.simulateHttpResponse "PUT"
                        "/api/settings"
                        (TestHttp.httpResponse
                            { statusCode = 500
                            , headers = []
                            , body = """{"code":"internal","message":"Could not write the settings file.","retryable":false}"""
                            }
                        )
                    |> ProgramTest.expectViewHas [ text "Could not save settings: Could not write the settings file." ]
        , test "reloads the immutable file snapshot after switching branches" <|
            \() ->
                startedAt "/sharno/hunker"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" sourceControlRequest (sourceControlJson 0)
                    |> ProgramTest.simulateHttpOk "GET" repositoryFilesRequest repositoryFilesJson
                    |> ProgramTest.simulateHttpOk "POST" fetchRequest (sourceControlJson 0)
                    |> ProgramTest.update (Main.RepositoryMsg (Repository.SelectedBranch (Git.branchName "feature")))
                    |> ProgramTest.simulateHttpOk "POST" "/api/repository/branch" (sourceControlAt "feature" featureOid 0)
                    |> ProgramTest.ensureViewHas [ text "Reading repository files…" ]
                    |> ProgramTest.simulateHttpOk "GET" featureFilesRequest featureFilesJson
                    |> ProgramTest.expectViewHas [ text "feature.txt", text "Switched to feature." ]
        , test "shows the structured server message for a repository conflict" <|
            \() ->
                startedAt "/sharno/hunker"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpResponse "GET"
                        sourceControlRequest
                        (TestHttp.httpResponse
                            { statusCode = 409
                            , headers = []
                            , body = """{"code":"conflict","message":"Commit or stash staged changes before pulling.","retryable":false}"""
                            }
                        )
                    |> ProgramTest.ensureViewHas [ text "Commit or stash staged changes before pulling." ]
                    |> ProgramTest.expectViewHasNot [ text "Clone to /tmp" ]
        , test "offers cloning only when the local repository is missing" <|
            \() ->
                startedAt "/example/missing"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpResponse "GET"
                        "/api/repository/source-control?repository=example%2Fmissing"
                        (TestHttp.httpResponse
                            { statusCode = 404
                            , headers = []
                            , body = """{"code":"not_found","message":"Local repository not found for example/missing.","retryable":false}"""
                            }
                        )
                    |> ProgramTest.expectViewHas [ text "Clone to /tmp", text "Clone to repos root" ]
        , test "does not render a stale commits response after returning to files" <|
            \() ->
                startedAt "/sharno/hunker"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpOk "GET" sourceControlRequest (sourceControlJson 0)
                    |> ProgramTest.simulateHttpOk "GET" repositoryFilesRequest repositoryFilesJson
                    |> ProgramTest.clickButton "Commits"
                    |> ProgramTest.clickButton "Code"
                    |> ProgramTest.simulateHttpOk "GET" repositoryCommitsRequest repositoryCommitsJson
                    |> ProgramTest.expectViewHas [ text "Choose a file" ]
        , test "loads GitHub pull requests even when the repository is not cloned" <|
            \() ->
                startedAt "/example/missing/pulls"
                    |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                    |> ProgramTest.simulateHttpResponse "GET"
                        "/api/repository/source-control?repository=example%2Fmissing"
                        (TestHttp.httpResponse
                            { statusCode = 404
                            , headers = []
                            , body = """{"code":"not_found","message":"Local repository not found for example/missing.","retryable":false}"""
                            }
                        )
                    |> ProgramTest.simulateHttpOk "GET" "/api/repository/pulls?repository=example%2Fmissing&state=open&page=1" repositoryPullsJson
                    |> ProgramTest.expectViewHas [ text "Pull requests for example/missing", text "Remote pull request" ]
        , test "groups files by role and starts tests and lockfiles collapsed" <|
            \() ->
                rolesReview
                    |> ProgramTest.ensureView
                        (Query.find [ class "file-sidebar-tree" ]
                            >> Query.findAll [ class "file-group-header" ]
                            >> Query.count (Expect.equal 3)
                        )
                    |> ProgramTest.ensureView (panelExpanded "src/lib.rs" "true")
                    |> ProgramTest.ensureView (panelExpanded "src/lib.test.ts" "false")
                    |> ProgramTest.ensureView (panelExpanded "Cargo.lock" "false")
                    |> ProgramTest.expectViewHas [ text "0/1", text "reviewed", text "0/2", text "collapsed by role" ]
        , test "opens a collapsed role panel on request and keeps it open" <|
            \() ->
                rolesReview
                    |> ProgramTest.within (Query.find [ attribute (Html.Attributes.id (DiffPanel.fileAnchor "src/lib.test.ts")) ])
                        (ProgramTest.clickButton "src/lib.test.ts")
                    |> ProgramTest.ensureView (panelExpanded "src/lib.test.ts" "true")
                    |> ProgramTest.simulateHttpOk "GET" analysisRequest rolesAnalysisJson
                    |> ProgramTest.expectView (panelExpanded "src/lib.test.ts" "true")
        , test "marking a collapsed-role file reviewed counts it apart from code" <|
            \() ->
                rolesReview
                    |> ProgramTest.within (Query.find [ attribute (Html.Attributes.id (DiffPanel.fileAnchor "Cargo.lock")) ])
                        (ProgramTest.clickButton "Mark reviewed")
                    |> ProgramTest.expectViewHas [ text "0/1", text "1/2" ]
        , test "folds hunks the analysis marks and labels why" <|
            \() ->
                rolesReview
                    |> ProgramTest.ensureView (hunksCollapsed "src/lib.rs" 0)
                    |> ProgramTest.simulateHttpOk "GET" analysisRequest rolesAnalysisJson
                    |> ProgramTest.ensureView (hunksCollapsed "src/lib.rs" 1)
                    |> ProgramTest.ensureViewHas [ class "hunk-note", text "tests" ]
                    |> ProgramTest.within (Query.find [ attribute (Html.Attributes.id (DiffPanel.fileAnchor "src/lib.rs")) ])
                        (ProgramTest.clickButton "@@ -5 +5 @@")
                    |> ProgramTest.expectView (hunksCollapsed "src/lib.rs" 0)
        , test "turning off test folding retires the pending hunk notes" <|
            \() ->
                rolesReview
                    |> ProgramTest.update (reviewSetting (Settings.toggleChange Settings.TestHunksToggle False))
                    |> ProgramTest.simulateHttpOk "GET" analysisRequest rolesAnalysisJson
                    |> ProgramTest.ensureView (hunksCollapsed "src/lib.rs" 0)
                    |> ProgramTest.ensureView (panelExpanded "src/lib.test.ts" "false")
                    |> ProgramTest.expectHttpRequests "GET" (String.replace "testHunks=enabled" "testHunks=disabled" analysisRequest) (List.length >> Expect.equal 1)
        , test "summarizes lockfile dependency changes on its collapsed panel" <|
            \() ->
                rolesReview
                    |> ProgramTest.simulateHttpOk "GET" analysisRequest rolesAnalysisJson
                    |> ProgramTest.ensureView (panelExpanded "Cargo.lock" "false")
                    |> ProgramTest.expectViewHas [ text "1 updated", text "serde 1.0.200 → 1.0.210" ]
        , test "a role setting changes which panels start collapsed" <|
            \() ->
                rolesReview
                    |> ProgramTest.update (reviewSetting (Settings.SetRoleVisibility FileRole.Test Settings.Expanded))
                    |> ProgramTest.expectView (panelExpanded "src/lib.test.ts" "true")
        , describe "updating Hunker"
            [ test "the update remains pending until the restarted server reports the expected version" <|
                \() ->
                    greetingReview
                        |> ProgramTest.simulateHttpOk "GET" "/api/updates" ContractFixtures.updateAvailable
                        |> pressKeys [ "g", "u" ]
                        |> ProgramTest.clickButton "Update to v1.1.0"
                        |> ProgramTest.ensureViewHas [ text "Installing Hunker" ]
                        |> ProgramTest.simulateHttpOk "POST" "/api/updates" ContractFixtures.updateRestarting
                        |> ProgramTest.advanceTime 1000
                        |> ProgramTest.simulateHttpOk "GET" "/api/about" "{\"version\":\"1.0.0\"}"
                        |> ProgramTest.ensureViewHas [ text "Waiting for Hunker" ]
                        |> ProgramTest.advanceTime 1000
                        |> ProgramTest.simulateHttpOk "GET" "/api/about" "{\"version\":\"1.1.0\"}"
                        |> ProgramTest.expectViewHas [ text "Reload Hunker" ]
            , test "manual builds can check again and see the current version" <|
                \() ->
                    greetingReview
                        |> ProgramTest.simulateHttpOk "GET" "/api/updates" ContractFixtures.updateManual
                        |> ProgramTest.update Main.OpenedUpdates
                        |> ProgramTest.ensureViewHas [ text "development build" ]
                        |> ProgramTest.clickButton "Check for updates"
                        |> ProgramTest.simulateHttpOk "GET" "/api/updates?refresh=true" ContractFixtures.updateCurrent
                        |> ProgramTest.expectViewHas [ text "is up to date" ]
            , test "Homebrew failures stay visible after closing and reopening the dialog" <|
                \() ->
                    greetingReview
                        |> ProgramTest.simulateHttpOk "GET" "/api/updates" ContractFixtures.updateHomebrew
                        |> ProgramTest.update Main.OpenedUpdates
                        |> ProgramTest.ensureViewHas [ text "Homebrew" ]
                        |> ProgramTest.clickButton "Update to v1.1.0"
                        |> ProgramTest.simulateHttpResponse "POST"
                            "/api/updates"
                            (TestHttp.httpResponse { statusCode = 409, headers = [], body = "{\"code\":\"conflict\",\"message\":\"Check the tap.\"}" })
                        |> pressKeys [ "Escape", "g", "u" ]
                        |> ProgramTest.expectViewHas [ text "Check the tap." ]
            ]
        , describe "GitHub URL warnings"
            [ test "a resubmission gets its full timeout even when the draft is unchanged" <|
                \() ->
                    greetingReview
                        |> ProgramTest.update (Main.ChangedGitHubInput "bad URL")
                        |> ProgramTest.update Main.SubmittedGitHubInput
                        |> ProgramTest.ensureViewHas [ class "github-location-error" ]
                        |> ProgramTest.advanceTime 4000
                        |> ProgramTest.update Main.SubmittedGitHubInput
                        |> ProgramTest.advanceTime 2000
                        |> ProgramTest.ensureViewHas [ class "github-location-error" ]
                        |> ProgramTest.advanceTime 4000
                        |> ProgramTest.ensureViewHasNot [ class "github-location-error" ]
                        |> ProgramTest.expectViewHas [ attribute (Html.Attributes.value "bad URL") ]
            , test "navigating clears a warning even when the field did not blur" <|
                \() ->
                    greetingReview
                        |> ProgramTest.update (Main.ChangedGitHubInput "https://github.com/settings")
                        |> ProgramTest.update Main.SubmittedGitHubInput
                        |> ProgramTest.ensureViewHas [ class "github-location-error" ]
                        |> ProgramTest.clickLink "example/hunker" "/example/hunker"
                        |> ProgramTest.expectViewHasNot [ class "github-location-error" ]
            ]
        , describe "keyboard shortcuts"
            [ test "scrolling preserves a line link until the file changes, then k uses the visible file" <|
                \() ->
                    let
                        visible path =
                            ProgramTest.update (Main.ReviewMsg (Review.ReadyMsg (Review.ScrolledToFile path)))
                    in
                    startedAt "/example/hunker/pull/42/files/src/greet.ts#diff-testR1"
                        |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
                        |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson
                        |> visible "src/other.ts"
                        |> ProgramTest.ensureBrowserUrl (Expect.equal (fileUrl "src/greet.ts#diff-testR1"))
                        |> ProgramTest.update (reviewSetting (Settings.SetReviewScope Settings.FullDiff))
                        |> visible "src/greet.ts"
                        |> visible "unknown.ts"
                        |> ProgramTest.ensureBrowserUrl (Expect.equal (fileUrl "src/greet.ts#diff-testR1"))
                        |> visible "src/other.ts"
                        |> ProgramTest.ensureBrowserUrl (Expect.equal (fileUrl "src/other.ts"))
                        |> pressKeys [ "k" ]
                        |> ProgramTest.expectBrowserUrl (Expect.equal (fileUrl "src/greet.ts"))
            , test "j and k step through the changed files" <|
                \() ->
                    greetingReview
                        |> pressKeys [ "j" ]
                        |> ProgramTest.ensureBrowserUrl (Expect.equal (fileUrl "src/other.ts"))
                        |> pressKeys [ "k" ]
                        |> ProgramTest.expectBrowserUrl (Expect.equal (fileUrl "src/greet.ts"))
            , test "v marks the file reviewed and opens the next unreviewed one" <|
                \() ->
                    greetingReview
                        |> pressKeys [ "v" ]
                        |> ProgramTest.ensureBrowserUrl (Expect.equal (fileUrl "src/other.ts"))
                        |> ProgramTest.ensureViewHas [ class "review-metric", text "1/2" ]
                        |> pressKeys [ "v" ]
                        |> ProgramTest.ensureBrowserUrl (Expect.equal (fileUrl "src/other.ts"))
                        |> ProgramTest.expectViewHas [ class "review-metric", text "2/2" ]
            , test "n and p step hunk by hunk across file panels" <|
                \() ->
                    greetingReview
                        |> ProgramTest.update (reviewSetting (Settings.SetReviewScope Settings.FullDiff))
                        |> pressKeys [ "n" ]
                        |> ProgramTest.ensureBrowserUrl (Expect.equal (fileUrl "src/greet.ts"))
                        |> pressKeys [ "n" ]
                        |> ProgramTest.ensureBrowserUrl (Expect.equal (fileUrl "src/other.ts"))
                        |> pressKeys [ "n" ]
                        |> ProgramTest.ensureBrowserUrl (Expect.equal (fileUrl "src/other.ts"))
                        |> pressKeys [ "p" ]
                        |> ProgramTest.expectBrowserUrl (Expect.equal (fileUrl "src/greet.ts"))
            , test "x collapses and expands the selected file" <|
                \() ->
                    greetingReview
                        |> pressKeys [ "x" ]
                        |> ProgramTest.ensureView (panelExpanded "src/greet.ts" "false")
                        |> pressKeys [ "x" ]
                        |> ProgramTest.expectView (panelExpanded "src/greet.ts" "true")
            , test "u switches between split and unified diffs" <|
                \() ->
                    greetingReview
                        |> ProgramTest.ensureViewHas [ class "split-diff" ]
                        |> pressKeys [ "u" ]
                        |> ProgramTest.expectViewHas [ class "unified-diff" ]
            , test "? lists the shortcuts and Escape closes them" <|
                \() ->
                    greetingReview
                        |> pressKeys [ "?" ]
                        |> ProgramTest.ensureViewHas [ class "keyboard-help", text "Next hunk", text "Go to the repository's code" ]
                        |> pressKeys [ "Escape" ]
                        |> ProgramTest.expectViewHasNot [ class "keyboard-help" ]
            , test "g c opens the repository's code" <|
                \() ->
                    greetingReview
                        |> pressKeys [ "g", "c" ]
                        |> ProgramTest.expectBrowserUrl (Expect.equal "http://localhost:8787/example/hunker")
            , test "/ reveals a hidden top bar to type a GitHub URL" <|
                \() ->
                    greetingReview
                        |> ProgramTest.update (Main.ChangedTopBar Settings.Collapsed)
                        |> ProgramTest.ensureViewHasNot [ attribute (Html.Attributes.id "github-location") ]
                        |> pressKeys [ "/" ]
                        |> ProgramTest.expectViewHas [ attribute (Html.Attributes.id "github-location") ]
            ]
        ]


greetingReview : ProgramTest.ProgramTest Main.Model Main.Msg (AppEffect.Effect Main.Msg)
greetingReview =
    startedAt "/example/hunker/pull/42/files/src/greet.ts"
        |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
        |> ProgramTest.simulateHttpOk "GET" reviewRequest reviewJson


pressKeys : List String -> ProgramTest.ProgramTest Main.Model Main.Msg effect -> ProgramTest.ProgramTest Main.Model Main.Msg effect
pressKeys keys program =
    List.foldl (Main.PressedKey >> ProgramTest.update) program keys


fileUrl : String -> String
fileUrl path =
    "http://localhost:8787/example/hunker/pull/42/files/" ++ path


{-| A full-diff pull request with one file of each group the tests need.
-}
rolesReview : ProgramTest.ProgramTest Main.Model Main.Msg (AppEffect.Effect Main.Msg)
rolesReview =
    startedAt "/example/hunker/pull/42/files"
        |> ProgramTest.simulateHttpOk "GET" "/api/settings" settingsJson
        |> ProgramTest.simulateHttpOk "GET" reviewRequest rolesReviewJson
        |> ProgramTest.update (reviewSetting (Settings.SetReviewScope Settings.FullDiff))


panelExpanded : String -> String -> Query.Single msg -> Expect.Expectation
panelExpanded path expanded =
    Query.find [ attribute (Html.Attributes.id (DiffPanel.fileAnchor path)) ]
        >> Query.find [ class "file-header-main" ]
        >> Query.has [ attribute (Html.Attributes.attribute "aria-expanded" expanded) ]


hunksCollapsed : String -> Int -> Query.Single msg -> Expect.Expectation
hunksCollapsed path count =
    Query.find [ attribute (Html.Attributes.id (DiffPanel.fileAnchor path)) ]
        >> Query.findAll [ class "hunk-header", attribute (Html.Attributes.attribute "aria-expanded" "false") ]
        >> Query.count (Expect.equal count)


rolesReviewJson : String
rolesReviewJson =
    let
        file path role patch =
            Encode.object
                [ ( "path", Encode.string path )
                , ( "diffAnchor", Encode.string "diff-test" )
                , ( "status", Encode.string "modified" )
                , ( "additions", Encode.int 2 )
                , ( "deletions", Encode.int 2 )
                , ( "patch", Encode.string patch )
                , ( "role", Encode.string role )
                ]
    in
    Encode.encode 0 <|
        Encode.object
            [ ( "title", Encode.string "Classify review files" )
            , ( "descriptionHtml", Encode.null )
            , ( "author", Encode.string "agent" )
            , ( "base", Encode.string "main" )
            , ( "head", Encode.string "feature/roles" )
            , ( "files"
              , Encode.list identity
                    [ file "Cargo.lock" "lockfile" "@@ -3 +3 @@\n-version = \"1.0.200\"\n+version = \"1.0.210\""
                    , file "src/lib.rs" "source" "@@ -1 +1 @@\n-fn a() {}\n+fn a() { 1 }\n@@ -5 +5 @@\n-    fn t() {}\n+    fn t() { 2 }"
                    , file "src/lib.test.ts" "test" "@@ -1 +1 @@\n-it(\"a\");\n+it(\"b\");"
                    ]
              )
            , ( "revision"
              , Encode.object
                    [ ( "baseOid", Encode.string "1111111111111111111111111111111111111111" )
                    , ( "headOid", Encode.string "2222222222222222222222222222222222222222" )
                    , ( "headRef", Encode.string "feature/roles" )
                    ]
              )
            , ( "source", Encode.object [ ( "_tag", Encode.string "GitHub" ) ] )
            ]


rolesAnalysisJson : String
rolesAnalysisJson =
    let
        disabled_ =
            Encode.object [ ( "_tag", Encode.string "Disabled" ) ]

        analysis path hunks dependencies =
            Encode.object
                [ ( "path", Encode.string path )
                , ( "semantic", disabled_ )
                , ( "syntax", disabled_ )
                , ( "wordDiff", disabled_ )
                , ( "hunks", hunks )
                , ( "dependencies", dependencies )
                ]

        complete value =
            Encode.object [ ( "_tag", Encode.string "Complete" ), ( "value", value ) ]
    in
    Encode.encode 0 <|
        Encode.object
            [ ( "files"
              , Encode.list identity
                    [ analysis "src/lib.rs"
                        (complete
                            (Encode.list identity
                                [ Encode.object
                                    [ ( "oldStart", Encode.int 5 )
                                    , ( "newStart", Encode.int 5 )
                                    , ( "functions", Encode.list identity [] )
                                    , ( "kind", Encode.object [ ( "_tag", Encode.string "Tests" ) ] )
                                    ]
                                ]
                            )
                        )
                        disabled_
                    , analysis "Cargo.lock"
                        disabled_
                        (complete
                            (Encode.list identity
                                [ Encode.object
                                    [ ( "_tag", Encode.string "Updated" )
                                    , ( "name", Encode.string "serde" )
                                    , ( "from", Encode.list Encode.string [ "1.0.200" ] )
                                    , ( "to", Encode.list Encode.string [ "1.0.210" ] )
                                    ]
                                ]
                            )
                        )
                    ]
              )
            , ( "navigation", Encode.object [ ( "edits", Encode.list identity [] ), ( "symbols", Encode.list identity [] ), ( "references", Encode.object [] ), ( "groups", Encode.list identity [] ) ] )
            , ( "moves", Encode.list identity [] )
            ]


started : ProgramTest.ProgramTest Main.Model Main.Msg (AppEffect.Effect Main.Msg)
started =
    startedAt "/"


startedAt : String -> ProgramTest.ProgramTest Main.Model Main.Msg (AppEffect.Effect Main.Msg)
startedAt path =
    ProgramTest.createApplication
        { init = Main.init
        , onUrlChange = Main.UrlChanged
        , onUrlRequest = Main.LinkClicked
        , update = Main.update
        , view = Main.view
        }
        |> ProgramTest.withBaseUrl ("http://localhost:8787" ++ path)
        |> ProgramTest.withSimulatedEffects simulateEffect
        |> ProgramTest.start ()


settled : Result msg msg -> msg
settled result =
    case result of
        Ok message ->
            message

        Err message ->
            message


reviewSetting : Settings.Change -> Main.Msg
reviewSetting change =
    Main.ReviewMsg (Review.ReadyMsg (Review.ChangedSetting change))


{-| Interprets the real `Hunker.Effect` ADT, including request bodies and the
shared response decoding.
-}
simulateEffect : AppEffect.Effect msg -> ProgramTest.SimulatedEffect msg
simulateEffect effect =
    case effect of
        AppEffect.None ->
            SimulatedCmd.none

        AppEffect.Batch effects ->
            SimulatedCmd.batch (List.map simulateEffect effects)

        AppEffect.Request request ->
            SimulatedHttp.request
                { method = AppEffect.methodName request.method
                , url = request.url
                , body =
                    case request.body of
                        AppEffect.EmptyBody ->
                            SimulatedHttp.emptyBody

                        AppEffect.JsonBody value ->
                            SimulatedHttp.jsonBody value
                , headers = []
                , expect = SimulatedHttp.expectStringResponse settled (AppEffect.responseToMessage request >> Ok)
                , timeout = Nothing
                , tracker = Nothing
                }

        AppEffect.PushUrl url ->
            SimulatedNavigation.pushUrl url

        AppEffect.ReplaceUrl url ->
            SimulatedNavigation.replaceUrl url

        AppEffect.LoadExternal url ->
            SimulatedNavigation.load url

        AppEffect.OpenTab _ ->
            SimulatedCmd.none

        AppEffect.Focus _ message ->
            SimulatedTask.perform identity (SimulatedTask.succeed message)

        AppEffect.ScrollIntoView _ ->
            SimulatedCmd.none

        AppEffect.ResetViewport message ->
            SimulatedTask.perform identity (SimulatedTask.succeed message)

        AppEffect.After milliseconds message ->
            SimulatedTask.perform (always message) (SimulatedProcess.sleep milliseconds)


aiSettingsJson : String
aiSettingsJson =
    String.replace "\"highlightModel\":null" "\"highlightModel\":\"qwen3.5:2b\"" settingsJson


settingsJson : String
settingsJson =
    """{"settings":{"repositoriesRoot":"~/src","cacheRoot":"/tmp/hunker/repositories","reviewScope":"file","viewMode":"split","ignoreWhitespace":true,"semantic":true,"collapseTestHunks":true,"collapseImportHunks":true,"collapseFormatting":true,"collapseMoves":true,"highlightModel":null,"inlineDiffMode":"token","syntaxHighlighting":true,"diffColors":true,"collapsedRoles":["test","fixture","snapshot","lockfile","generated","vendored"],"sidebarCollapsed":false,"showGitHubReviews":true,"topBarCollapsed":false},"configPath":"/tmp/hunker/settings.json"}"""


settingsSemanticOffJson : String
settingsSemanticOffJson =
    """{"settings":{"repositoriesRoot":"~/src","cacheRoot":"/tmp/hunker/repositories","reviewScope":"file","viewMode":"split","ignoreWhitespace":true,"semantic":false,"collapseTestHunks":true,"collapseImportHunks":true,"collapseFormatting":true,"collapseMoves":true,"highlightModel":null,"inlineDiffMode":"token","syntaxHighlighting":true,"diffColors":true,"collapsedRoles":["test","fixture","snapshot","lockfile","generated","vendored"],"sidebarCollapsed":false,"showGitHubReviews":true,"topBarCollapsed":false},"configPath":"/tmp/hunker/settings.json"}"""


settingsSemanticAndWhitespaceOffJson : String
settingsSemanticAndWhitespaceOffJson =
    """{"settings":{"repositoriesRoot":"~/src","cacheRoot":"/tmp/hunker/repositories","reviewScope":"file","viewMode":"split","ignoreWhitespace":false,"semantic":false,"collapseTestHunks":true,"collapseImportHunks":true,"collapseFormatting":true,"collapseMoves":true,"highlightModel":null,"inlineDiffMode":"token","syntaxHighlighting":true,"diffColors":true,"collapsedRoles":["test","fixture","snapshot","lockfile","generated","vendored"],"sidebarCollapsed":false,"showGitHubReviews":true,"topBarCollapsed":false},"configPath":"/tmp/hunker/settings.json"}"""


repositoriesJson : String
repositoriesJson =
    """{"configuredRoot":"/Users/mohamed/src","temporaryRoot":"/tmp/hunker/repositories","repositories":[{"owner":"sharno","name":"hunker","path":"/Users/mohamed/src/hunker","source":"configured"}]}"""


repositoryFilesJson : String
repositoryFilesJson =
    """{"files":[{"path":"README.md","size":10}]}"""


repositoryOid : String
repositoryOid =
    "2222222222222222222222222222222222222222"


repositoryFilesRequest : String
repositoryFilesRequest =
    "/api/repository/files?repository=sharno%2Fhunker&oid=" ++ repositoryOid


featureOid : String
featureOid =
    "3333333333333333333333333333333333333333"


featureFilesRequest : String
featureFilesRequest =
    "/api/repository/files?repository=sharno%2Fhunker&oid=" ++ featureOid


featureFilesJson : String
featureFilesJson =
    """{"files":[{"path":"feature.txt","size":12}]}"""


repositoryFileRequest : String
repositoryFileRequest =
    "/api/repository/file?repository=sharno%2Fhunker&oid=" ++ repositoryOid ++ "&path=README.md"


repositoryFileJson : String
repositoryFileJson =
    Encode.encode 0 <|
        Encode.object
            [ ( "path", Encode.string "README.md" )
            , ( "content", Encode.string "# Local file contents\n" )
            , ( "truncated", Encode.bool False )
            , ( "presentation"
              , Encode.object
                    [ ( "_tag", Encode.string "Unsupported" )
                    , ( "reason", Encode.string "Markdown is not highlighted." )
                    ]
              )
            ]


repositoryCommitsJson : String
repositoryCommitsJson =
    """{"ref":"2222222222222222222222222222222222222222","history":"complete","commits":[{"sha":"1111111111111111111111111111111111111111","parents":[],"subject":"A stale commit","authorName":"Mohamed","authorEmail":"mohamed@example.com","authoredAt":1786320000000}]}"""


repositoryCommitsRequest : String
repositoryCommitsRequest =
    "/api/repository/commits?repository=sharno%2Fhunker&oid=" ++ repositoryOid


repositoryPullsJson : String
repositoryPullsJson =
    """{"state":"open","page":1,"hasMore":false,"pullRequests":[{"number":7,"title":"Remote pull request","author":"agent","avatarUrl":null,"status":"open","updatedAt":1786320000000,"base":"main","head":"feature","labels":[]}]}"""


sourceControlRequest : String
sourceControlRequest =
    "/api/repository/source-control?repository=sharno%2Fhunker"


sourceControlJson : Int -> String
sourceControlJson behind =
    sourceControlAt "main" repositoryOid behind


fetchRequest : String
fetchRequest =
    "/api/repository/fetch"


sourceControlAt : String -> String -> Int -> String
sourceControlAt branch oid behind =
    sourceControlWith branch
        oid
        behind
        (Encode.object
            [ ( "_tag", Encode.string "Current" )
            , ( "checkedAt", Encode.int 1 )
            ]
        )


remoteNotChecked : Encode.Value
remoteNotChecked =
    Encode.object [ ( "_tag", Encode.string "NotChecked" ) ]


sourceControlWith : String -> String -> Int -> Encode.Value -> String
sourceControlWith branch oid behind remote =
    Encode.encode 0 <|
        Encode.object
            [ ( "status"
              , Encode.object
                    [ ( "path", Encode.string "/Users/mohamed/src/hunker" )
                    , ( "checkout"
                      , Encode.object
                            [ ( "_tag", Encode.string "TrackingBranch" )
                            , ( "name", Encode.string branch )
                            , ( "oid", Encode.string oid )
                            , ( "upstream", Encode.string ("origin/" ++ branch) )
                            , ( "ahead", Encode.int 0 )
                            , ( "behind", Encode.int behind )
                            ]
                      )
                    , ( "branches"
                      , Encode.list identity
                            [ Encode.object
                                [ ( "name", Encode.string "main" )
                                , ( "presence", Encode.string "both" )
                                ]
                            , Encode.object
                                [ ( "name", Encode.string "feature" )
                                , ( "presence", Encode.string "both" )
                                ]
                            ]
                      )
                    , ( "changes"
                      , Encode.object
                            [ ( "staged", Encode.int 0 )
                            , ( "unstaged", Encode.int 0 )
                            , ( "untracked", Encode.int 0 )
                            ]
                      )
                    , ( "remote", remote )
                    ]
              )
            ]


headOid : String
headOid =
    "2222222222222222222222222222222222222222"


pullStatusRequest : String
pullStatusRequest =
    "/api/pull/status?url=https%3A%2F%2Fgithub.com%2Fexample%2Fhunker%2Fpull%2F42"


reviewRequest : String
reviewRequest =
    "/api/diff?url=https%3A%2F%2Fgithub.com%2Fexample%2Fhunker%2Fpull%2F42"


reviewJson : String
reviewJson =
    Encode.encode 0 <|
        Encode.object
            [ ( "title", Encode.string "Improve the greeting" )
            , ( "descriptionHtml", Encode.string "<h2>Summary</h2><p>Greet the <strong>reader</strong>.</p>" )
            , ( "author", Encode.string "agent" )
            , ( "base", Encode.string "main" )
            , ( "head", Encode.string "feature/greeting" )
            , ( "files"
              , Encode.list identity
                    [ Encode.object
                        [ ( "path", Encode.string "src/greet.ts" )
                        , ( "diffAnchor", Encode.string "diff-test" )
                        , ( "status", Encode.string "modified" )
                        , ( "additions", Encode.int 1 )
                        , ( "deletions", Encode.int 1 )
                        , ( "patch", Encode.string "@@ -1 +1 @@\n-const greeting = \"hi\";\n+const greeting = \"hello\";" )
                        , ( "role", Encode.string "source" )
                        ]
                    , Encode.object
                        [ ( "path", Encode.string "src/other.ts" )
                        , ( "diffAnchor", Encode.string "diff-test" )
                        , ( "status", Encode.string "modified" )
                        , ( "additions", Encode.int 1 )
                        , ( "deletions", Encode.int 1 )
                        , ( "patch", Encode.string "@@ -1 +1 @@\n-export const other = false;\n+export const other = true;" )
                        , ( "role", Encode.string "source" )
                        ]
                    ]
              )
            , ( "revision"
              , Encode.object
                    [ ( "baseOid", Encode.string "1111111111111111111111111111111111111111" )
                    , ( "headOid", Encode.string "2222222222222222222222222222222222222222" )
                    , ( "headRef", Encode.string "feature/greeting" )
                    ]
              )
            , ( "source", Encode.object [ ( "_tag", Encode.string "GitHub" ) ] )
            ]


analysisRequest : String
analysisRequest =
    "/api/analysis?url=https%3A%2F%2Fgithub.com%2Fexample%2Fhunker%2Fpull%2F42&baseOid=1111111111111111111111111111111111111111&headOid=2222222222222222222222222222222222222222&whitespace=ignore&semantic=enabled&testHunks=enabled&importHunks=enabled&formatting=enabled&moveHunks=enabled&syntax=enabled&inlineDiff=token"


highlightsRequest : String
highlightsRequest =
    String.replace "/api/analysis?" "/api/highlights?" analysisRequest


analysisJson : String
analysisJson =
    """{"files":[],"moves":[],"navigation":{"edits":[],"symbols":[],"references":{},"groups":[]}}"""


resolvedCommentsJson : String
resolvedCommentsJson =
    """{"comments":[{"id":7,"rootId":7,"reviewId":null,"path":"src/greet.ts","diffHunk":null,"bodyText":"This thread is resolved.","bodyHtml":"<p>This <strong>thread</strong> is resolved.</p>","author":"reviewer","avatarUrl":null,"htmlUrl":"https://github.com/example/hunker/pull/42#discussion_r7","createdAt":1786104000000,"anchor":{"_tag":"Current","line":1,"side":"RIGHT"},"resolved":true,"viewerDidAuthor":true}]}"""
