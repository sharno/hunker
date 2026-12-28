module Hunker.Domain.Review exposing
    ( AnalysisFeature(..)
    , AnalysisFile
    , AnalysisSnapshot
    , CharacterRange
    , CommentAnchor(..)
    , CommentSide(..)
    , DependencyChange(..)
    , FileChange
    , FileStatus(..)
    , FullFile
    , FunctionTarget
    , HeadFreshness(..)
    , HunkKind(..)
    , HunkNote
    , LineWords
    , MoveMatch(..)
    , MovedBlock
    , PullCommit
    , ReviewAction(..)
    , ReviewComment
    , ReviewDocument
    , ReviewRevision
    , ReviewSource(..)
    , Revision(..)
    , SemanticChange(..)
    , SemanticResult(..)
    , SourceRange
    , WordChanges
    , analysisSnapshotDecoder
    , commentDecoder
    , commentSideToString
    , commentsDecoder
    , commitsDecoder
    , fileStatusToString
    , fullFileDecoder
    , reviewActionDecoder
    , reviewActionToString
    , reviewDecoder
    , revisionDecoder
    )

import Dict exposing (Dict)
import Hunker.Decode exposing (andMap)
import Hunker.Diff as Diff
import Hunker.Domain.FileRole as FileRole exposing (FileRole)
import Hunker.Domain.Git as Git exposing (Oid)
import Hunker.Domain.Navigation as Navigation
import Hunker.Domain.Signal as Signal exposing (Signal)
import Hunker.Domain.Source as Source exposing (FilePresentation)
import Hunker.Target as Target
import Json.Decode as Decode exposing (Decoder)
import Time


type alias FileChange =
    { path : String
    , diffAnchor : String
    , status : FileStatus
    , additions : Int
    , deletions : Int
    , patch : String
    , role : FileRole
    }


type FileStatus
    = FileModified
    | FileAdded
    | FileDeleted
    | FileRenamed String


type alias ReviewRevision =
    { baseOid : Oid
    , headOid : Oid
    , headRef : String
    }


type ReviewSource
    = LocalSource String
    | GitHubSource


type alias ReviewDocument =
    { title : String
    , descriptionHtml : Maybe String
    , author : String
    , base : String
    , head : String
    , files : List FileChange
    , revision : ReviewRevision
    , source : ReviewSource
    }


type alias PullCommit =
    { sha : Oid
    , message : String
    , author : String
    , avatarUrl : Maybe String
    , authoredAt : Maybe Time.Posix
    , htmlUrl : String
    }


type alias SourceRange =
    { startLine : Int
    , endLine : Int
    , startColumn : Int
    , endColumn : Int
    }


type SemanticChange
    = Inserted String String SourceRange
    | Deleted String String SourceRange
    | Updated String String SourceRange SourceRange
    | Renamed String String String SourceRange SourceRange


type SemanticResult
    = SemanticParsed String Bool (List SemanticChange)
    | SemanticUnsupported String
    | SemanticParseFailed String String


type alias MovedBlock =
    { fromPath : String
    , toPath : String
    , fromLine : Int
    , toLine : Int
    , fromLineCount : Int
    , toLineCount : Int
    , preview : String
    , kind : String
    , label : String
    , matched : MoveMatch
    }


type MoveMatch
    = ExactMove
    | EditedMove (List Diff.Hunk)


type alias CharacterRange =
    { start : Int
    , end : Int
    }


{-| Changed words on one line of one side.
-}
type alias LineWords =
    { line : Int
    , ranges : List CharacterRange
    }


type alias WordChanges =
    { old : List LineWords
    , new : List LineWords
    }


type alias AnalysisFile =
    { path : String
    , semantic : AnalysisFeature SemanticResult
    , syntax : AnalysisFeature FilePresentation
    , wordDiff : AnalysisFeature WordChanges
    , hunks : AnalysisFeature (List HunkNote)
    , dependencies : AnalysisFeature (List DependencyChange)
    }


