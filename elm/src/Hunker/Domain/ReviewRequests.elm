module Hunker.Domain.ReviewRequests exposing (Inbox, Pull, decoder, filter, reference)

import Hunker.Decode
import Hunker.Domain.Git as Git exposing (RepositoryId)
import Json.Decode as Decode exposing (Decoder)
import Time


type alias Inbox =
    { viewer : String
    , total : Int
    , pullRequests : List Pull
    }


type alias Pull =
    { repository : RepositoryId
    , number : Int
    , title : String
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
    Decode.map7 Pull
        (Decode.at [ "repository", "nameWithOwner" ] repositoryDecoder)
        (Decode.field "number" Decode.int)
        (Decode.field "title" Decode.string)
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
