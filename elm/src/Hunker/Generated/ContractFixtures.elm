module Hunker.Generated.ContractFixtures exposing (activity, analysisSnapshot, definitionCandidates, definitionJump, highlights, pullCommits, pullStatus, pullStatusAutoMerge, pullStatusClosed, pullStatusHeldByRule, pullStatusMerged, pullStatusQueued, pullStatusReadOnly, pullStatusWaiting, repositoryCommits, repositoryPulls, reviewComments, reviewDocument, reviewRequests, reviewerCandidates, revisionBehind, settingsDocument, sourceControl, sourceControlNotChecked, threadStatus, updateAvailable, updateCurrent, updateHomebrew, updateManual, updateRestarting, viewResult)


definitionJump : String
definitionJump =
    "{\"_tag\":\"Jump\",\"target\":{\"path\":\"src/lib.rs\",\"line\":12,\"signature\":\"fn compute() {\"}}"


definitionCandidates : String
definitionCandidates =
    "{\"_tag\":\"Candidates\",\"name\":\"compute\",\"targets\":[{\"path\":\"src/lib.rs\",\"line\":12,\"signature\":\"fn compute() {\"}]}"


updateCurrent : String
updateCurrent =
    "{\"status\":\"current\",\"current\":\"1.0.0\"}"


updateAvailable : String
updateAvailable =
    "{\"status\":\"available\",\"current\":\"1.0.0\",\"latest\":\"1.1.0\",\"method\":\"binary\"}"


updateHomebrew : String
updateHomebrew =
    "{\"status\":\"available\",\"current\":\"1.0.0\",\"latest\":\"1.1.0\",\"method\":\"homebrew\"}"


updateManual : String
updateManual =
    "{\"status\":\"available\",\"current\":\"1.0.0\",\"latest\":\"1.1.0\",\"method\":\"manual\"}"


updateRestarting : String
updateRestarting =
    "{\"status\":\"restarting\",\"latest\":\"1.1.0\"}"


