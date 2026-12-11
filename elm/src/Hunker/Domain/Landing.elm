module Hunker.Domain.Landing exposing
    ( Landing(..)
    , MergeAction(..)
    , MergeMethod(..)
    , MergeState(..)
    , Methods
    , PullStatus
    , Readiness(..)
    , Stack
    , StackEntry
    , Stage(..)
    , encodeAction
    , methodLabel
    , methodToString
    , pullStatusDecoder
    )

{-| Whether and how a pull request can land, and the stack it sits in, as the
server decides them from GitHub.
-}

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
    | Blocked
    | Pending
    | Conflicts


type Landing
    = MergeNow Methods
    | AutoMerge Methods
    | Enqueue
    | EnqueueWhenReady
    | Unavailable


type MergeState
    = Merged
    | Closed
    | ReadOnly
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
    Decode.string
        |> Decode.andThen
            (\value ->
                case value of
                    "Ready" ->
                        Decode.succeed Ready

                    "Behind" ->
                        Decode.succeed Behind

                    "Blocked" ->
                        Decode.succeed Blocked

                    "Pending" ->
                        Decode.succeed Pending

                    "Conflicts" ->
                        Decode.succeed Conflicts

                    _ ->
                        Decode.fail ("Unknown readiness " ++ value)
            )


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

                    "ReadOnly" ->
                        Decode.succeed ReadOnly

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
    Decode.map2 PullStatus
        (Decode.field "merge" mergeStateDecoder)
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
