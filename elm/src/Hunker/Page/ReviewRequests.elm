module Hunker.Page.ReviewRequests exposing (Model, Msg, init, update, view)

import Html exposing (Html, a, button, div, h1, header, input, main_, nav, p, span, strong, text)
import Html.Attributes exposing (attribute, class, disabled, href, placeholder, type_, value)
import Html.Events exposing (onClick, onInput)
import Hunker.Api as Api
import Hunker.ApiError as ApiError exposing (ApiError)
import Hunker.Domain.ReviewRequests exposing (Inbox, Scope(..))
import Hunker.Effect as Effect exposing (Effect)
import Hunker.Route as Route
import Hunker.View.ReviewRequests as ListView


type alias Model =
    { query : String
    , scope : Scope
    , requests : Requests
    }


type Visit
    = Visit Int


type Requests
    = Loading Visit (Maybe Inbox)
    | Failure Visit (Maybe Inbox) ApiError
    | Success Visit Inbox


type Msg
    = ChangedQuery String
    | Refresh
    | Received Visit (Result ApiError Inbox)


init : Int -> Scope -> String -> ( Model, Effect Msg )
init visit scope query =
    load (Visit visit) scope query Nothing


load : Visit -> Scope -> String -> Maybe Inbox -> ( Model, Effect Msg )
load visit scope query previous =
    ( { scope = scope, query = query, requests = Loading visit previous }
    , Api.fetchReviewRequests scope (Ok >> Received visit) (Err >> Received visit)
    )


update : Msg -> Model -> ( Model, Effect Msg )
update msg model =
    case ( msg, model.requests ) of
        ( ChangedQuery query, _ ) ->
            ( { model | query = query }, Effect.none )

        ( Refresh, Success visit inbox ) ->
            load visit model.scope model.query (Just inbox)

        ( Refresh, Failure visit previous _ ) ->
            load visit model.scope model.query previous

        ( Refresh, Loading _ _ ) ->
            ( model, Effect.none )

        ( Received visit result, Loading active previous ) ->
            if visit /= active then
                ( model, Effect.none )

            else
                case result of
                    Ok inbox ->
                        ( { model | requests = Success visit inbox }, Effect.none )

                    Err error ->
                        ( { model | requests = Failure visit previous error }, Effect.none )

        ( Received _ _, Success _ _ ) ->
            ( model, Effect.none )

        ( Received _ _, Failure _ _ _ ) ->
            ( model, Effect.none )


view : Model -> Html Msg
view model =
    let
        ( snapshot, refresh, feedback ) =
            case model.requests of
                Loading _ Nothing ->
                    ( Nothing
                    , refreshButton True "Refresh"
                    , div [ class "page-state", attribute "role" "status" ]
                        [ span [ class "loading-spinner" ] []
                        , strong [] [ text "Loading review requests…" ]
                        ]
                    )

                Loading _ (Just inbox) ->
                    ( Just inbox, refreshButton True "Refreshing…", text "" )

                Failure _ previous error ->
                    ( previous
                    , refreshButton False "Try again"
                    , p [ class "requests-error", attribute "role" "alert" ] [ text (ApiError.message error) ]
                    )

                Success _ inbox ->
                    ( Just inbox, refreshButton False "Refresh", text "" )
    in
    main_ [ class "home-page review-requests" ]
        [ header [ class "home-heading" ]
            [ div []
                [ h1 [] [ text "Review requests" ]
                , p [] [ text "Open pull requests waiting for you or your teams." ]
                ]
            , div [ class "requests-controls" ]
                [ input
                    [ type_ "search"
                    , attribute "id" "review-request-filter"
                    , attribute "aria-label" "Filter review requests"
                    , placeholder "Filter by repository, title, or author"
                    , value model.query
                    , onInput ChangedQuery
                    ]
                    []
                , refresh
                ]
            ]
        , nav [ class "request-scopes", attribute "aria-label" "Review request filters" ]
            (List.map (scopeLink model.scope) [ ( All, "All" ), ( Direct, "Direct" ), ( Teams, "Teams" ) ])
        , feedback
        , case snapshot of
            Nothing ->
                text ""

            Just inbox ->
                ListView.view model.query inbox
        ]


scopeLink : Scope -> ( Scope, String ) -> Html Msg
scopeLink active ( scope, label ) =
    a
        [ href (Route.toPath (Route.ReviewRequests scope))
        , attribute "aria-current"
            (if scope == active then
                "page"

             else
                "false"
            )
        ]
        [ text label ]


refreshButton : Bool -> String -> Html Msg
refreshButton busy label =
    button [ type_ "button", disabled busy, onClick Refresh ] [ text label ]