analysisSnapshot : String
analysisSnapshot =
    "{\"navigation\":{\"symbols\":[{\"name\":\"run\",\"label\":\"run\",\"kind\":\"Function\",\"location\":{\"path\":\"src/main.rs\",\"side\":\"New\",\"line\":36},\"signals\":[{\"_tag\":\"SignatureChanged\"}],\"declaration\":{\"header\":\"fn run()\",\"previous\":\"fn run(x: i32)\",\"firstLine\":36,\"lastLine\":39}}],\"edits\":[{\"location\":{\"path\":\"values.yaml\",\"side\":\"New\",\"line\":7},\"before\":\"version: 1\",\"after\":\"version: 2\"}],\"references\":{\"run\":[{\"kind\":\"Call\",\"location\":{\"path\":\"src/main.rs\",\"side\":\"New\",\"line\":36},\"preview\":\"run()\"},{\"kind\":\"Test\",\"location\":{\"path\":\"src/main.rs\",\"side\":\"New\",\"line\":36},\"preview\":\"run()\"},{\"kind\":\"Definition\",\"location\":{\"path\":\"src/main.rs\",\"side\":\"New\",\"line\":36},\"preview\":\"run()\"},{\"kind\":\"Reference\",\"location\":{\"path\":\"src/main.rs\",\"side\":\"New\",\"line\":36},\"preview\":\"run()\"}]},\"groups\":[{\"pattern\":\"old → run\",\"matches\":[{\"kind\":\"Call\",\"location\":{\"path\":\"src/main.rs\",\"side\":\"New\",\"line\":36},\"preview\":\"run()\"},{\"kind\":\"Call\",\"location\":{\"path\":\"src/main.rs\",\"side\":\"New\",\"line\":36},\"preview\":\"run()\"}],\"exceptions\":[{\"kind\":\"Reference\",\"location\":{\"path\":\"src/main.rs\",\"side\":\"New\",\"line\":36},\"preview\":\"run()\"}]}]},\"files\":[{\"path\":\"src/main.rs\",\"semantic\":{\"_tag\":\"Complete\",\"value\":{\"_tag\":\"Parsed\",\"language\":\"Rust\",\"semanticEqual\":false,\"changes\":[{\"_tag\":\"Renamed\",\"kind\":\"function_item\",\"oldLabel\":\"before\",\"newLabel\":\"after\",\"oldRange\":{\"startLine\":1,\"endLine\":3,\"startColumn\":1,\"endColumn\":2},\"newRange\":{\"startLine\":1,\"endLine\":3,\"startColumn\":1,\"endColumn\":2}}]}},\"syntax\":{\"_tag\":\"Complete\",\"value\":{\"old\":{\"_tag\":\"Unsupported\",\"reason\":\"Syntax highlighting is unavailable for this language.\"},\"new\":{\"_tag\":\"Unsupported\",\"reason\":\"Syntax highlighting is unavailable for this language.\"}}},\"wordDiff\":{\"_tag\":\"Complete\",\"value\":{\"old\":[{\"line\":1,\"ranges\":[{\"start\":0,\"end\":3}]}],\"new\":[{\"line\":1,\"ranges\":[{\"start\":0,\"end\":3}]}]}},\"hunks\":{\"_tag\":\"Complete\",\"value\":[{\"oldStart\":1,\"newStart\":1,\"kind\":{\"_tag\":\"Imports\",\"added\":2,\"removed\":1},\"functions\":[]},{\"oldStart\":20,\"newStart\":21,\"kind\":{\"_tag\":\"Tests\"},\"functions\":[]},{\"oldStart\":30,\"newStart\":31,\"kind\":{\"_tag\":\"Formatting\"},\"functions\":[]},{\"oldStart\":35,\"newStart\":36,\"kind\":{\"_tag\":\"Code\"},\"functions\":[{\"label\":\"run\",\"side\":\"New\",\"line\":36,\"signals\":[{\"_tag\":\"Added\",\"construct\":\"Unsafe\",\"count\":1},{\"_tag\":\"Added\",\"construct\":\"Panic\",\"count\":1},{\"_tag\":\"Added\",\"construct\":\"Unwrap\",\"count\":2},{\"_tag\":\"Added\",\"construct\":\"NonNull\",\"count\":1},{\"_tag\":\"Removed\",\"construct\":\"Catch\",\"count\":1},{\"_tag\":\"Added\",\"construct\":\"Lock\",\"count\":1},{\"_tag\":\"VisibilityChanged\",\"from\":\"Public\",\"to\":\"Restricted\"},{\"_tag\":\"VisibilityChanged\",\"from\":\"Restricted\",\"to\":\"Private\"},{\"_tag\":\"SignatureChanged\"}]}]},{\"oldStart\":40,\"newStart\":41,\"kind\":{\"_tag\":\"Moved\",\"path\":\"src/a.rs\"},\"functions\":[]}]},\"dependencies\":{\"_tag\":\"Skipped\",\"reason\":\"This file is not a lockfile Hunker can read.\"}},{\"path\":\"Cargo.lock\",\"semantic\":{\"_tag\":\"Disabled\"},\"syntax\":{\"_tag\":\"Disabled\"},\"wordDiff\":{\"_tag\":\"Disabled\"},\"hunks\":{\"_tag\":\"Disabled\"},\"dependencies\":{\"_tag\":\"Complete\",\"value\":[{\"_tag\":\"Updated\",\"name\":\"serde\",\"from\":[\"1.0.200\"],\"to\":[\"1.0.210\"]},{\"_tag\":\"Added\",\"name\":\"tokio-util\",\"versions\":[\"0.7.0\"]},{\"_tag\":\"Removed\",\"name\":\"old\",\"versions\":[\"0.1.0\"]}]}}],\"moves\":[{\"fromPath\":\"src/a.rs\",\"toPath\":\"src/b.rs\",\"fromLine\":1,\"toLine\":4,\"fromLineCount\":3,\"toLineCount\":3,\"preview\":\"fn moved() {\",\"kind\":\"function_item\",\"label\":\"moved\",\"match\":\"exact\"},{\"fromPath\":\"src/a.rs\",\"toPath\":\"src/main.rs\",\"fromLine\":12,\"toLine\":36,\"fromLineCount\":1,\"toLineCount\":1,\"preview\":\"fn run() { a(); }\",\"kind\":\"function_item\",\"label\":\"run\",\"match\":\"changed\",\"patch\":\"@@ -1 +1 @@\\n-fn run() { a(); }\\n+fn run() { b(); }\\n\"}]}"


