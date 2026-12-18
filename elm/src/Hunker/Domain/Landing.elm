module Hunker.Domain.Landing exposing
    ( Access(..)
    , Approval(..)
    , ApprovalBlock(..)
    , Blocker(..)
    , Candidate
    , CandidateSource(..)
    , Landing(..)
    , MergeAction(..)
    , MergeMethod(..)
    , MergeState(..)
    , Methods
    , PullStatus
    , Readiness(..)
    , Requestable(..)
    , Reviewer
    , ReviewerChange(..)
    , ReviewerName(..)
    , ReviewerState(..)
    , Stack
    , StackEntry
    , Stage(..)
    , candidatesDecoder
    , encodeAction
    , encodeReviewerChange
    , methodLabel
    , methodToString
    , pullStatusDecoder
    , requestableLabel
    )

{-| Whether and how a pull request can land, and the stack it sits in, as the
server decides them from GitHub.
-}

import Hunker.Decode
import Json.Decode as Decode exposing (Decoder)
import Json.Encode as Encode


type MergeMethod
    = MergeCommit
    | Squash
    | Rebase


{-| The methods the repository allows, the viewer's default first. There is
always at least one.
-}
type alias Methods =
    { default : MergeMethod
    , others : List MergeMethod
    }


type Readiness
    = Ready
    | Behind
    | Blocked (List Blocker)
    | Pending
    | Conflicts


{-| A requirement that keeps the pull request from merging.
-}
type Blocker
    = ReviewRequired
    | ChangesRequested
    | ChecksFailing
    | ChecksPending
    | BranchRule


{-| Whether the viewer may land the pull request or undo a landing.
-}
type Access
    = Write
    | ReadOnly


{-| An app reviewer is listed only: GitHub requests apps apart from people.
-}
type ReviewerName
    = Requestable Requestable
    | Bot String


{-| An account GitHub can ask for a review. A team is its `org/team` slug.
-}
type Requestable
    = User String
    | Team String


requestableLabel : Requestable -> String
requestableLabel reviewer =
    case reviewer of
        User login ->
            "@" ++ login

        Team slug ->
            "@" ++ slug


{-| Requesting someone who already reviewed asks them again.
-}
type ReviewerChange
    = RequestReview Requestable
    | WithdrawRequest Requestable


type CandidateSource
    = Suggested
    | YourTeam
    | Match


{-| Someone the viewer may ask; `title` is a full or team display name.
-}
type alias Candidate =
    { reviewer : Requestable
    , title : Maybe String
    , source : CandidateSource
    }


{-| A reviewer's latest stance; a re-requested reviewer is `Requested`.
-}
type ReviewerState
    = Approved
    | RequestedChanges
    | Commented
    | Requested
    | Dismissed


type alias Reviewer =
    { name : ReviewerName
    , state : ReviewerState
    }


{-| Whether approving can change anything, as the server decides it.
-}
type Approval
    = ApprovalAllowed
    | ApprovalUnavailable ApprovalBlock


type ApprovalBlock
    = AlreadyMerged
    | AlreadyClosed
    | OwnPullRequest
    | InMergeQueue
    | AlreadyApproved


type Landing
    = MergeNow Methods
    | AutoMerge Methods
    | Enqueue
    | EnqueueWhenReady
    | Unavailable


type MergeState
    = Merged
    | Closed
    | Draft
    | Queued (Maybe Int)
    | AutoMergeEnabled (Maybe MergeMethod)
    | Open Readiness Landing


type Stage
    = OpenPull
    | DraftPull


type alias StackEntry =
    { number : Int
    , title : String
    , stage : Stage
    }


{-| Pull requests chained by branch, from the one on `trunk` up. It includes
the current pull request.
-}
type alias Stack =
    { trunk : String
    , pulls : List StackEntry
    }


type alias PullStatus =
    { merge : MergeState
    , access : Access
    , reviewers : List Reviewer
    , approval : Approval
    , stack : Stack
    }


type MergeAction
    = MergeWith MergeMethod
    | AutoMergeWith MergeMethod
    | AddToQueue
    | AddToQueueWhenReady
    | DisableAutoMerge
    | RemoveFromQueue


