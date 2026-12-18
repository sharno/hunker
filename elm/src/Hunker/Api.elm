module Hunker.Api exposing
    ( FileRequest
    , InlineComment
    , changeReviewers
    , checkRevision
    , checkUpdates
    , cloneRepository
    , fetchActivity
    , fetchAnalysis
    , fetchCommits
    , fetchDefinition
    , fetchFullFile
    , fetchPullStatus
    , fetchRemote
    , fetchRepositoryCommits
    , fetchRepositoryDefinition
    , fetchRepositoryFile
    , fetchRepositoryFiles
    , fetchRepositoryPulls
    , fetchReview
    , fetchReviewComments
    , fetchReviewRequests
    , fetchReviewerCandidates
    , generateHighlights
    , installUpdate
    , land
    , listRepositories
    , loadSettings
    , postInlineComment
    , postReply
    , pullRepository
    , runningVersion
    , saveSettings
    , searchRepository
    , setResolution
    , setViewed
    , sourceControl
    , submitReview
    , switchBranch
    )

import Hunker.ApiError exposing (ApiError)
import Hunker.Diff as Diff
import Hunker.Domain.Activity as Activity exposing (Resolution(..))
import Hunker.Domain.Definition as Definition
import Hunker.Domain.Git as Git exposing (BranchName, Oid, RepositoryId)
import Hunker.Domain.Landing as Landing exposing (Candidate, MergeAction, PullStatus, ReviewerChange)
import Hunker.Domain.Repository as Repository exposing (PullRequestState, RepositoryRoot, SearchMode)
import Hunker.Domain.Review as Review exposing (ReviewAction, ReviewRevision)
import Hunker.Domain.ReviewRequests as ReviewRequests
import Hunker.Domain.Settings as Settings exposing (AnalysisOptions, Feature(..), Whitespace(..))
import Hunker.Domain.Updates as Updates
import Hunker.Effect as Effect exposing (Effect, Method(..))
import Hunker.Repository.Revision as Revision exposing (Revision)
import Hunker.Review.Highlights as Highlights
import Hunker.Route as Route exposing (PullRequestRef)
import Hunker.Target as Target
import Json.Decode as Decode exposing (Decoder)
import Json.Encode as Encode
import Url.Builder exposing (QueryParameter, string)


get : List String -> List QueryParameter -> Decoder a -> (a -> msg) -> (ApiError -> msg) -> Effect msg
get path query decoder succeeded failed =
    Effect.get (Url.Builder.absolute ("api" :: path) query) (Decode.map succeeded decoder) failed


send : Method -> List String -> List ( String, Encode.Value ) -> Decoder a -> (a -> msg) -> (ApiError -> msg) -> Effect msg
send method path body decoder succeeded failed =
    Effect.send method (Url.Builder.absolute ("api" :: path) []) (Encode.object body) (Decode.map succeeded decoder) failed


repositoryParameter : RepositoryId -> QueryParameter
repositoryParameter repository =
    string "repository" (Git.repositoryToString repository)


revisionParameters : Revision -> List QueryParameter
revisionParameters revision =
    [ repositoryParameter (Revision.repository revision)
    , string "oid" (Git.oidToString (Revision.oid revision))
    ]


pullParameter : PullRequestRef -> QueryParameter
pullParameter pull =
    string "url" (Route.pullRequestUrl pull)


checkUpdates : Bool -> (Updates.Report -> msg) -> (ApiError -> msg) -> Effect msg
checkUpdates refresh =
    get [ "updates" ]
        (if refresh then
            [ string "refresh" "true" ]

         else
            []
        )
        Updates.decoder


installUpdate : Updates.Version -> (Updates.Report -> msg) -> (ApiError -> msg) -> Effect msg
installUpdate version =
    send Post [ "updates" ] [ ( "version", Encode.string (Updates.toString version) ) ] Updates.decoder


runningVersion : (Updates.Version -> msg) -> (ApiError -> msg) -> Effect msg
runningVersion =
    get [ "about" ] [] (Decode.field "version" Updates.versionDecoder)



-- SETTINGS


loadSettings : (Settings.SettingsDocument -> msg) -> (ApiError -> msg) -> Effect msg
loadSettings =
    get [ "settings" ] [] Settings.documentDecoder


saveSettings : Settings.Settings -> (Settings.SettingsDocument -> msg) -> (ApiError -> msg) -> Effect msg
saveSettings settings =
    send Put [ "settings" ] [ ( "settings", Settings.encode settings ) ] Settings.documentDecoder