highlights : String
highlights =
    "{\"sampled\":2,\"eligible\":3,\"items\":[{\"label\":\"run\",\"location\":{\"path\":\"src/main.rs\",\"side\":\"New\",\"line\":4},\"change\":\"let guard = writer.lock();\",\"summary\":\"The writer now acquires a lock.\"}]}"


pullCommits : String
pullCommits =
    "{\"commits\":[{\"sha\":\"4444444444444444444444444444444444444444\",\"message\":\"Type the boundary\",\"author\":\"agent\",\"avatarUrl\":null,\"authoredAt\":1786363200000,\"htmlUrl\":\"https://github.com/acme/hunker/commit/4444444444444444444444444444444444444444\"}]}"


pullStatus : String
pullStatus =
    "{\"merge\":{\"_tag\":\"Open\",\"readiness\":{\"_tag\":\"Ready\"},\"landing\":{\"_tag\":\"Merge\",\"methods\":[\"SQUASH\",\"REBASE\"]}},\"access\":\"Write\",\"reviewers\":[{\"name\":{\"_tag\":\"User\",\"login\":\"ada\"},\"state\":\"Approved\"},{\"name\":{\"_tag\":\"User\",\"login\":\"grace\"},\"state\":\"ChangesRequested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"linus\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Bot\",\"login\":\"review-bot\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Team\",\"slug\":\"acme/platform\"},\"state\":\"Requested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"ken\"},\"state\":\"Dismissed\"}],\"approval\":{\"_tag\":\"Allowed\"},\"stack\":{\"trunk\":\"main\",\"pulls\":[{\"number\":41,\"title\":\"Decode the boundary\",\"stage\":\"Open\"},{\"number\":42,\"title\":\"Type the boundary\",\"stage\":\"Open\"},{\"number\":43,\"title\":\"Render the boundary\",\"stage\":\"Draft\"}]}}"


pullStatusAutoMerge : String
pullStatusAutoMerge =
    "{\"merge\":{\"_tag\":\"AutoMergeEnabled\",\"method\":\"SQUASH\"},\"access\":\"Write\",\"reviewers\":[{\"name\":{\"_tag\":\"User\",\"login\":\"ada\"},\"state\":\"Approved\"},{\"name\":{\"_tag\":\"User\",\"login\":\"grace\"},\"state\":\"ChangesRequested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"linus\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Bot\",\"login\":\"review-bot\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Team\",\"slug\":\"acme/platform\"},\"state\":\"Requested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"ken\"},\"state\":\"Dismissed\"}],\"approval\":{\"_tag\":\"Allowed\"},\"stack\":{\"trunk\":\"main\",\"pulls\":[{\"number\":41,\"title\":\"Decode the boundary\",\"stage\":\"Open\"},{\"number\":42,\"title\":\"Type the boundary\",\"stage\":\"Open\"},{\"number\":43,\"title\":\"Render the boundary\",\"stage\":\"Draft\"}]}}"


pullStatusMerged : String
pullStatusMerged =
    "{\"merge\":{\"_tag\":\"Merged\"},\"access\":\"Write\",\"reviewers\":[{\"name\":{\"_tag\":\"User\",\"login\":\"ada\"},\"state\":\"Approved\"},{\"name\":{\"_tag\":\"User\",\"login\":\"grace\"},\"state\":\"ChangesRequested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"linus\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Bot\",\"login\":\"review-bot\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Team\",\"slug\":\"acme/platform\"},\"state\":\"Requested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"ken\"},\"state\":\"Dismissed\"}],\"approval\":{\"_tag\":\"Unavailable\",\"reason\":\"Merged\"},\"stack\":{\"trunk\":\"main\",\"pulls\":[{\"number\":41,\"title\":\"Decode the boundary\",\"stage\":\"Open\"},{\"number\":42,\"title\":\"Type the boundary\",\"stage\":\"Open\"},{\"number\":43,\"title\":\"Render the boundary\",\"stage\":\"Draft\"}]}}"


pullStatusQueued : String
pullStatusQueued =
    "{\"merge\":{\"_tag\":\"Queued\",\"position\":2},\"access\":\"Write\",\"reviewers\":[{\"name\":{\"_tag\":\"User\",\"login\":\"ada\"},\"state\":\"Approved\"},{\"name\":{\"_tag\":\"User\",\"login\":\"grace\"},\"state\":\"ChangesRequested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"linus\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Bot\",\"login\":\"review-bot\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Team\",\"slug\":\"acme/platform\"},\"state\":\"Requested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"ken\"},\"state\":\"Dismissed\"}],\"approval\":{\"_tag\":\"Unavailable\",\"reason\":\"Queued\"},\"stack\":{\"trunk\":\"main\",\"pulls\":[{\"number\":41,\"title\":\"Decode the boundary\",\"stage\":\"Open\"},{\"number\":42,\"title\":\"Type the boundary\",\"stage\":\"Open\"},{\"number\":43,\"title\":\"Render the boundary\",\"stage\":\"Draft\"}]}}"