{-| A hunk with function targets or a reason to fold, keyed by its header starts.
-}
type alias HunkNote =
    { oldStart : Int
    , newStart : Int
    , kind : HunkKind
    , functions : List FunctionTarget
    }


type alias FunctionTarget =
    { label : String, side : Diff.Side, line : Int, signals : List Signal }


type HunkKind
    = CodeHunk
    | FormattingHunk
    | TestHunk
    | ImportHunk { added : Int, removed : Int }
    | MovedHunk String


{-| One package a lockfile change touched. `Updated` lists only the versions
each side does not share.
-}
type DependencyChange
    = DependencyAdded String (List String)
    | DependencyRemoved String (List String)
    | DependencyUpdated String { from : List String, to : List String }


type AnalysisFeature value
    = FeatureDisabled
    | FeatureSkipped String
    | FeatureComplete value


type alias AnalysisSnapshot =
    { files : Dict String AnalysisFile
    , moves : List MovedBlock
    , navigation : Navigation.Index
    }


type alias FullFile =
    { oldText : String
    , newText : String
    , presentation : FilePresentation
    }


type alias ReviewComment =
    { id : Int
    , rootId : Int
    , reviewId : Maybe Int
    , path : String
    , diffHunk : Maybe String
    , bodyText : String
    , bodyHtml : String
    , author : String
    , avatarUrl : Maybe String
    , htmlUrl : String
    , createdAt : Time.Posix
    , anchor : CommentAnchor
    , resolved : Bool
    , viewerDidAuthor : Bool
    }


{-| Where a review comment sits: on a line of the current diff, on the line it
was written against before later commits moved it, or on the whole file.
-}
type CommentAnchor
    = OnLines Target.Lines
    | OutdatedLines Target.Lines
    | OnFile


type CommentSide
    = LeftSide
    | RightSide


type ReviewAction
    = CommentReview
    | ApproveReview
    | RequestChangesReview


{-| Whether the pinned review head is still the pull request's latest head.
-}
type HeadFreshness
    = HeadCurrent
    | HeadBehind Oid


type Revision
    = GitHubRevision
    | LocalRevision { path : String, checkedAt : Int, head : HeadFreshness }


commentSideToString : Diff.Side -> String
commentSideToString side =
    case side of
        Diff.OldSide ->
            "LEFT"

        Diff.NewSide ->
            "RIGHT"


reviewActionToString : ReviewAction -> String
reviewActionToString action =
    case action of
        CommentReview ->
            "COMMENT"

        ApproveReview ->
            "APPROVE"

        RequestChangesReview ->
            "REQUEST_CHANGES"


fileStatusToString : FileStatus -> String
fileStatusToString status =
    case status of
        FileModified ->
            "modified"

        FileAdded ->
            "added"

        FileDeleted ->
            "deleted"

        FileRenamed _ ->
            "renamed"



-- DECODERS


reviewActionDecoder : Decoder ReviewAction
reviewActionDecoder =
    Hunker.Decode.enum "review action"
        (List.map (\action -> ( reviewActionToString action, action )) [ CommentReview, ApproveReview, RequestChangesReview ])


reviewDecoder : Decoder ReviewDocument
reviewDecoder =
    Decode.succeed ReviewDocument
        |> andMap (Decode.field "title" Decode.string)
        |> andMap (Decode.field "descriptionHtml" (Decode.nullable Decode.string))
        |> andMap (Decode.field "author" Decode.string)
        |> andMap (Decode.field "base" Decode.string)
        |> andMap (Decode.field "head" Decode.string)
        |> andMap (Decode.field "files" (Decode.list fileChangeDecoder))
        |> andMap
            (Decode.field "revision"
                (Decode.map3 ReviewRevision
                    (Decode.field "baseOid" Git.oidDecoder)
                    (Decode.field "headOid" Git.oidDecoder)
                    (Decode.field "headRef" Decode.string)
                )
            )
        |> andMap
            (Decode.field "source"
                (Hunker.Decode.tagged "_tag"
                    "review source"
                    [ ( "Local", Decode.map LocalSource (Decode.field "path" Decode.string) )
                    , ( "GitHub", Decode.succeed GitHubSource )
                    ]
                )
            )