-- REPOSITORIES


listRepositories : (Repository.RepositoryCatalog -> msg) -> (ApiError -> msg) -> Effect msg
listRepositories =
    get [ "repositories" ] [] Repository.catalogDecoder


fetchRepositoryFiles : Revision -> (List Repository.File -> msg) -> (ApiError -> msg) -> Effect msg
fetchRepositoryFiles revision =
    get [ "repository", "files" ] (revisionParameters revision) Repository.filesDecoder


fetchRepositoryCommits : Revision -> (Repository.Commits -> msg) -> (ApiError -> msg) -> Effect msg
fetchRepositoryCommits revision =
    get [ "repository", "commits" ] (revisionParameters revision) Repository.commitsDecoder


fetchReviewRequests : ReviewRequests.Scope -> (ReviewRequests.Inbox -> msg) -> (ApiError -> msg) -> Effect msg
fetchReviewRequests scope =
    get [ "review-requests" ] (ReviewRequests.scopeQuery scope) ReviewRequests.decoder


fetchRepositoryPulls : RepositoryId -> PullRequestState -> Int -> (Repository.PullRequestsPage -> msg) -> (ApiError -> msg) -> Effect msg
fetchRepositoryPulls repository state page =
    get [ "repository", "pulls" ]
        [ repositoryParameter repository
        , string "state" (Repository.pullRequestStateToString state)
        , Url.Builder.int "page" page
        ]
        Repository.pullRequestsDecoder


searchRepository : Revision -> String -> SearchMode -> (Repository.SearchResults -> msg) -> (ApiError -> msg) -> Effect msg
searchRepository revision query mode =
    get [ "repository", "search" ]
        (revisionParameters revision ++ [ string "query" query, string "mode" (Repository.searchModeToString mode) ])
        Repository.searchDecoder


fetchRepositoryDefinition : Revision -> Definition.Origin -> (Result ApiError Definition.Resolution -> msg) -> Effect msg
fetchRepositoryDefinition revision origin completed =
    get [ "repository", "definition" ]
        (revisionParameters revision ++ [ string "path" origin.path, Url.Builder.int "line" origin.line, Url.Builder.int "column" origin.column ])
        Definition.decoder
        (Ok >> completed)
        (Err >> completed)


fetchRepositoryFile : Revision -> String -> (Repository.FileContent -> msg) -> (ApiError -> msg) -> Effect msg
fetchRepositoryFile revision path =
    get [ "repository", "file" ] (revisionParameters revision ++ [ string "path" path ]) Repository.fileContentDecoder


cloneRepository : RepositoryId -> RepositoryRoot -> (String -> msg) -> (ApiError -> msg) -> Effect msg
cloneRepository repository destination =
    send Post
        [ "repository", "clone" ]
        [ ( "repository", Encode.string (Git.repositoryToString repository) )
        , ( "destination", Encode.string (Repository.repositoryRootToString destination) )
        ]
        Repository.cloneDecoder


{-| The checkout as local Git sees it, without the network.
-}
sourceControl : RepositoryId -> (Repository.SourceControlStatus -> msg) -> (ApiError -> msg) -> Effect msg
sourceControl repository =
    get [ "repository", "source-control" ] [ repositoryParameter repository ] Repository.sourceControlDecoder


{-| Fetches `origin`, then reads the checkout.
-}
fetchRemote : RepositoryId -> (Repository.SourceControlStatus -> msg) -> (ApiError -> msg) -> Effect msg
fetchRemote repository =
    send Post [ "repository", "fetch" ] [ ( "repository", Encode.string (Git.repositoryToString repository) ) ] Repository.sourceControlDecoder


switchBranch : RepositoryId -> BranchName -> (Repository.SourceControlStatus -> msg) -> (ApiError -> msg) -> Effect msg
switchBranch repository branch =
    send Post
        [ "repository", "branch" ]
        [ ( "repository", Encode.string (Git.repositoryToString repository) )
        , ( "branch", Encode.string (Git.branchToString branch) )
        ]
        Repository.sourceControlDecoder


pullRepository : RepositoryId -> (Int -> msg) -> (ApiError -> msg) -> Effect msg
pullRepository repository =
    send Post [ "repository", "pull" ] [ ( "repository", Encode.string (Git.repositoryToString repository) ) ] Repository.pulledDecoder



-- REVIEWS


fetchReview : String -> (Review.ReviewDocument -> msg) -> (ApiError -> msg) -> Effect msg
fetchReview diffUrl =
    get [ "diff" ] [ string "url" diffUrl ] Review.reviewDecoder