pullStatusReadOnly : String
pullStatusReadOnly =
    "{\"merge\":{\"_tag\":\"Open\",\"readiness\":{\"_tag\":\"Blocked\",\"by\":[\"ChangesRequested\",\"ChecksPending\"]},\"landing\":{\"_tag\":\"Unavailable\"}},\"access\":\"ReadOnly\",\"reviewers\":[{\"name\":{\"_tag\":\"User\",\"login\":\"ada\"},\"state\":\"Approved\"},{\"name\":{\"_tag\":\"User\",\"login\":\"grace\"},\"state\":\"ChangesRequested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"linus\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Bot\",\"login\":\"review-bot\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Team\",\"slug\":\"acme/platform\"},\"state\":\"Requested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"ken\"},\"state\":\"Dismissed\"}],\"approval\":{\"_tag\":\"Unavailable\",\"reason\":\"OwnPullRequest\"},\"stack\":{\"trunk\":\"main\",\"pulls\":[{\"number\":41,\"title\":\"Decode the boundary\",\"stage\":\"Open\"},{\"number\":42,\"title\":\"Type the boundary\",\"stage\":\"Open\"},{\"number\":43,\"title\":\"Render the boundary\",\"stage\":\"Draft\"}]}}"


pullStatusWaiting : String
pullStatusWaiting =
    "{\"merge\":{\"_tag\":\"Open\",\"readiness\":{\"_tag\":\"Blocked\",\"by\":[\"ReviewRequired\",\"ChecksFailing\"]},\"landing\":{\"_tag\":\"EnqueueWhenReady\"}},\"access\":\"Write\",\"reviewers\":[{\"name\":{\"_tag\":\"User\",\"login\":\"ada\"},\"state\":\"Approved\"},{\"name\":{\"_tag\":\"User\",\"login\":\"grace\"},\"state\":\"ChangesRequested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"linus\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Bot\",\"login\":\"review-bot\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Team\",\"slug\":\"acme/platform\"},\"state\":\"Requested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"ken\"},\"state\":\"Dismissed\"}],\"approval\":{\"_tag\":\"Unavailable\",\"reason\":\"AlreadyApproved\"},\"stack\":{\"trunk\":\"main\",\"pulls\":[{\"number\":41,\"title\":\"Decode the boundary\",\"stage\":\"Open\"},{\"number\":42,\"title\":\"Type the boundary\",\"stage\":\"Open\"},{\"number\":43,\"title\":\"Render the boundary\",\"stage\":\"Draft\"}]}}"


pullStatusHeldByRule : String
pullStatusHeldByRule =
    "{\"merge\":{\"_tag\":\"Open\",\"readiness\":{\"_tag\":\"Blocked\",\"by\":[\"BranchRule\"]},\"landing\":{\"_tag\":\"Unavailable\"}},\"access\":\"Write\",\"reviewers\":[{\"name\":{\"_tag\":\"User\",\"login\":\"ada\"},\"state\":\"Approved\"},{\"name\":{\"_tag\":\"User\",\"login\":\"grace\"},\"state\":\"ChangesRequested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"linus\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Bot\",\"login\":\"review-bot\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Team\",\"slug\":\"acme/platform\"},\"state\":\"Requested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"ken\"},\"state\":\"Dismissed\"}],\"approval\":{\"_tag\":\"Allowed\"},\"stack\":{\"trunk\":\"main\",\"pulls\":[{\"number\":41,\"title\":\"Decode the boundary\",\"stage\":\"Open\"},{\"number\":42,\"title\":\"Type the boundary\",\"stage\":\"Open\"},{\"number\":43,\"title\":\"Render the boundary\",\"stage\":\"Draft\"}]}}"


