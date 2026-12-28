module Hunker.Domain.Activity exposing (Activity, Check, Detail(..), Event, Resolution(..), ReviewEvent, ReviewState(..), Viewed(..), decoder, resolvedDecoder, viewedDecoder)

import Hunker.Decode as DecodeHelp
import Hunker.Domain.Git as Git exposing (Oid)
import Json.Decode as Decode exposing (Decoder)
import Time


type alias Activity =
    { head : Oid
    , lastReview : Maybe Oid
    , files : List ( String, Viewed )
    , events : List Event
    , checks : List Check
    }


type Viewed
    = Viewed
    | Dismissed
    | Unviewed


type Resolution
    = Resolve
    | Reopen


type alias Event =
    { author : String, at : Time.Posix, detail : Detail }


type ReviewState
    = Approved
    | ChangesRequested
    | Commented
    | DismissedReview
    | Pending


{-| `id` is GitHub's review ID, which its inline comments carry as their
`reviewId`.
-}
type alias ReviewEvent =
    { id : Maybe Int, bodyHtml : String, url : String, state : ReviewState }


type Detail
    = Comment String String
    | Review ReviewEvent
    | Commit Oid String
    | Action String


type alias Check =
    { name : String, state : String, url : Maybe String }


decoder : Decoder Activity
decoder =
    Decode.map5 Activity
        (Decode.field "headOid" Git.oidDecoder)
        (Decode.field "lastReview" (Decode.nullable Git.oidDecoder))
        (Decode.field "files"
            (Decode.list
                (Decode.map2 Tuple.pair
                    (Decode.field "path" Decode.string)
                    (Decode.field "viewerViewedState" (DecodeHelp.enum "file progress" [ ( "VIEWED", Viewed ), ( "DISMISSED", Dismissed ), ( "UNVIEWED", Unviewed ) ]))
                )
            )
        )
        (Decode.field "events" (Decode.list eventDecoder))
        (Decode.field "checks" (Decode.list (Decode.map3 Check (str "name") (str "state") (Decode.field "url" (Decode.nullable Decode.string)))))


str : String -> Decoder String
str key =
    Decode.field key Decode.string


eventDecoder : Decoder Event
eventDecoder =
    Decode.map3 Event
        (str "author")
        (Decode.field "at" DecodeHelp.posix)
        (DecodeHelp.tagged "_tag"
            "event"
            [ ( "Comment", Decode.map2 Comment (str "bodyHtml") (str "url") )
            , ( "Review"
              , Decode.map Review
                    (Decode.map4 ReviewEvent
                        (Decode.field "id" (Decode.nullable Decode.int))
                        (str "bodyHtml")
                        (str "url")
                        (Decode.field "state" (DecodeHelp.enum "review state" [ ( "APPROVED", Approved ), ( "CHANGES_REQUESTED", ChangesRequested ), ( "COMMENTED", Commented ), ( "DISMISSED", DismissedReview ), ( "PENDING", Pending ) ]))
                    )
              )
            , ( "Commit", Decode.map2 Commit (Decode.field "oid" Git.oidDecoder) (str "title") )
            , ( "Action", Decode.map Action (str "label") )
            ]
        )


resolvedDecoder : Decoder Bool
resolvedDecoder =
    Decode.field "resolved" Decode.bool


viewedDecoder : Decoder Bool
viewedDecoder =
    Decode.field "viewed" Decode.bool
