module Hunker.Domain.ReviewRequests exposing (Inbox, Pull, Scope(..), decoder, filter, reference, scopeFromString, scopeQuery)

import Hunker.Decode
import Hunker.Domain.Git as Git exposing (RepositoryId)
import Hunker.Domain.Landing exposing (Stage(..))
import Json.Decode as Decode exposing (Decoder)
import Time
import Url.Builder as Builder


type Scope
    = All
    | Direct
    | Teams


scopeFromString : String -> Maybe Scope
scopeFromString value =
    case value of
        "direct" ->
            Just Direct

        "teams" ->
            Just Teams

        _ ->
            Nothing


scopeQuery : Scope -> List Builder.QueryParameter
scopeQuery scope =
    case scope of
        All ->
            []

        Direct ->
            [ Builder.string "scope" "direct" ]

        Teams ->
            [ Builder.string "scope" "teams" ]


type alias Inbox =
    { viewer : String
    , total : Int
    , pullRequests : List Pull
    }


type alias Pull =
    { repository : RepositoryId
    , number : Int
    , title : String
    , stage : Stage
    , author : Maybe String
    , updatedAt : Time.Posix
    , additions : Int
    , deletions : Int
    }


decoder : Decoder Inbox
decoder =
    Decode.map3 Inbox
        (Decode.field "viewer" Decode.string)
        (Decode.field "total" Decode.int)
        (Decode.field "pullRequests" (Decode.list pullDecoder))


pullDecoder : Decoder Pull
pullDecoder =
    Decode.map8 Pull
        (Decode.at [ "repository", "nameWithOwner" ] repositoryDecoder)
        (Decode.field "number" Decode.int)
        (Decode.field "title" Decode.string)
        (Decode.field "isDraft"
            (Decode.map
                (\draft ->
                    if draft then
                        DraftPull

                    else
                        OpenPull
                )
                Decode.bool
            )
        )
        (Decode.field "author" (Decode.nullable (Decode.field "login" Decode.string)))
        (Decode.field "updatedAt" Hunker.Decode.posix)
        (Decode.field "additions" Decode.int)
        (Decode.field "deletions" Decode.int)


repositoryDecoder : Decoder RepositoryId
repositoryDecoder =
    Decode.string
        |> Decode.andThen
            (\slug ->
                case String.split "/" slug of
                    [ owner, name ] ->
                        Decode.succeed (Git.repositoryId owner name)

                    _ ->
                        Decode.fail "Expected owner/name"
            )


reference : Pull -> String
reference pull =
    Git.repositoryToString pull.repository ++ "#" ++ String.fromInt pull.number


filter : String -> List Pull -> List Pull
filter query pulls =
    let
        needle =
            String.toLower (String.trim query)

        matches pull =
            [ reference pull, pull.title, Maybe.withDefault "" (Maybe.map ((++) "@") pull.author) ]
                |> List.any (String.toLower >> String.contains needle)
    in
    if String.isEmpty needle then
        pulls

    else
        List.filter matches pulls
