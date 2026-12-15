module Hunker.Repository.Pulls exposing (Footer(..), Identity, Model, Snapshot, Status(..), failed, identityPage, identityRepository, identityState, init, loaded, more, refresh, snapshot, status)

import Hunker.ApiError exposing (ApiError)
import Hunker.Domain.Git exposing (RepositoryId)
import Hunker.Domain.Repository exposing (PullRequest, PullRequestState, PullRequestsPage)


type Model
    = Model Identity Load


type Snapshot
    = Snapshot { rows : List PullRequest, page : Int, hasMore : Bool }


{-| Rebuild the entire visible range before replacing it. New pull requests
can move the boundary between pages while a list is open.
-}
type Load
    = Idle Snapshot
    | LoadingPage (Maybe Snapshot)
    | FailedPage (Maybe Snapshot) ApiError
    | Refreshing Snapshot (List (List PullRequest))


type Identity
    = Identity RepositoryId PullRequestState Int Int


type Status
    = FirstLoading
    | FirstFailed ApiError
    | Empty
    | Rows (List PullRequest) Footer


type Footer
    = NoMore
    | CanLoadMore
    | LoadingMore
    | LoadMoreFailed ApiError


init : RepositoryId -> PullRequestState -> Int -> Maybe Snapshot -> ( Model, Identity )
init repository state visit previous =
    let
        request =
            Identity repository state visit 1
    in
    ( Model request
        (case previous of
            Just saved ->
                Refreshing saved []

            Nothing ->
                LoadingPage Nothing
        )
    , request
    )


identityRepository : Identity -> RepositoryId
identityRepository (Identity repository _ _ _) =
    repository


identityState : Identity -> PullRequestState
identityState (Identity _ state _ _) =
    state


identityPage : Identity -> Int
identityPage (Identity _ _ _ page) =
    page


snapshot : Model -> Maybe Snapshot
snapshot (Model _ load) =
    case load of
        Idle saved ->
            Just saved

        Refreshing saved _ ->
            Just saved

        LoadingPage previous ->
            previous

        FailedPage previous _ ->
            previous


refresh : Model -> Maybe ( Model, Identity )
refresh ((Model (Identity repo state visit _) load) as model) =
    case load of
        LoadingPage _ ->
            Nothing

        Refreshing _ _ ->
            Nothing

        Idle saved ->
            Just (init repo state visit (Just saved))

        FailedPage _ _ ->
            Just (init repo state visit (snapshot model))


loaded : Identity -> PullRequestsPage -> Model -> ( Model, Maybe Identity )
loaded request page ((Model active load) as model) =
    let
        finish rows =
            ( Model request (Idle (Snapshot { rows = rows, page = page.page, hasMore = page.hasMore })), Nothing )
    in
    if request /= active || page.page /= identityPage request then
        ( model, Nothing )

    else
        case load of
            LoadingPage Nothing ->
                finish page.pullRequests

            LoadingPage (Just (Snapshot saved)) ->
                finish (saved.rows ++ page.pullRequests)

            Refreshing ((Snapshot saved) as previous) pages ->
                let
                    received =
                        page.pullRequests :: pages
                in
                if page.hasMore && page.page < saved.page then
                    let
                        next =
                            following request
                    in
                    ( Model next (Refreshing previous received), Just next )

                else
                    finish (List.concat (List.reverse received))

            Idle _ ->
                ( model, Nothing )

            FailedPage _ _ ->
                ( model, Nothing )


following : Identity -> Identity
following (Identity repo state visit page) =
    Identity repo state visit (page + 1)


failed : Identity -> ApiError -> Model -> Model
failed request error ((Model active load) as model) =
    if request /= active then
        model

    else
        case load of
            LoadingPage previous ->
                Model active (FailedPage previous error)

            Refreshing ((Snapshot saved) as previous) _ ->
                let
                    (Identity repo state visit _) =
                        active
                in
                Model (Identity repo state visit saved.page) (Idle previous)

            Idle _ ->
                model

            FailedPage _ _ ->
                model


more : Model -> Maybe ( Model, Identity )
more (Model active load) =
    let
        start request previous =
            Just ( Model request (LoadingPage previous), request )
    in
    case load of
        Idle ((Snapshot saved) as previous) ->
            if saved.hasMore then
                start (following active) (Just previous)

            else
                Nothing

        FailedPage previous _ ->
            start active previous

        LoadingPage _ ->
            Nothing

        Refreshing _ _ ->
            Nothing


status : Model -> Status
status (Model _ load) =
    case load of
        LoadingPage Nothing ->
            FirstLoading

        FailedPage Nothing error ->
            FirstFailed error

        LoadingPage (Just (Snapshot saved)) ->
            Rows saved.rows LoadingMore

        FailedPage (Just (Snapshot saved)) error ->
            Rows saved.rows (LoadMoreFailed error)

        Refreshing (Snapshot saved) _ ->
            if List.isEmpty saved.rows then
                Empty

            else
                Rows saved.rows NoMore

        Idle (Snapshot saved) ->
            if List.isEmpty saved.rows then
                Empty

            else
                Rows saved.rows
                    (if saved.hasMore then
                        CanLoadMore

                     else
                        NoMore
                    )