methodToString : MergeMethod -> String
methodToString method =
    case method of
        MergeCommit ->
            "MERGE"

        Squash ->
            "SQUASH"

        Rebase ->
            "REBASE"


methodLabel : MergeMethod -> String
methodLabel method =
    case method of
        MergeCommit ->
            "Create a merge commit"

        Squash ->
            "Squash and merge"

        Rebase ->
            "Rebase and merge"


methodDecoder : Decoder MergeMethod
methodDecoder =
    Decode.string
        |> Decode.andThen
            (\value ->
                case value of
                    "MERGE" ->
                        Decode.succeed MergeCommit

                    "SQUASH" ->
                        Decode.succeed Squash

                    "REBASE" ->
                        Decode.succeed Rebase

                    _ ->
                        Decode.fail ("Unknown merge method " ++ value)
            )


methodsDecoder : Decoder Methods
methodsDecoder =
    Decode.field "methods" (Decode.list methodDecoder)
        |> Decode.andThen
            (\methods ->
                case methods of
                    default :: others ->
                        Decode.succeed { default = default, others = others }

                    [] ->
                        Decode.fail "A landing that merges needs a merge method."
            )


readinessDecoder : Decoder Readiness
readinessDecoder =
    Hunker.Decode.tagged "_tag"
        "readiness"
        [ ( "Ready", Decode.succeed Ready )
        , ( "Behind", Decode.succeed Behind )
        , ( "Blocked"
          , Decode.field "by"
                (Decode.list
                    (Hunker.Decode.enum "blocker"
                        [ ( "ReviewRequired", ReviewRequired )
                        , ( "ChangesRequested", ChangesRequested )
                        , ( "ChecksFailing", ChecksFailing )
                        , ( "ChecksPending", ChecksPending )
                        , ( "BranchRule", BranchRule )
                        ]
                    )
                )
                |> Decode.map Blocked
          )
        , ( "Pending", Decode.succeed Pending )
        , ( "Conflicts", Decode.succeed Conflicts )
        ]


reviewerDecoder : Decoder Reviewer
reviewerDecoder =
    Decode.map2 Reviewer
        (Decode.field "name"
            (Hunker.Decode.tagged "_tag"
                "reviewer"
                [ ( "User", Decode.map (Requestable << User) (Decode.field "login" Decode.string) )
                , ( "Team", Decode.map (Requestable << Team) (Decode.field "slug" Decode.string) )
                , ( "Bot", Decode.map Bot (Decode.field "login" Decode.string) )
                ]
            )
        )
        (Decode.field "state"
            (Hunker.Decode.enum "reviewer state"
                [ ( "Approved", Approved )
                , ( "ChangesRequested", RequestedChanges )
                , ( "Commented", Commented )
                , ( "Requested", Requested )
                , ( "Dismissed", Dismissed )
                ]
            )
        )


requestableDecoder : Decoder Requestable
requestableDecoder =
    Hunker.Decode.tagged "_tag"
        "requestable reviewer"
        [ ( "User", Decode.map User (Decode.field "login" Decode.string) )
        , ( "Team", Decode.map Team (Decode.field "slug" Decode.string) )
        ]


candidatesDecoder : Decoder (List Candidate)
candidatesDecoder =
    Decode.field "candidates"
        (Decode.list
            (Decode.map3 Candidate
                (Decode.field "reviewer" requestableDecoder)
                (Decode.field "title" (Decode.nullable Decode.string))
                (Decode.field "source"
                    (Hunker.Decode.enum "candidate source"
                        [ ( "Suggested", Suggested )
                        , ( "YourTeam", YourTeam )
                        , ( "Match", Match )
                        ]
                    )
                )
            )
        )


encodeRequestable : Requestable -> Encode.Value
encodeRequestable reviewer =
    case reviewer of
        User login ->
            Encode.object [ ( "_tag", Encode.string "User" ), ( "login", Encode.string login ) ]

        Team slug ->
            Encode.object [ ( "_tag", Encode.string "Team" ), ( "slug", Encode.string slug ) ]


encodeReviewerChange : ReviewerChange -> Encode.Value
encodeReviewerChange change =
    case change of
        RequestReview reviewer ->
            Encode.object [ ( "_tag", Encode.string "Request" ), ( "reviewer", encodeRequestable reviewer ) ]

        WithdrawRequest reviewer ->
            Encode.object [ ( "_tag", Encode.string "Withdraw" ), ( "reviewer", encodeRequestable reviewer ) ]


