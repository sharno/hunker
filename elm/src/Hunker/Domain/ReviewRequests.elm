module Hunker.Domain.ReviewRequests exposing (Filter, Inbox, Pull, Reviewer(..), Scope(..), Team, decoder, filter, reference, scopeFromString, scopeQuery, teamLabel)

import Hunker.Decode exposing (andMap)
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
    { total : Int
    , pullRequests : List Pull
    }


type Reviewer
    = You
    | RequestedTeam Team


type Team
    = Team String


teamLabel : Team -> String
teamLabel (Team slug) =
    "@" ++ slug


type alias Filter =
    { query : String
    , team : Maybe Team
    }


type alias Pull =
    { repository : RepositoryId
    , number : Int
    , title : String
    , stage : Stage
    , author : Maybe String
    , reviewers : List Reviewer
    , updatedAt : Time.Posix
    , additions : Int
    , deletions : Int
    }


decoder : Decoder Inbox
decoder =
    Decode.map2 Inbox
        (Decode.field "total" Decode.int)
        (Decode.field "pullRequests" (Decode.list pullDecoder))


reviewerDecoder : Decoder Reviewer
reviewerDecoder =
    Hunker.Decode.tagged "_tag"
        "reviewer"
        [ ( "You", Decode.succeed You )
        , ( "Team", Decode.map (Team >> RequestedTeam) (Decode.field "slug" Decode.string) )
        ]


pullDecoder : Decoder Pull
pullDecoder =
    Decode.succeed Pull
        |> andMap (Decode.at [ "repository", "nameWithOwner" ] repositoryDecoder)
        |> andMap (Decode.field "number" Decode.int)
        |> andMap (Decode.field "title" Decode.string)
        |> andMap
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
        |> andMap (Decode.field "author" (Decode.nullable (Decode.field "login" Decode.string)))
        |> andMap (Decode.field "reviewers" (Decode.list reviewerDecoder))
        |> andMap (Decode.field "updatedAt" Hunker.Decode.posix)
        |> andMap (Decode.field "additions" Decode.int)
        |> andMap (Decode.field "deletions" Decode.int)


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


filter : Filter -> List Pull -> List Pull
filter { query, team } pulls =
    let
        needle =
            String.toLower (String.trim query)

        matchesText pull =
            [ reference pull, pull.title, Maybe.withDefault "" (Maybe.map ((++) "@") pull.author) ]
                |> List.any (String.toLower >> String.contains needle)

        matchesTeam pull =
            case team of
                Just selected ->
                    List.member (RequestedTeam selected) pull.reviewers

                Nothing ->
                    True
    in
    List.filter (\pull -> matchesTeam pull && (String.isEmpty needle || matchesText pull)) pulls
