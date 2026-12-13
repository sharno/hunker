module Hunker.Route exposing
    ( FilesLocation
    , GithubInputError(..)
    , OpenFile
    , PullRequestRef
    , PullView(..)
    , RepositoryLocation
    , RepositoryView(..)
    , ReviewLocation
    , ReviewSubject(..)
    , Route(..)
    , Search(..)
    , blobUrl
    , diffUrl
    , fromGithubString
    , fromUrl
    , pullRequest
    , pullRequestUrl
    , reviewLabel
    , sameDiff
    , sameScreen
    , selectFile
    , selectedPath
    , toPath
    )

import Hunker.Domain.Git as Git exposing (Oid, RepositoryId)
import Hunker.Domain.Repository as Repository exposing (PullRequestState(..), SearchMode(..))
import Hunker.Domain.ReviewRequests as Requests
import Hunker.Target as Target exposing (Target)
import Url exposing (Url)
import Url.Builder


type Route
    = Home
    | ReviewRequests Requests.Scope
    | Settings
    | Repository RepositoryLocation
    | Review ReviewLocation
    | NotFound String


type alias RepositoryLocation =
    { repository : RepositoryId
    , view : RepositoryView
    }


{-| Each repository tab owns only the location fields it can use.
-}
type RepositoryView
    = FilesView FilesLocation
    | CommitsView (Maybe String)
    | PullsView PullRequestState


type alias FilesLocation =
    { ref : Maybe String
    , file : Maybe OpenFile
    , search : Search
    }