fileChangeDecoder : Decoder FileChange
fileChangeDecoder =
    Decode.map7 FileChange
        (Decode.field "path" Decode.string)
        (Decode.field "diffAnchor" Decode.string)
        (Hunker.Decode.tagged "status"
            "file status"
            [ ( "modified", Decode.succeed FileModified )
            , ( "added", Decode.succeed FileAdded )
            , ( "deleted", Decode.succeed FileDeleted )
            , ( "renamed", Decode.map FileRenamed (Decode.field "previousPath" Decode.string) )
            ]
        )
        (Decode.field "additions" Decode.int)
        (Decode.field "deletions" Decode.int)
        (Decode.field "patch" Decode.string)
        (Decode.field "role" FileRole.decoder)


commitsDecoder : Decoder (List PullCommit)
commitsDecoder =
    Decode.field "commits" (Decode.list pullCommitDecoder)


pullCommitDecoder : Decoder PullCommit
pullCommitDecoder =
    Decode.map6 PullCommit
        (Decode.field "sha" Git.oidDecoder)
        (Decode.field "message" Decode.string)
        (Decode.field "author" Decode.string)
        (Decode.field "avatarUrl" (Decode.nullable Decode.string))
        (Decode.field "authoredAt" (Decode.nullable Hunker.Decode.posix))
        (Decode.field "htmlUrl" Decode.string)


semanticDecoder : Decoder SemanticResult
semanticDecoder =
    Hunker.Decode.tagged "_tag"
        "semantic result"
        [ ( "Parsed"
          , Decode.map3 SemanticParsed
                (Decode.field "language" Decode.string)
                (Decode.field "semanticEqual" Decode.bool)
                (Decode.field "changes" (Decode.list semanticChangeDecoder))
          )
        , ( "Unsupported", Decode.map SemanticUnsupported (Decode.field "reason" Decode.string) )
        , ( "ParseFailed"
          , Decode.map2 SemanticParseFailed
                (Decode.field "language" Decode.string)
                (Decode.field "reason" Decode.string)
          )
        ]


semanticChangeDecoder : Decoder SemanticChange
semanticChangeDecoder =
    let
        kind =
            Decode.field "kind" Decode.string

        label =
            Decode.field "label" Decode.string

        oldRange =
            Decode.field "oldRange" sourceRangeDecoder

        newRange =
            Decode.field "newRange" sourceRangeDecoder
    in
    Hunker.Decode.tagged "_tag"
        "semantic change"
        [ ( "Inserted", Decode.map3 Inserted kind label newRange )
        , ( "Deleted", Decode.map3 Deleted kind label oldRange )
        , ( "Updated", Decode.map4 Updated kind label oldRange newRange )
        , ( "Renamed"
          , Decode.map5 Renamed
                kind
                (Decode.field "oldLabel" Decode.string)
                (Decode.field "newLabel" Decode.string)
                oldRange
                newRange
          )
        ]


sourceRangeDecoder : Decoder SourceRange
sourceRangeDecoder =
    Decode.map4 SourceRange
        (Decode.field "startLine" Decode.int)
        (Decode.field "endLine" Decode.int)
        (Decode.field "startColumn" Decode.int)
        (Decode.field "endColumn" Decode.int)


