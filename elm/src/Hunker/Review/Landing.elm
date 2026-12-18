module Hunker.Review.Landing exposing
    ( Action(..)
    , Model
    , Request
    , StatusRequest
    , Submission
    , beginLanding
    , beginStatus
    , cancel
    , chooseMethod
    , chosenMethod
    , confirm
    , init
    , landed
    , landingAction
    , landingFailed
    , replaceStatus
    , snapshot
    , status
    , statusFailed
    , statusLoaded
    )

{-| Landing one pull request: its merge state, its stack, and the one merge
action in flight.

Status checks are numbered. A landing response carries the newest status, so
it retires every check started before it, and a check that answers late can
never put an older state back on screen.

-}

import Hunker.ApiError exposing (ApiError)
import Hunker.Domain.Git exposing (Oid)
import Hunker.Domain.Landing exposing (MergeAction, MergeMethod, Methods, PullStatus)
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Session as Session
import Hunker.Route exposing (PullRequestRef)


type Model
    = Model Details


type alias Details =
    { session : Session.Id
    , pull : PullRequestRef
    , checks : Int
    , status : Remote StatusRequest ApiError PullStatus
    , method : Maybe MergeMethod
    , action : Action
    }


{-| Landing an open pull request takes two clicks; removing it from the queue
or turning auto-merge off takes one. A refusal stays until the next action.
-}
type Action
    = Idle (Maybe ApiError)
    | Confirming MergeAction
    | Sending Request


type StatusRequest
    = StatusRequest Session.Id Int


type Request
    = Request Session.Id MergeAction


type alias Submission =
    { request : Request
    , pull : PullRequestRef
    , headOid : Oid
    , action : MergeAction
    }


init : Session.Id -> PullRequestRef -> Model
init session pull =
    Model
        { session = session
        , pull = pull
        , checks = 0
        , status = NotAsked
        , method = Nothing
        , action = Idle Nothing
        }


snapshot : Model -> Model
snapshot ((Model details) as model) =
    case details.status of
        Success _ _ ->
            model

        _ ->
            init details.session details.pull


status : Model -> Remote StatusRequest ApiError PullStatus
status (Model details) =
    details.status


landingAction : Model -> Action
landingAction (Model details) =
    details.action


{-| The method the merge button uses: the reviewer's pick while the
repository still allows it, otherwise the viewer's default.
-}
chosenMethod : Methods -> Model -> MergeMethod
chosenMethod methods (Model details) =
    case details.method of
        Just picked ->
            if List.member picked (methods.default :: methods.others) then
                picked

            else
                methods.default

        Nothing ->
            methods.default


{-| Starts a status check. A loaded status stays on screen while it is
checked again; a check never starts while an action is in flight, because the
action's response carries the status.
-}
beginStatus : Model -> Maybe ( Model, StatusRequest )
beginStatus (Model details) =
    let
        request =
            StatusRequest details.session (details.checks + 1)

        started remote =
            Just ( Model { details | checks = details.checks + 1, status = remote }, request )
    in
    case ( details.action, details.status ) of
        ( Sending _, _ ) ->
            Nothing

        ( _, Loading _ ) ->
            Nothing

        ( _, NotAsked ) ->
            started (Loading request)

        ( _, Failure _ _ ) ->
            started (Loading request)

        ( _, Success _ value ) ->
            started (Success request value)


isCurrent : StatusRequest -> Details -> Bool
isCurrent request details =
    request == StatusRequest details.session details.checks


statusLoaded : StatusRequest -> PullStatus -> Model -> Model
statusLoaded request value ((Model details) as model) =
    if isCurrent request details then
        Model { details | status = Success request value }

    else
        model


{-| A failed first check is shown; a failed recheck keeps the loaded status,
as a background poll settles silently.
-}
statusFailed : StatusRequest -> ApiError -> Model -> Model
statusFailed request error ((Model details) as model) =
    case details.status of
        Loading _ ->
            if isCurrent request details then
                Model { details | status = Failure request error }

            else
                model

        NotAsked ->
            model

        Failure _ _ ->
            model

        Success _ _ ->
            model


chooseMethod : MergeMethod -> Model -> Model
chooseMethod method ((Model details) as model) =
    case details.action of
        Idle _ ->
            Model { details | method = Just method, action = Idle Nothing }

        Confirming _ ->
            Model { details | method = Just method, action = Idle Nothing }

        Sending _ ->
            model


confirm : MergeAction -> Model -> Model
confirm action ((Model details) as model) =
    case details.action of
        Idle _ ->
            Model { details | action = Confirming action }

        Confirming _ ->
            Model { details | action = Confirming action }

        Sending _ ->
            model


cancel : Model -> Model
cancel ((Model details) as model) =
    case details.action of
        Confirming _ ->
            Model { details | action = Idle Nothing }

        Idle _ ->
            model

        Sending _ ->
            model


{-| Sends an action pinned to the reviewed head. An action in flight is never
replaced.
-}
beginLanding : MergeAction -> Model -> Maybe ( Model, Submission )
beginLanding action (Model details) =
    let
        request =
            Request details.session action

        start =
            Just
                ( Model { details | action = Sending request }
                , { request = request, pull = details.pull, headOid = Session.headOid details.session, action = action }
                )
    in
    case details.action of
        Idle _ ->
            start

        Confirming _ ->
            start

        Sending _ ->
            Nothing


landed : Request -> PullStatus -> Model -> Model
landed request value ((Model details) as model) =
    case details.action of
        Sending active ->
            if active == request then
                let
                    checks =
                        details.checks + 1
                in
                Model
                    { details
                        | checks = checks
                        , status = Success (StatusRequest details.session checks) value
                        , action = Idle Nothing
                    }

            else
                model

        Idle _ ->
            model

        Confirming _ ->
            model


{-| Shows a status another action answered with, such as a reviewer request.
It retires every check started before it.
-}
replaceStatus : PullStatus -> Model -> Model
replaceStatus value (Model details) =
    let
        checks =
            details.checks + 1
    in
    Model { details | checks = checks, status = Success (StatusRequest details.session checks) value }


landingFailed : Request -> ApiError -> Model -> Model
landingFailed request error ((Model details) as model) =
    case details.action of
        Sending active ->
            if active == request then
                Model { details | action = Idle (Just error) }

            else
                model

        Idle _ ->
            model

        Confirming _ ->
            model
