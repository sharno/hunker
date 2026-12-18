module Hunker.Review.ReviewerRequests exposing
    ( Change(..)
    , ChangeRequest
    , Model
    , Picker(..)
    , SearchRequest
    , beginChange
    , change
    , changeFailed
    , changed
    , close
    , init
    , open
    , picker
    , search
    , searchDue
    , searchFailed
    , searchLoaded
    )

{-| Asking people and teams to review one pull request: the reviewer picker
and the one request change in flight.

Searches are numbered. Typing starts a new number and the page sends it after
a short pause, so only the latest query reaches GitHub, and an answer to an
older search never replaces newer results. A change answers with the pull
request's status, which `Hunker.Review.Landing` owns.

-}

import Hunker.ApiError exposing (ApiError)
import Hunker.Domain.Landing exposing (Candidate, ReviewerChange)
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Session as Session


type Model
    = Model Details


type alias Details =
    { session : Session.Id
    , searches : Int
    , picker : Picker
    , change : Change
    }


{-| An open picker keeps the last results on screen while a newer search
runs.
-}
type Picker
    = Hidden
    | Shown String (Remote SearchRequest ApiError (List Candidate))


{-| A refused change stays until the next one.
-}
type Change
    = Idle (Maybe ( ReviewerChange, ApiError ))
    | Sending ChangeRequest


type SearchRequest
    = SearchRequest Session.Id Int


type ChangeRequest
    = ChangeRequest Session.Id ReviewerChange


init : Session.Id -> Model
init session =
    Model { session = session, searches = 0, picker = Hidden, change = Idle Nothing }


picker : Model -> Picker
picker (Model details) =
    details.picker


change : Model -> Change
change (Model details) =
    details.change


current : Details -> SearchRequest
current details =
    SearchRequest details.session details.searches


{-| Opening lists GitHub's suggestions and the viewer's teams at once.
-}
open : Model -> Maybe ( Model, SearchRequest )
open (Model details) =
    case details.picker of
        Hidden ->
            let
                next =
                    { details | searches = details.searches + 1 }
            in
            Just ( Model { next | picker = Shown "" (Loading (current next)) }, current next )

        Shown _ _ ->
            Nothing


close : Model -> Model
close (Model details) =
    Model { details | picker = Hidden }


{-| Records the query and numbers a search for it, which the page sends once
typing pauses. The browser reports a popover opening a task after the click,
so typing can arrive first; it shows the picker with the query.
-}
search : String -> Model -> ( Model, SearchRequest )
search query (Model details) =
    let
        next =
            { details | searches = details.searches + 1 }

        results =
            case details.picker of
                Shown _ shown ->
                    shown

                Hidden ->
                    NotAsked
    in
    ( Model { next | picker = Shown query results }, current next )


{-| Starts a paused search if no newer typing replaced it, and returns its
query.
-}
searchDue : SearchRequest -> Model -> Maybe ( Model, String )
searchDue request (Model details) =
    case details.picker of
        Shown query results ->
            if request == current details then
                Just
                    ( Model
                        { details
                            | picker =
                                Shown query
                                    (case results of
                                        Success _ candidates ->
                                            Success request candidates

                                        NotAsked ->
                                            Loading request

                                        Loading _ ->
                                            Loading request

                                        Failure _ _ ->
                                            Loading request
                                    )
                        }
                    , query
                    )

            else
                Nothing

        Hidden ->
            Nothing


answered : SearchRequest -> (String -> Picker) -> Model -> Model
answered request settle ((Model details) as model) =
    case details.picker of
        Shown query _ ->
            if request == current details then
                Model { details | picker = settle query }

            else
                model

        Hidden ->
            model


searchLoaded : SearchRequest -> List Candidate -> Model -> Model
searchLoaded request candidates =
    answered request (\query -> Shown query (Success request candidates))


searchFailed : SearchRequest -> ApiError -> Model -> Model
searchFailed request error =
    answered request (\query -> Shown query (Failure request error))


{-| A change in flight is never replaced.
-}
beginChange : ReviewerChange -> Model -> Maybe ( Model, ChangeRequest )
beginChange reviewerChange (Model details) =
    case details.change of
        Idle _ ->
            let
                request =
                    ChangeRequest details.session reviewerChange
            in
            Just ( Model { details | change = Sending request }, request )

        Sending _ ->
            Nothing


{-| Settles the change in flight; `Nothing` for an answer to another one, so
the page leaves the status alone.
-}
changed : ChangeRequest -> Model -> Maybe Model
changed request (Model details) =
    case details.change of
        Sending active ->
            if active == request then
                Just (Model { details | change = Idle Nothing })

            else
                Nothing

        Idle _ ->
            Nothing


changeFailed : ChangeRequest -> ApiError -> Model -> Model
changeFailed ((ChangeRequest _ reviewerChange) as request) error ((Model details) as model) =
    case details.change of
        Sending active ->
            if active == request then
                Model { details | change = Idle (Just ( reviewerChange, error )) }

            else
                model

        Idle _ ->
            model