reviewerCandidates : String
reviewerCandidates =
    "{\"candidates\":[{\"reviewer\":{\"_tag\":\"User\",\"login\":\"grace\"},\"title\":\"Grace Hopper\",\"source\":\"Suggested\"},{\"reviewer\":{\"_tag\":\"User\",\"login\":\"linus\"},\"title\":null,\"source\":\"Match\"},{\"reviewer\":{\"_tag\":\"Team\",\"slug\":\"acme/web\"},\"title\":\"Web Team\",\"source\":\"YourTeam\"}]}"


pullStatusClosed : String
pullStatusClosed =
    "{\"merge\":{\"_tag\":\"Closed\"},\"access\":\"Write\",\"reviewers\":[{\"name\":{\"_tag\":\"User\",\"login\":\"ada\"},\"state\":\"Approved\"},{\"name\":{\"_tag\":\"User\",\"login\":\"grace\"},\"state\":\"ChangesRequested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"linus\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Bot\",\"login\":\"review-bot\"},\"state\":\"Commented\"},{\"name\":{\"_tag\":\"Team\",\"slug\":\"acme/platform\"},\"state\":\"Requested\"},{\"name\":{\"_tag\":\"User\",\"login\":\"ken\"},\"state\":\"Dismissed\"}],\"approval\":{\"_tag\":\"Unavailable\",\"reason\":\"Closed\"},\"stack\":{\"trunk\":\"main\",\"pulls\":[{\"number\":41,\"title\":\"Decode the boundary\",\"stage\":\"Open\"},{\"number\":42,\"title\":\"Type the boundary\",\"stage\":\"Open\"},{\"number\":43,\"title\":\"Render the boundary\",\"stage\":\"Draft\"}]}}"


repositoryCommits : String
repositoryCommits =
    "{\"ref\":\"2222222222222222222222222222222222222222\",\"history\":\"shallow\",\"commits\":[{\"sha\":\"2222222222222222222222222222222222222222\",\"parents\":[\"1111111111111111111111111111111111111111\"],\"authorName\":\"Ada\",\"authorEmail\":\"ada@example.com\",\"authoredAt\":1786363200000,\"subject\":\"Keep history typed\"}]}"


repositoryPulls : String
repositoryPulls =
    "{\"state\":\"open\",\"page\":1,\"hasMore\":false,\"pullRequests\":[{\"number\":42,\"title\":\"Keep contracts typed\",\"author\":\"agent\",\"avatarUrl\":\"https://avatars.example/agent\",\"status\":\"draft\",\"updatedAt\":1786363200000,\"base\":\"main\",\"head\":\"agent:typed-contracts\",\"labels\":[\"rust\",\"elm\"]},{\"number\":41,\"title\":\"Merged earlier\",\"author\":\"ghost\",\"avatarUrl\":null,\"status\":\"merged\",\"updatedAt\":1786276800000,\"base\":\"main\",\"head\":\"ghost:older\",\"labels\":[]}]}"


threadStatus : String
threadStatus =
    "{\"resolved\":true}"


viewResult : String
viewResult =
    "{\"viewed\":true}"


activity : String
activity =
    "{\"headOid\":\"2222222222222222222222222222222222222222\",\"lastReview\":\"1111111111111111111111111111111111111111\",\"files\":[{\"path\":\"a.rs\",\"viewerViewedState\":\"VIEWED\"},{\"path\":\"b.rs\",\"viewerViewedState\":\"DISMISSED\"},{\"path\":\"c.rs\",\"viewerViewedState\":\"UNVIEWED\"}],\"events\":[{\"author\":\"agent\",\"at\":1786363200000,\"_tag\":\"Action\",\"label\":\"requested a review\"},{\"author\":\"agent\",\"at\":1786363200000,\"_tag\":\"Comment\",\"bodyHtml\":\"<p>Please check</p>\",\"url\":\"https://github.com/acme/demo/pull/42#issuecomment-5\"},{\"author\":\"agent\",\"at\":1786363200000,\"_tag\":\"Commit\",\"oid\":\"1111111111111111111111111111111111111111\",\"title\":\"Fix\"},{\"author\":\"agent\",\"at\":1786363200000,\"_tag\":\"Review\",\"id\":7,\"bodyHtml\":\"<p>Looks good</p>\",\"state\":\"APPROVED\",\"url\":\"https://github.com/acme/demo/pull/42#pullrequestreview-7\"}],\"checks\":[{\"name\":\"Tests\",\"state\":\"SUCCESS\",\"url\":null}]}"