movedBlockDecoder : Decoder MovedBlock
movedBlockDecoder =
    Decode.succeed MovedBlock
        |> andMap (Decode.field "fromPath" Decode.string)
        |> andMap (Decode.field "toPath" Decode.string)
        |> andMap (Decode.field "fromLine" Decode.int)
        |> andMap (Decode.field "toLine" Decode.int)
        |> andMap (Decode.field "fromLineCount" Decode.int)
        |> andMap (Decode.field "toLineCount" Decode.int)
        |> andMap (Decode.field "preview" Decode.string)
        |> andMap (Decode.field "kind" Decode.string)
        |> andMap (Decode.field "label" Decode.string)
        |> andMap
            (Hunker.Decode.tagged "match"
                "move match"
                [ ( "exact", Decode.succeed ExactMove )
                , ( "changed", Decode.map (Diff.parsePatch >> EditedMove) (Decode.field "patch" Decode.string) )
                ]
            )


analysisSnapshotDecoder : Decoder AnalysisSnapshot
analysisSnapshotDecoder =
    Decode.map3 AnalysisSnapshot
        (Decode.field "files"
            (Decode.list analysisFileDecoder
                |> Decode.map (List.map (\file -> ( file.path, file )) >> Dict.fromList)
            )
        )
        (Decode.field "moves" (Decode.list movedBlockDecoder))
        (Decode.field "navigation" Navigation.decoder)


analysisFileDecoder : Decoder AnalysisFile
analysisFileDecoder =
    Decode.map6 AnalysisFile
        (Decode.field "path" Decode.string)
        (Decode.field "semantic" (analysisFeatureDecoder semanticDecoder))
        (Decode.field "syntax" (analysisFeatureDecoder Source.fileDecoder))
        (Decode.field "wordDiff" (analysisFeatureDecoder wordChangesDecoder))
        (Decode.field "hunks" (analysisFeatureDecoder (Decode.list hunkNoteDecoder)))
        (Decode.field "dependencies" (analysisFeatureDecoder (Decode.list dependencyChangeDecoder)))


hunkNoteDecoder : Decoder HunkNote
hunkNoteDecoder =
    Decode.map4 HunkNote
        (Decode.field "oldStart" Decode.int)
        (Decode.field "newStart" Decode.int)
        (Decode.field "kind"
            (Hunker.Decode.tagged "_tag"
                "hunk kind"
                [ ( "Code", Decode.succeed CodeHunk )
                , ( "Formatting", Decode.succeed FormattingHunk )
                , ( "Tests", Decode.succeed TestHunk )
                , ( "Imports"
                  , Decode.map2 (\added removed -> ImportHunk { added = added, removed = removed })
                        (Decode.field "added" Decode.int)
                        (Decode.field "removed" Decode.int)
                  )
                , ( "Moved", Decode.map MovedHunk (Decode.field "path" Decode.string) )
                ]
            )
        )
        (Decode.field "functions" (Decode.list functionTargetDecoder))


functionTargetDecoder : Decoder FunctionTarget
functionTargetDecoder =
    Decode.map4 FunctionTarget
        (Decode.field "label" Decode.string)
        (Decode.field "side" (Hunker.Decode.enum "function side" [ ( "Old", Diff.OldSide ), ( "New", Diff.NewSide ) ]))
        (Decode.field "line" Decode.int)
        (Decode.field "signals" (Decode.list Signal.decoder))


dependencyChangeDecoder : Decoder DependencyChange
dependencyChangeDecoder =
    let
        name =
            Decode.field "name" Decode.string

        versions field =
            Decode.field field (Decode.list Decode.string)
    in
    Hunker.Decode.tagged "_tag"
        "dependency change"
        [ ( "Added", Decode.map2 DependencyAdded name (versions "versions") )
        , ( "Removed", Decode.map2 DependencyRemoved name (versions "versions") )
        , ( "Updated"
          , Decode.map3 (\package from to -> DependencyUpdated package { from = from, to = to })
                name
                (versions "from")
                (versions "to")
          )
        ]


analysisFeatureDecoder : Decoder value -> Decoder (AnalysisFeature value)
analysisFeatureDecoder valueDecoder =
    Hunker.Decode.tagged "_tag"
        "analysis feature"
        [ ( "Disabled", Decode.succeed FeatureDisabled )
        , ( "Skipped", Decode.map FeatureSkipped (Decode.field "reason" Decode.string) )
        , ( "Complete", Decode.map FeatureComplete (Decode.field "value" valueDecoder) )
        ]


