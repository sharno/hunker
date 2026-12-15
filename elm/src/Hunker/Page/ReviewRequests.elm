module Hunker.Page.ReviewRequests exposing (Model, Msg(..), filterId, init, snapshot, update, view)

import Html exposing (Html, a, button, div, h1, header, input, main_, nav, p, span, strong, text)
import Html.Attributes exposing (attribute, class, disabled, href, placeholder, type_, value)
import Html.Events exposing (onClick, onInput)
import Hunker.Api as Api
import Hunker.ApiError as ApiError exposing (ApiError)
import Hunker.Domain.ReviewRequests exposing (Filter, Inbox, Scope(..), Team)
import Hunker.Effect as Effect exposing (Effect)
import Hunker.Keyboard as Keyboard
import Hunker.Route as Route
import Hunker.View.ReviewRequests as ListView


type alias Model =
    { filter : Filter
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
    | ToggledTeam Team String
    | ClearedTeam
    | FocusSettled
    | Refresh
    | Revalidate
    | Checked Visit Inbox (Result ApiError Inbox)
    | Received Visit (Result ApiError Inbox)


init : Maybe Inbox -> Int -> Scope -> String -> ( Model, Effect Msg )
init previous visit scope query =
    load (Visit visit) scope { query = query, team = Nothing } previous


snapshot : Model -> Maybe Inbox
snapshot model =
    case model.requests of
        Loading _ previous ->
            previous

        Failure _ previous _ ->
            previous

        Success _ inbox ->
            Just inbox


load : Visit -> Scope -> Filter -> Maybe Inbox -> ( Model, Effect Msg )
load visit scope filter previous =
    ( { scope = scope, filter = filter, requests = Loading visit previous }
    , Api.fetchReviewRequests scope (Ok >> Received visit) (Err >> Received visit)
    )


update : Msg -> Model -> ( Model, Effect Msg )
update msg model =
    let
        filter =
            model.filter
    in
    case ( msg, model.requests ) of
        ( ChangedQuery query, _ ) ->
            ( { model | filter = { filter | query = query } }, Effect.none )

        ( ToggledTeam team badgeId, _ ) ->
            let
                selected =
                    if filter.team == Just team then
                        Nothing

                    else
                        Just team
            in
            -- Removing rows above the clicked badge can replace its DOM node.
            ( { model | filter = { filter | team = selected } }, Effect.Focus badgeId FocusSettled )

        ( ClearedTeam, _ ) ->
            ( { model | filter = { filter | team = Nothing } }, Effect.Focus filterId FocusSettled )

        ( FocusSettled, _ ) ->
            ( model, Effect.none )

        ( Revalidate, Success visit inbox ) ->
            ( { model | requests = Loading visit (Just inbox) }
            , Api.fetchReviewRequests model.scope (Ok >> Checked visit inbox) (Err >> Checked visit inbox)
            )

        ( Revalidate, _ ) ->
            update Refresh model

        ( Checked visit previous result, _ ) ->
            update (Received visit (Ok (Result.withDefault previous result))) model

        ( Refresh, Success visit inbox ) ->
            load visit model.scope filter (Just inbox)

        ( Refresh, Failure visit previous _ ) ->
            load visit model.scope filter previous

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


filterId : String
filterId =
    "review-request-filter"


view : Model -> Html Msg
view model =
    let
        ( displayed, refresh, feedback ) =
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
                    , attribute "id" filterId
                    , attribute "aria-label" "Filter review requests"
                    , placeholder "Filter by repository, title, or author"
                    , value model.filter.query
                    , onInput ChangedQuery
                    ]
                    []
                , Keyboard.hint (Keyboard.Global Keyboard.FilterRequests)
                , refresh
                ]
            ]
        , nav [ class "request-scopes", attribute "aria-label" "Review request filters" ]
            (List.map (scopeLink model.scope) [ ( All, "All" ), ( Direct, "Direct" ), ( Teams, "Teams" ) ])
        , feedback
        , case displayed of
            Nothing ->
                text ""

            Just inbox ->
                ListView.view { filter = model.filter, scope = model.scope, toggleTeam = ToggledTeam, clearTeam = ClearedTeam } inbox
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
        [ text label, Keyboard.hint (Keyboard.Global (Keyboard.SetScope scope)) ]


refreshButton : Bool -> String -> Html Msg
refreshButton busy label =
    button [ type_ "button", disabled busy, onClick Refresh ] [ text label, Keyboard.hint (Keyboard.Global Keyboard.Refresh) ]