reviewComments : String
reviewComments =
    "{\"comments\":[{\"id\":7,\"rootId\":7,\"reviewId\":7,\"path\":\"src/main.rs\",\"diffHunk\":\"@@ -10,3 +10,3 @@ fn main() {\\n     let value = 1;\\n-    old(value);\\n+    new(value);\",\"bodyText\":\"Please keep this typed.\",\"bodyHtml\":\"<p>Please keep this typed.</p>\",\"author\":\"reviewer\",\"avatarUrl\":\"https://avatars.example/reviewer\",\"htmlUrl\":\"https://github.com/acme/hunker/pull/42#discussion_r7\",\"createdAt\":1786363200000,\"anchor\":{\"_tag\":\"Current\",\"line\":12,\"side\":\"RIGHT\"},\"resolved\":true,\"viewerDidAuthor\":false},{\"id\":8,\"rootId\":8,\"reviewId\":7,\"path\":\"src/main.rs\",\"diffHunk\":\"@@ -10,3 +10,3 @@ fn main() {\\n     let value = 1;\\n-    old(value);\\n+    new(value);\",\"bodyText\":\"Please keep this typed.\",\"bodyHtml\":\"<p>Please keep this typed.</p>\",\"author\":\"reviewer\",\"avatarUrl\":\"https://avatars.example/reviewer\",\"htmlUrl\":\"https://github.com/acme/hunker/pull/42#discussion_r8\",\"createdAt\":1786363200000,\"anchor\":{\"_tag\":\"Outdated\",\"originalLine\":3,\"originalSide\":\"LEFT\"},\"resolved\":false,\"viewerDidAuthor\":false},{\"id\":9,\"rootId\":9,\"reviewId\":7,\"path\":\"src/main.rs\",\"diffHunk\":null,\"bodyText\":\"Please keep this typed.\",\"bodyHtml\":\"<p>Please keep this typed.</p>\",\"author\":\"reviewer\",\"avatarUrl\":\"https://avatars.example/reviewer\",\"htmlUrl\":\"https://github.com/acme/hunker/pull/42#discussion_r9\",\"createdAt\":1786363200000,\"anchor\":{\"_tag\":\"File\"},\"resolved\":false,\"viewerDidAuthor\":false},{\"id\":10,\"rootId\":10,\"reviewId\":7,\"path\":\"src/main.rs\",\"diffHunk\":\"@@ -10,3 +10,3 @@ fn main() {\\n     let value = 1;\\n-    old(value);\\n+    new(value);\",\"bodyText\":\"Please keep this typed.\",\"bodyHtml\":\"<p>Please keep this typed.</p>\",\"author\":\"reviewer\",\"avatarUrl\":\"https://avatars.example/reviewer\",\"htmlUrl\":\"https://github.com/acme/hunker/pull/42#discussion_r10\",\"createdAt\":1786363200000,\"anchor\":{\"_tag\":\"CurrentRange\",\"startLine\":5,\"startSide\":\"LEFT\",\"line\":7,\"side\":\"RIGHT\"},\"resolved\":false,\"viewerDidAuthor\":false},{\"id\":11,\"rootId\":11,\"reviewId\":7,\"path\":\"src/main.rs\",\"diffHunk\":\"@@ -10,3 +10,3 @@ fn main() {\\n     let value = 1;\\n-    old(value);\\n+    new(value);\",\"bodyText\":\"Please keep this typed.\",\"bodyHtml\":\"<p>Please keep this typed.</p>\",\"author\":\"reviewer\",\"avatarUrl\":\"https://avatars.example/reviewer\",\"htmlUrl\":\"https://github.com/acme/hunker/pull/42#discussion_r11\",\"createdAt\":1786363200000,\"anchor\":{\"_tag\":\"OutdatedRange\",\"startLine\":8,\"startSide\":\"LEFT\",\"line\":10,\"side\":\"LEFT\"},\"resolved\":true,\"viewerDidAuthor\":false}]}"