wordChangesDecoder : Decoder WordChanges
wordChangesDecoder =
    let
        lineWords =
            Decode.map2 LineWords
                (Decode.field "line" Decode.int)
                (Decode.field "ranges" (Decode.list characterRangeDecoder))
    in
    Decode.map2 WordChanges
        (Decode.field "old" (Decode.list lineWords))
        (Decode.field "new" (Decode.list lineWords))


characterRangeDecoder : Decoder CharacterRange
characterRangeDecoder =
    Decode.map2 CharacterRange
        (Decode.field "start" Decode.int)
        (Decode.field "end" Decode.int)


fullFileDecoder : Decoder FullFile
fullFileDecoder =
    Decode.map3 FullFile
        (Decode.field "oldText" Decode.string)
        (Decode.field "newText" Decode.string)
        (Decode.field "presentation" Source.fileDecoder)


commentsDecoder : Decoder (List ReviewComment)
commentsDecoder =
    Decode.field "comments" (Decode.list commentDecoder)


commentDecoder : Decoder ReviewComment
commentDecoder =
    Decode.succeed ReviewComment
        |> andMap (Decode.field "id" Decode.int)
        |> andMap (Decode.field "rootId" Decode.int)
        |> andMap (Decode.field "reviewId" (Decode.nullable Decode.int))
        |> andMap (Decode.field "path" Decode.string)
        |> andMap (Decode.field "diffHunk" (Decode.nullable Decode.string))
        |> andMap (Decode.field "bodyText" Decode.string)
        |> andMap (Decode.field "bodyHtml" Decode.string)
        |> andMap (Decode.field "author" Decode.string)
        |> andMap (Decode.field "avatarUrl" (Decode.nullable Decode.string))
        |> andMap (Decode.field "htmlUrl" Decode.string)
        |> andMap (Decode.field "createdAt" Hunker.Decode.posix)
        |> andMap (Decode.field "anchor" commentAnchorDecoder)
        |> andMap (Decode.field "resolved" Decode.bool)
        |> andMap (Decode.field "viewerDidAuthor" Decode.bool)


commentAnchorDecoder : Decoder CommentAnchor
commentAnchorDecoder =
    let
        point side line =
            Decode.map2 Target.Point
                (Decode.field side (Hunker.Decode.enum "review comment side" [ ( "LEFT", Diff.OldSide ), ( "RIGHT", Diff.NewSide ) ]))
                (Decode.field line Decode.int)

        single side line =
            Decode.map (\position -> Target.Lines position position) (point side line)

        range =
            Decode.map2 Target.Lines (point "startSide" "startLine") (point "side" "line")
    in
    Hunker.Decode.tagged "_tag"
        "comment anchor"
        [ ( "Current", Decode.map OnLines (single "side" "line") )
        , ( "CurrentRange", Decode.map OnLines range )
        , ( "Outdated", Decode.map OutdatedLines (single "originalSide" "originalLine") )
        , ( "OutdatedRange", Decode.map OutdatedLines range )
        , ( "File", Decode.succeed OnFile )
        ]


revisionDecoder : Decoder Revision
revisionDecoder =
    Hunker.Decode.tagged "source"
        "revision source"
        [ ( "local"
          , Decode.map3 (\path checkedAt head -> LocalRevision { path = path, checkedAt = checkedAt, head = head })
                (Decode.field "path" Decode.string)
                (Decode.field "checkedAt" Decode.int)
                (Decode.field "head"
                    (Hunker.Decode.tagged "_tag"
                        "head freshness"
                        [ ( "Current", Decode.succeed HeadCurrent )
                        , ( "Behind", Decode.map HeadBehind (Decode.field "latestHeadOid" Git.oidDecoder) )
                        ]
                    )
                )
          )
        , ( "github", Decode.succeed GitHubRevision )
        ]