fetchCommits : PullRequestRef -> (List Review.PullCommit -> msg) -> (ApiError -> msg) -> Effect msg
fetchCommits pull =
    get [ "commits" ] [ pullParameter pull ] Review.commitsDecoder


checkRevision : PullRequestRef -> Oid -> (Review.Revision -> msg) -> (ApiError -> msg) -> Effect msg
checkRevision pull headOid =
    get [ "revision" ] [ pullParameter pull, string "headOid" (Git.oidToString headOid) ] Review.revisionDecoder


type alias FileRequest =
    { diffUrl : String
    , revision : ReviewRevision
    , path : String
    }


fetchDefinition : String -> ReviewRevision -> Definition.Origin -> (Result ApiError Definition.Resolution -> msg) -> Effect msg
fetchDefinition url revision origin completed =
    get [ "definition" ]
        (revisionQuery url revision
            ++ [ string "path" origin.path
               , string "side"
                    (case origin.side of
                        Diff.OldSide ->
                            "Old"

                        Diff.NewSide ->
                            "New"
                    )
               , Url.Builder.int "line" origin.line
               , Url.Builder.int "column" origin.column
               ]
        )
        Definition.decoder
        (Ok >> completed)
        (Err >> completed)


revisionQuery : String -> ReviewRevision -> List QueryParameter
revisionQuery diffUrl revision =
    [ string "url" diffUrl
    , string "baseOid" (Git.oidToString revision.baseOid)
    , string "headOid" (Git.oidToString revision.headOid)
    ]


fetchFullFile : FileRequest -> (Review.FullFile -> msg) -> (ApiError -> msg) -> Effect msg
fetchFullFile request =
    get [ "file" ] (revisionQuery request.diffUrl request.revision ++ [ string "path" request.path ]) Review.fullFileDecoder


fetchAnalysis : String -> ReviewRevision -> AnalysisOptions -> (Review.AnalysisSnapshot -> msg) -> (ApiError -> msg) -> Effect msg
fetchAnalysis diffUrl revision options =
    get [ "analysis" ] (analysisQuery diffUrl revision options) Review.analysisSnapshotDecoder


generateHighlights : String -> ReviewRevision -> AnalysisOptions -> Settings.HighlightModel -> (Result ApiError Highlights.Report -> msg) -> Effect msg
generateHighlights diffUrl revision options model completed =
    Effect.send Post
        (Url.Builder.absolute [ "api", "highlights" ] (analysisQuery diffUrl revision options))
        (Encode.object [ ( "model", Encode.string (Settings.highlightModelKey model) ) ])
        (Decode.map (Ok >> completed) Highlights.decoder)
        (Err >> completed)


analysisQuery : String -> ReviewRevision -> AnalysisOptions -> List QueryParameter
analysisQuery diffUrl revision options =
    let
        feature value =
            case value of
                Enabled ->
                    "enabled"

                Disabled ->
                    "disabled"
    in
    revisionQuery diffUrl revision
        ++ [ string "whitespace"
                (case options.whitespace of
                    IgnoreWhitespace ->
                        "ignore"

                    ShowWhitespace ->
                        "show"
                )
           , string "semantic" (feature options.semantic)
           , string "testHunks" (feature options.testHunks)
           , string "importHunks" (feature options.importHunks)
           , string "formatting" (feature options.formatting)
           , string "moveHunks" (feature options.moveHunks)
           , string "syntax" (feature options.syntax)
           , string "inlineDiff" (Settings.inlineDiffModeToString options.inlineDiff)
           ]


fetchReviewComments : PullRequestRef -> (List Review.ReviewComment -> msg) -> (ApiError -> msg) -> Effect msg
fetchReviewComments pull =
    get [ "reviews" ] [ pullParameter pull ] Review.commentsDecoder


type alias InlineComment =
    { pull : PullRequestRef
    , commitId : Oid
    , path : String
    , lines : Target.Lines
    , body : String
    }


postInlineComment : InlineComment -> (Review.ReviewComment -> msg) -> (ApiError -> msg) -> Effect msg
postInlineComment comment =
    let
        side point =
            Encode.string (Review.commentSideToString point.side)

        first =
            comment.lines.first

        last =
            comment.lines.last

        start =
            if first == last then
                []

            else
                [ ( "startLine", Encode.int first.number ), ( "startSide", side first ) ]
    in
    send Post
        [ "reviews", "comment" ]
        (start
            ++ [ ( "pullUrl", Encode.string (Route.pullRequestUrl comment.pull) )
               , ( "commitId", Encode.string (Git.oidToString comment.commitId) )
               , ( "path", Encode.string comment.path )
               , ( "line", Encode.int last.number )
               , ( "side", side last )
               , ( "body", Encode.string comment.body )
               ]
        )
        (Decode.field "comment" Review.commentDecoder)