approvalDecoder : Decoder Approval
approvalDecoder =
    Hunker.Decode.tagged "_tag"
        "approval"
        [ ( "Allowed", Decode.succeed ApprovalAllowed )
        , ( "Unavailable"
          , Decode.field "reason"
                (Hunker.Decode.enum "approval block"
                    [ ( "Merged", AlreadyMerged )
                    , ( "Closed", AlreadyClosed )
                    , ( "OwnPullRequest", OwnPullRequest )
                    , ( "Queued", InMergeQueue )
                    , ( "AlreadyApproved", AlreadyApproved )
                    ]
                )
                |> Decode.map ApprovalUnavailable
          )
        ]


landingDecoder : Decoder Landing
landingDecoder =
    Decode.field "_tag" Decode.string
        |> Decode.andThen
            (\tag ->
                case tag of
                    "Merge" ->
                        Decode.map MergeNow methodsDecoder

                    "AutoMerge" ->
                        Decode.map AutoMerge methodsDecoder

                    "Enqueue" ->
                        Decode.succeed Enqueue

                    "EnqueueWhenReady" ->
                        Decode.succeed EnqueueWhenReady

                    "Unavailable" ->
                        Decode.succeed Unavailable

                    _ ->
                        Decode.fail ("Unknown landing " ++ tag)
            )


mergeStateDecoder : Decoder MergeState
mergeStateDecoder =
    Decode.field "_tag" Decode.string
        |> Decode.andThen
            (\tag ->
                case tag of
                    "Merged" ->
                        Decode.succeed Merged

                    "Closed" ->
                        Decode.succeed Closed

                    "Draft" ->
                        Decode.succeed Draft

                    "Queued" ->
                        Decode.map Queued (Decode.field "position" (Decode.nullable Decode.int))

                    "AutoMergeEnabled" ->
                        Decode.map AutoMergeEnabled (Decode.field "method" (Decode.nullable methodDecoder))

                    "Open" ->
                        Decode.map2 Open (Decode.field "readiness" readinessDecoder) (Decode.field "landing" landingDecoder)

                    _ ->
                        Decode.fail ("Unknown merge state " ++ tag)
            )


stageDecoder : Decoder Stage
stageDecoder =
    Decode.string
        |> Decode.andThen
            (\value ->
                case value of
                    "Open" ->
                        Decode.succeed OpenPull

                    "Draft" ->
                        Decode.succeed DraftPull

                    _ ->
                        Decode.fail ("Unknown pull request stage " ++ value)
            )


stackDecoder : Decoder Stack
stackDecoder =
    Decode.map2 Stack
        (Decode.field "trunk" Decode.string)
        (Decode.field "pulls"
            (Decode.list
                (Decode.map3 StackEntry
                    (Decode.field "number" Decode.int)
                    (Decode.field "title" Decode.string)
                    (Decode.field "stage" stageDecoder)
                )
            )
        )


pullStatusDecoder : Decoder PullStatus
pullStatusDecoder =
    Decode.map5 PullStatus
        (Decode.field "merge" mergeStateDecoder)
        (Decode.field "access" (Hunker.Decode.enum "access" [ ( "Write", Write ), ( "ReadOnly", ReadOnly ) ]))
        (Decode.field "reviewers" (Decode.list reviewerDecoder))
        (Decode.field "approval" approvalDecoder)
        (Decode.field "stack" stackDecoder)


encodeAction : MergeAction -> Encode.Value
encodeAction action =
    let
        tagged tag fields =
            Encode.object (( "_tag", Encode.string tag ) :: fields)

        method value =
            [ ( "method", Encode.string (methodToString value) ) ]
    in
    case action of
        MergeWith value ->
            tagged "Merge" (method value)

        AutoMergeWith value ->
            tagged "AutoMerge" (method value)

        AddToQueue ->
            tagged "Enqueue" []

        AddToQueueWhenReady ->
            tagged "EnqueueWhenReady" []

        DisableAutoMerge ->
            tagged "DisableAutoMerge" []

        RemoveFromQueue ->
            tagged "Dequeue" []