{-| An open repository file, optionally at a line or range (GitHub's `#L42`).
-}
type alias OpenFile =
    { path : String
    , line : Maybe Target.BlobRange
    }


type Search
    = NoSearch
    | Search String SearchMode


type alias ReviewLocation =
    { repository : RepositoryId
    , subject : ReviewSubject
    , target : Maybe Target
    }


{-| Only pull requests have commit and collaboration views.
-}
type ReviewSubject
    = PullRequest Int PullView
    | Compare String (Maybe String)
    | Commit String (Maybe String)


type PullView
    = PullFiles (Maybe String)
    | PullConversation (Maybe String)
    | PullSince Oid Oid (Maybe String)
    | PullDescription
    | PullCommits
    | PullCommitFiles String (Maybe String)


type alias PullRequestRef =
    { repository : RepositoryId
    , number : Int
    }


type GithubInputError
    = UnparseableUrl
    | ForeignHost
    | UnsupportedLocation


fromUrl : Url -> Route
fromUrl url =
    case decodedSegments url.path of
        Nothing ->
            NotFound url.path

        Just segments ->
            parseSegments segments (queryOptions url.query url.fragment)
                |> Maybe.withDefault (NotFound url.path)


{-| Accepts GitHub (or Hunker) URLs for repositories, reviews and review requests.
-}
fromGithubString : String -> Result GithubInputError Route
fromGithubString raw =
    let
        normalized =
            if String.startsWith "github.com/" raw then
                "https://" ++ raw

            else
                raw
    in
    case Url.fromString normalized of
        Nothing ->
            Err UnparseableUrl

        Just url ->
            if List.member url.host [ "github.com", "www.github.com", "localhost", "127.0.0.1" ] then
                case fromUrl url of
                    (Repository _) as route ->
                        Ok route

                    (Review _) as route ->
                        Ok route

                    (ReviewRequests _) as route ->
                        Ok route

                    Home ->
                        Err UnsupportedLocation

                    Settings ->
                        Err UnsupportedLocation

                    NotFound _ ->
                        Err UnsupportedLocation

            else
                Err ForeignHost


parseSegments : List String -> QueryOptions -> Maybe Route
parseSegments segments options =
    let
        repository owner name view =
            Just (Repository { repository = Git.repositoryId owner name, view = view })

        review owner name subject =
            let
                target =
                    case ( subject, options.target ) of
                        ( PullRequest _ (PullFiles _), _ ) ->
                            options.target

                        ( _, Just (Target.Comment _) ) ->
                            Nothing

                        ( PullRequest _ (PullConversation _), _ ) ->
                            Nothing

                        ( PullRequest _ PullDescription, _ ) ->
                            Nothing

                        ( PullRequest _ PullCommits, _ ) ->
                            Nothing

                        _ ->
                            options.target
            in
            Just (Review { repository = Git.repositoryId owner name, subject = subject, target = target })

        files ref path =
            FilesView { ref = ref, file = Maybe.map (\filePath -> { path = filePath, line = options.line }) path, search = options.search }
    in
    case segments of
        [] ->
            Just Home

        [ "settings" ] ->
            Just Settings

        [ "pulls", "review-requested" ] ->
            Just (ReviewRequests options.requestScope)

        [ "pulls", "reviews" ] ->
            Just (ReviewRequests options.requestScope)

        [ "repo", owner, name ] ->
            repository owner name (files Nothing Nothing)

        owner :: name :: "pull" :: number :: rest ->
            String.toInt number
                |> Maybe.andThen (\pull -> parsePull rest options |> Maybe.map (PullRequest pull))
                |> Maybe.andThen (review owner name)

        owner :: name :: "compare" :: ((_ :: _) as range) ->
            review owner name (Compare (String.join "/" range) options.file)

        [ owner, name, "commit", sha ] ->
            review owner name (Commit sha options.file)

        owner :: name :: "blob" :: reference :: ((_ :: _) as filePath) ->
            repository owner name (files (Just reference) (Just (String.join "/" filePath)))

        [ owner, name, "tree", reference ] ->
            repository owner name (files (Just reference) Nothing)

        [ owner, name, "pulls" ] ->
            repository owner name (PullsView options.pullState)

        [ owner, name, "commits" ] ->
            repository owner name (CommitsView Nothing)

        owner :: name :: "commits" :: ((_ :: _) as reference) ->
            repository owner name (CommitsView (Just (String.join "/" reference)))

        [ owner, name ] ->
            repository owner name (files Nothing options.file)

        _ ->
            Nothing


parsePull : List String -> QueryOptions -> Maybe PullView
parsePull rest options =
    case rest of
        [] ->
            if options.conversation /= Nothing then
                Just (PullConversation options.conversation)

            else if options.description then
                Just PullDescription

            else
                Just (PullFiles options.file)

        [ "files" ] ->
            Just (PullFiles options.file)

        -- GitHub's newer pull request page calls the files tab `changes`.
        [ "changes" ] ->
            Just (PullFiles options.file)

        "files" :: ((_ :: _) as path) ->
            Just (PullFiles (Just (String.join "/" path)))

        [ "conversation" ] ->
            Just (PullConversation options.conversation)

        [ "since", from, head ] ->
            Maybe.map2 (\base tip -> PullSince base tip options.file) (Git.oidFromString from) (Git.oidFromString head)

        [ "description" ] ->
            Just PullDescription

        [ "commits" ] ->
            Just PullCommits

        [ "commits", sha ] ->
            Just (PullCommitFiles sha options.file)

        _ ->
            Nothing


toPath : Route -> String
toPath route =
    case route of
        Home ->
            "/"

        ReviewRequests scope ->
            "/pulls/reviews" ++ Url.Builder.toQuery (Requests.scopeQuery scope)

        Settings ->
            "/settings"

        NotFound path ->
            path

        Repository location ->
            repositoryPath location

        Review location ->
            reviewPath location ++ (location.target |> Maybe.map (Target.fragment >> (++) "#") |> Maybe.withDefault "")


repositoryPath : RepositoryLocation -> String
repositoryPath location =
    let
        prefix =
            repositoryPrefix location.repository
    in
    case location.view of
        FilesView files ->
            case ( files.file, files.ref ) of
                ( Just file, reference ) ->
                    prefix
                        ++ "/blob/"
                        ++ Url.percentEncode (Maybe.withDefault "HEAD" reference)
                        ++ "/"
                        ++ encodePath file.path
                        ++ Url.Builder.toQuery (searchQuery files.search)
                        ++ (file.line |> Maybe.map (Target.blobFragment >> (++) "#") |> Maybe.withDefault "")

                ( Nothing, Just reference ) ->
                    prefix ++ "/tree/" ++ Url.percentEncode reference ++ Url.Builder.toQuery (searchQuery files.search)

                ( Nothing, Nothing ) ->
                    prefix ++ Url.Builder.toQuery (searchQuery files.search)

        CommitsView Nothing ->
            prefix ++ "/commits"

        CommitsView (Just reference) ->
            prefix ++ "/commits/" ++ encodePath reference

        PullsView OpenPulls ->
            prefix ++ "/pulls"

        PullsView state ->
            prefix ++ "/pulls" ++ Url.Builder.toQuery [ Url.Builder.string "state" (Repository.pullRequestStateToString state) ]


searchQuery : Search -> List Url.Builder.QueryParameter
searchQuery search =
    case search of
        NoSearch ->
            []

        Search query LiteralSearch ->
            [ Url.Builder.string "q" query ]

        Search query mode ->
            [ Url.Builder.string "q" query, Url.Builder.string "search" (Repository.searchModeToString mode) ]


reviewPath : ReviewLocation -> String
reviewPath location =
    let
        prefix =
            repositoryPrefix location.repository

        withFile file path =
            path ++ Url.Builder.toQuery (List.map (Url.Builder.string "file") (maybeToList file))
    in
    case location.subject of
        PullRequest number view ->
            let
                pull =
                    prefix ++ "/pull/" ++ String.fromInt number
            in
            case view of
                PullFiles Nothing ->
                    pull ++ "/files"

                PullFiles (Just path) ->
                    pull ++ "/files/" ++ encodePath path

                PullConversation anchor ->
                    pull ++ "/conversation" ++ (Maybe.map ((++) "#") anchor |> Maybe.withDefault "")

                PullSince from head file ->
                    withFile file (pull ++ "/since/" ++ Git.oidToString from ++ "/" ++ Git.oidToString head)

                PullDescription ->
                    pull ++ "/description"

                PullCommits ->
                    pull ++ "/commits"

                PullCommitFiles sha file ->
                    withFile file (pull ++ "/commits/" ++ Url.percentEncode sha)

        Compare range file ->
            withFile file (prefix ++ "/compare/" ++ Url.percentEncode range)

        Commit sha file ->
            withFile file (prefix ++ "/commit/" ++ Url.percentEncode sha)


repositoryPrefix : RepositoryId -> String
repositoryPrefix repository =
    "/" ++ Url.percentEncode (Git.repositoryOwner repository) ++ "/" ++ Url.percentEncode (Git.repositoryName repository)


{-| The GitHub URL whose immutable diff a review location renders.
-}
diffUrl : ReviewLocation -> String
diffUrl location =
    let
        repository =
            "https://github.com/" ++ Git.repositoryToString location.repository
    in
    case location.subject of
        PullRequest _ (PullSince from head _) ->
            repository ++ "/compare/" ++ Git.oidToString from ++ "..." ++ Git.oidToString head

        PullRequest _ (PullCommitFiles sha _) ->
            repository ++ "/commit/" ++ sha

        PullRequest number _ ->
            repository ++ "/pull/" ++ String.fromInt number

        Compare range _ ->
            repository ++ "/compare/" ++ Url.percentEncode range

        Commit sha _ ->
            repository ++ "/commit/" ++ sha


{-| Two locations that load the same immutable diff differ only in selection.
-}
sameDiff : ReviewLocation -> ReviewLocation -> Bool
sameDiff first second =
    diffUrl first == diffUrl second


{-| Whether two routes show the same screen. Selecting another file of one
review diff stays on its screen; any other move is a new screen, which starts
at the top as a page load would.
-}
sameScreen : Route -> Route -> Bool
sameScreen first second =
    screen first == screen second


screen : Route -> Route
screen route =
    case route of
        Review location ->
            Review (deselect location)

        Repository _ ->
            route

        Home ->
            route

        ReviewRequests _ ->
            route

        Settings ->
            route

        NotFound _ ->
            route


deselect : ReviewLocation -> ReviewLocation
deselect location =
    { location
        | target = Nothing
        , subject =
            case location.subject of
                PullRequest number (PullFiles _) ->
                    PullRequest number (PullFiles Nothing)

                PullRequest number (PullConversation _) ->
                    PullRequest number (PullConversation Nothing)

                PullRequest number (PullSince from head _) ->
                    PullRequest number (PullSince from head Nothing)

                PullRequest number PullDescription ->
                    PullRequest number PullDescription

                PullRequest number PullCommits ->
                    PullRequest number PullCommits

                PullRequest number (PullCommitFiles sha _) ->
                    PullRequest number (PullCommitFiles sha Nothing)

                Compare range _ ->
                    Compare range Nothing

                Commit sha _ ->
                    Commit sha Nothing
    }


{-| The pull request whose own head this location shows. A commit selected
inside a pull request is pinned on purpose: it has no live head, review
threads, or composer.
-}
pullRequest : ReviewLocation -> Maybe PullRequestRef
pullRequest location =
    case location.subject of
        PullRequest number (PullFiles _) ->
            Just { repository = location.repository, number = number }

        PullRequest number (PullConversation _) ->
            Just { repository = location.repository, number = number }

        PullRequest _ (PullSince _ _ _) ->
            Nothing

        PullRequest number PullDescription ->
            Just { repository = location.repository, number = number }

        PullRequest number PullCommits ->
            Just { repository = location.repository, number = number }

        PullRequest _ (PullCommitFiles _ _) ->
            Nothing

        Compare _ _ ->
            Nothing

        Commit _ _ ->
            Nothing


pullRequestUrl : PullRequestRef -> String
pullRequestUrl pull =
    "https://github.com/" ++ Git.repositoryToString pull.repository ++ "/pull/" ++ String.fromInt pull.number


blobUrl : RepositoryId -> Oid -> String -> String
blobUrl repository oid path =
    "https://github.com/" ++ Git.repositoryToString repository ++ "/blob/" ++ Git.oidToString oid ++ "/" ++ encodePath path


reviewLabel : ReviewLocation -> String
reviewLabel location =
    case location.subject of
        PullRequest number _ ->
            "#" ++ String.fromInt number

        Compare range _ ->
            range

        Commit sha _ ->
            String.left 7 sha


selectedPath : ReviewLocation -> Maybe String
selectedPath location =
    case location.subject of
        PullRequest _ (PullFiles path) ->
            path

        PullRequest _ (PullConversation _) ->
            Nothing

        PullRequest _ (PullSince _ _ path) ->
            path

        PullRequest _ PullDescription ->
            Nothing

        PullRequest _ PullCommits ->
            Nothing

        PullRequest _ (PullCommitFiles _ path) ->
            path

        Compare _ path ->
            path

        Commit _ path ->
            path


{-| Selecting a file from the description or commit list opens the files view.
-}
selectFile : String -> ReviewLocation -> ReviewLocation
selectFile path location =
    let
        selected =
            Just path
    in
    { location
        | target = Nothing
        , subject =
            case location.subject of
                PullRequest number (PullFiles _) ->
                    PullRequest number (PullFiles selected)

                PullRequest number (PullConversation _) ->
                    PullRequest number (PullFiles selected)

                PullRequest number (PullSince from head _) ->
                    PullRequest number (PullSince from head selected)

                PullRequest number PullDescription ->
                    PullRequest number (PullFiles selected)

                PullRequest number PullCommits ->
                    PullRequest number (PullFiles selected)

                PullRequest number (PullCommitFiles sha _) ->
                    PullRequest number (PullCommitFiles sha selected)

                Compare range _ ->
                    Compare range selected

                Commit sha _ ->
                    Commit sha selected
    }


decodedSegments : String -> Maybe (List String)
decodedSegments path =
    path
        |> String.split "/"
        |> List.filter ((/=) "")
        |> List.map Url.percentDecode
        |> List.foldr (Maybe.map2 (::)) (Just [])


encodePath : String -> String
encodePath path =
    path
        |> String.split "/"
        |> List.map Url.percentEncode
        |> String.join "/"


maybeToList : Maybe a -> List a
maybeToList maybe =
    case maybe of
        Just value ->
            [ value ]

        Nothing ->
            []


type alias QueryOptions =
    { search : Search
    , pullState : PullRequestState
    , requestScope : Requests.Scope
    , target : Maybe Target
    , conversation : Maybe String
    , description : Bool
    , file : Maybe String
    , line : Maybe Target.BlobRange
    }


queryOptions : Maybe String -> Maybe String -> QueryOptions
queryOptions query fragment =
    let
        pairs =
            query
                |> Maybe.withDefault ""
                |> String.split "&"
                |> List.filterMap
                    (\part ->
                        case String.split "=" part of
                            key :: valueParts ->
                                Maybe.map2 Tuple.pair
                                    (Url.percentDecode (String.replace "+" " " key))
                                    (Url.percentDecode (String.replace "+" " " (String.join "=" valueParts)))

                            [] ->
                                Nothing
                    )

        find key =
            pairs
                |> List.filter (Tuple.first >> (==) key)
                |> List.head
                |> Maybe.map Tuple.second
                |> Maybe.andThen nonEmpty
    in
    { search =
        case find "q" of
            Just text ->
                Search text
                    (find "search"
                        |> Maybe.andThen Repository.searchModeFromString
                        |> Maybe.withDefault LiteralSearch
                    )

            Nothing ->
                NoSearch
    , pullState =
        find "state"
            |> Maybe.andThen Repository.pullRequestStateFromString
            |> Maybe.withDefault OpenPulls
    , requestScope =
        find "scope"
            |> Maybe.andThen Requests.scopeFromString
            |> Maybe.withDefault Requests.All
    , file = find "file"
    , line = Maybe.andThen Target.parseBlob fragment
    , target = Maybe.andThen Target.parse fragment
    , conversation =
        fragment
            |> Maybe.andThen
                (\anchor ->
                    if List.any (\prefix -> String.startsWith prefix anchor && String.toInt (String.dropLeft (String.length prefix) anchor) /= Nothing) [ "issuecomment-", "pullrequestreview-" ] then
                        Just anchor

                    else
                        Nothing
                )
    , description = Maybe.map (String.startsWith "issue-") fragment == Just True
    }


nonEmpty : String -> Maybe String
nonEmpty value =
    if value == "" then
        Nothing

    else
        Just value