reviewDocument : String
reviewDocument =
    "{\"title\":\"Keep Rust and Elm contracts aligned\",\"descriptionHtml\":\"<h2>Summary</h2><p>Verify <strong>typed</strong> fixtures.</p>\",\"author\":\"agent\",\"base\":\"main\",\"head\":\"typed-contracts\",\"files\":[{\"path\":\"src/main.rs\",\"diffAnchor\":\"diff-42cb6807ad74b3e201c5a7ca98b911c5fa08380e942be6e4ac5807f8377f87fc\",\"status\":\"modified\",\"additions\":1,\"deletions\":1,\"patch\":\"@@ -1 +1 @@\\n-old\\n+new\",\"role\":\"source\"},{\"path\":\"src/new.rs\",\"diffAnchor\":\"diff-92e94ba2b76c5351c5f5d26b5c78504ae00f27bc55707ec4cd21dce2f5c1a63b\",\"status\":\"renamed\",\"previousPath\":\"src/old.rs\",\"additions\":0,\"deletions\":0,\"patch\":\"\",\"role\":\"test\"}],\"revision\":{\"baseOid\":\"1111111111111111111111111111111111111111\",\"headOid\":\"2222222222222222222222222222222222222222\",\"headRef\":\"typed-contracts\"},\"source\":{\"_tag\":\"Local\",\"path\":\"/Users/example/src/hunker\"}}"


reviewRequests : String
reviewRequests =
    "{\"total\":1,\"pullRequests\":[{\"repository\":{\"nameWithOwner\":\"example/hunker\"},\"number\":42,\"title\":\"Improve the greeting\",\"isDraft\":false,\"author\":{\"login\":\"agent\"},\"reviewers\":[{\"_tag\":\"You\"},{\"_tag\":\"Team\",\"slug\":\"example/platform\"}],\"updatedAt\":1793197825000,\"additions\":12,\"deletions\":3,\"round\":{\"_tag\":\"Commits\",\"count\":2},\"ci\":\"SUCCESS\",\"unresolved\":1,\"moreThreads\":false,\"viewed\":3,\"total\":5,\"moreFiles\":false}]}"


revisionBehind : String
revisionBehind =
    "{\"source\":\"local\",\"path\":\"/Users/example/src/hunker\",\"checkedAt\":1786363200000,\"head\":{\"_tag\":\"Behind\",\"latestHeadOid\":\"3333333333333333333333333333333333333333\"}}"


settingsDocument : String
settingsDocument =
    "{\"settings\":{\"repositoriesRoot\":\"~/src\",\"cacheRoot\":\"/tmp/hunker/repositories\",\"reviewScope\":\"file\",\"viewMode\":\"split\",\"ignoreWhitespace\":true,\"semantic\":true,\"syntaxHighlighting\":true,\"collapseTestHunks\":true,\"collapseImportHunks\":true,\"collapseFormatting\":true,\"collapseMoves\":true,\"diffColors\":true,\"collapsedRoles\":[\"test\",\"fixture\",\"snapshot\",\"lockfile\",\"generated\",\"vendored\"],\"inlineDiffMode\":\"token\",\"highlightModel\":null,\"sidebarCollapsed\":false,\"showGitHubReviews\":true,\"topBarCollapsed\":false},\"configPath\":\"/tmp/hunker/settings.json\"}"


sourceControl : String
sourceControl =
    "{\"status\":{\"path\":\"/Users/example/src/hunker\",\"checkout\":{\"_tag\":\"TrackingBranch\",\"name\":\"main\",\"oid\":\"2222222222222222222222222222222222222222\",\"upstream\":\"origin/main\",\"ahead\":1,\"behind\":2},\"branches\":[{\"name\":\"main\",\"presence\":\"both\"},{\"name\":\"feature/remote-only\",\"presence\":\"remote\"}],\"changes\":{\"staged\":1,\"unstaged\":2,\"untracked\":3},\"remote\":{\"_tag\":\"Unavailable\",\"checkedAt\":1786363200000,\"error\":\"Could not resolve host\"}}}"


sourceControlNotChecked : String
sourceControlNotChecked =
    "{\"status\":{\"path\":\"/Users/example/src/hunker\",\"checkout\":{\"_tag\":\"TrackingBranch\",\"name\":\"main\",\"oid\":\"2222222222222222222222222222222222222222\",\"upstream\":\"origin/main\",\"ahead\":1,\"behind\":2},\"branches\":[{\"name\":\"main\",\"presence\":\"both\"},{\"name\":\"feature/remote-only\",\"presence\":\"remote\"}],\"changes\":{\"staged\":1,\"unstaged\":2,\"untracked\":3},\"remote\":{\"_tag\":\"NotChecked\"}}}"