postReply : PullRequestRef -> Int -> String -> (Review.ReviewComment -> msg) -> (ApiError -> msg) -> Effect msg
postReply pull commentId body =
    send Post
        [ "reviews", "reply" ]
        [ ( "url", Encode.string (Route.pullRequestUrl pull) )
        , ( "commentId", Encode.int commentId )
        , ( "body", Encode.string body )
        ]
        (Decode.field "comment" Review.commentDecoder)


fetchActivity : PullRequestRef -> Oid -> (Activity.Activity -> msg) -> (ApiError -> msg) -> Effect msg
fetchActivity pull head =
    get [ "activity" ] [ string "url" (Route.pullRequestUrl pull), string "headOid" (Git.oidToString head) ] Activity.decoder


setViewed : PullRequestRef -> Oid -> String -> Bool -> (Bool -> msg) -> (ApiError -> msg) -> Effect msg
setViewed pull head path viewed =
    send Post
        [ "reviews", "viewed" ]
        [ ( "url", Encode.string (Route.pullRequestUrl pull) )
        , ( "headOid", Encode.string (Git.oidToString head) )
        , ( "path", Encode.string path )
        , ( "action"
          , Encode.string
                (if viewed then
                    "View"

                 else
                    "Unview"
                )
          )
        ]
        Activity.viewedDecoder


setResolution : PullRequestRef -> Int -> Resolution -> (Bool -> msg) -> (ApiError -> msg) -> Effect msg
setResolution pull root action =
    send Post
        [ "reviews", "resolution" ]
        [ ( "url", Encode.string (Route.pullRequestUrl pull) )
        , ( "rootId", Encode.int root )
        , ( "action"
          , Encode.string
                (case action of
                    Resolve ->
                        "Resolve"

                    Reopen ->
                        "Reopen"
                )
          )
        ]
        Activity.resolvedDecoder


submitReview : PullRequestRef -> Oid -> String -> ReviewAction -> (ReviewAction -> msg) -> (ApiError -> msg) -> Effect msg
submitReview pull head body action =
    send Post
        [ "reviews", "submit" ]
        [ ( "url", Encode.string (Route.pullRequestUrl pull) )
        , ( "commitId", Encode.string (Git.oidToString head) )
        , ( "body", Encode.string body )
        , ( "event", Encode.string (Review.reviewActionToString action) )
        ]
        (Decode.field "event" Review.reviewActionDecoder)


fetchPullStatus : PullRequestRef -> (PullStatus -> msg) -> (ApiError -> msg) -> Effect msg
fetchPullStatus pull =
    get [ "pull", "status" ] [ pullParameter pull ] Landing.pullStatusDecoder


{-| Merges, queues, or changes auto-merge on the pull request. GitHub refuses
an action that lands a head other than `headOid`.
-}
land : PullRequestRef -> Oid -> MergeAction -> (PullStatus -> msg) -> (ApiError -> msg) -> Effect msg
land pull headOid action =
    send Post
        [ "pull", "land" ]
        [ ( "url", Encode.string (Route.pullRequestUrl pull) )
        , ( "headOid", Encode.string (Git.oidToString headOid) )
        , ( "action", Landing.encodeAction action )
        ]
        Landing.pullStatusDecoder


{-| People and teams the viewer may ask to review. An empty query lists
GitHub's suggestions and the viewer's teams.
-}
fetchReviewerCandidates : PullRequestRef -> String -> (List Candidate -> msg) -> (ApiError -> msg) -> Effect msg
fetchReviewerCandidates pull query =
    get [ "pull", "reviewers" ] [ pullParameter pull, string "query" query ] Landing.candidatesDecoder


{-| Requests or withdraws a review; the answer is the status read afterwards.
-}
changeReviewers : PullRequestRef -> ReviewerChange -> (PullStatus -> msg) -> (ApiError -> msg) -> Effect msg
changeReviewers pull change =
    send Post
        [ "pull", "reviewers" ]
        [ ( "url", Encode.string (Route.pullRequestUrl pull) )
        , ( "change", Landing.encodeReviewerChange change )
        ]
        Landing.pullStatusDecoder
