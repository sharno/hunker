module Hunker.Updates exposing (Model, Msg(..), check, indicator, init, needsAttention, update, view)

import Html exposing (Html, a, button, div, h2, p, span, text)
import Html.Attributes exposing (attribute, class, href, target, type_)
import Html.Events exposing (onClick)
import Hunker.Api as Api
import Hunker.ApiError as ApiError exposing (ApiError)
import Hunker.Domain.Updates as Updates exposing (Method(..), Report(..), Version)
import Hunker.Effect as Effect exposing (Effect)
import Hunker.View.Icon as Icon


type Model
    = Checking
    | UpToDate Version
    | Offered Version Version Method
    | Installing Version
    | Reconnecting Version Int
    | Installed Version
    | Failed ApiError


type Msg
    = Check
    | Poll
    | Install
    | Received Report
    | RequestFailed ApiError
    | Probe
    | Probed (Maybe Version)


init : Model
init =
    Checking


check : Effect Msg
check =
    Api.checkUpdates False Received RequestFailed


update : Msg -> Model -> ( Model, Effect Msg )
update msg model =
    let
        stay =
            ( model, Effect.none )

        begin refresh =
            ( Checking, Api.checkUpdates refresh Received RequestFailed )

        reconnect version attempts =
            ( Reconnecting version attempts, Effect.After 1000 Probe )

        install latest =
            ( Installing latest, Api.installUpdate latest Received RequestFailed )
    in
    case ( msg, model ) of
        ( Received (Restarting version), Checking ) ->
            reconnect version 30

        ( Received (Restarting version), Installing expected ) ->
            if expected == version then
                reconnect version 30

            else
                ( Failed (ApiError.unexpectedResponse "Unexpected update version."), Effect.none )

        ( Received (Current current), Checking ) ->
            ( UpToDate current, Effect.none )

        ( Received (Available current latest method), Checking ) ->
            ( Offered current latest method, Effect.none )

        ( RequestFailed error, Checking ) ->
            ( Failed error, Effect.none )

        ( RequestFailed error, Installing _ ) ->
            ( Failed error, Effect.none )

        ( Install, Offered _ latest Binary ) ->
            install latest

        ( Install, Offered _ latest Homebrew ) ->
            install latest

        ( Probe, Reconnecting _ _ ) ->
            ( model, Api.runningVersion (Just >> Probed) (always (Probed Nothing)) )

        ( Probed actual, Reconnecting expected remaining ) ->
            if actual == Just expected then
                ( Installed expected, Effect.none )

            else if remaining <= 1 then
                ( Failed (ApiError.transport "Hunker did not reconnect. Restart the app and check again."), Effect.none )

            else
                reconnect expected (remaining - 1)

        ( Check, Failed _ ) ->
            begin True

        ( Check, Offered _ _ _ ) ->
            begin True

        ( Check, UpToDate _ ) ->
            begin True

        ( Poll, Failed _ ) ->
            begin False

        ( Poll, Offered _ _ _ ) ->
            begin False

        ( Poll, UpToDate _ ) ->
            begin False

        _ ->
            stay


versionLabel : Version -> String
versionLabel version =
    "v" ++ Updates.toString version


needsAttention : Model -> Bool
needsAttention model =
    case model of
        Offered _ _ _ ->
            True

        Installing _ ->
            True

        Reconnecting _ _ ->
            True

        Installed _ ->
            True

        Checking ->
            False

        Failed _ ->
            False

        UpToDate _ ->
            False


indicator : Model -> msg -> Html msg -> Html msg
indicator model open hint =
    let
        ( style, label, icon ) =
            case model of
                Checking ->
                    ( "", "Checking…", Icon.ArrowDown )

                UpToDate current ->
                    ( "", versionLabel current, Icon.ArrowDown )

                Offered _ latest _ ->
                    ( " available", versionLabel latest ++ " available", Icon.ArrowDown )

                Installing _ ->
                    ( " busy", "Installing…", Icon.ArrowDown )

                Reconnecting _ _ ->
                    ( " busy", "Restarting…", Icon.ArrowDown )

                Installed latest ->
                    ( " available", "Reload " ++ versionLabel latest, Icon.Check )

                Failed _ ->
                    ( " failed", "Updates", Icon.ArrowDown )
    in
    button [ class ("app-bar-button update-indicator" ++ style), type_ "button", onClick open, attribute "aria-label" ("Hunker updates · " ++ label), attribute "title" label ]
        [ Icon.view icon, span [ class "app-bar-label" ] [ text label ], hint ]


view : Model -> Html Msg
view model =
    let
        checkButton =
            button [ type_ "button", onClick Check ] [ text "Check for updates" ]

        working label =
            div [ class "update-working", attribute "role" "status" ] [ span [ class "loading-spinner" ] [], text label ]

        details =
            case model of
                Checking ->
                    [ working "Checking for updates…" ]

                UpToDate current ->
                    [ p [] [ text ("Hunker " ++ versionLabel current ++ " is up to date.") ], checkButton ]

                Offered current latest method ->
                    [ p [] [ text ("You’re running " ++ versionLabel current ++ ". "), a [ href ("https://github.com/sharno/hunker/releases/tag/" ++ versionLabel latest), target "_blank" ] [ text ("What’s new in " ++ versionLabel latest) ] ]
                    , case method of
                        Manual ->
                            p [] [ text "This is a development build. Rebuild from source or download the release." ]

                        Homebrew ->
                            p [] [ text "Homebrew will upgrade Hunker and restart the server. This tab will stay open." ]

                        Binary ->
                            p [] [ text "Hunker will verify the download and restart the server. This tab will stay open." ]
                    , div [ class "update-actions" ]
                        [ checkButton
                        , if method == Manual then
                            text ""

                          else
                            button [ type_ "button", class "update-primary", onClick Install ] [ text ("Update to " ++ versionLabel latest) ]
                        ]
                    ]

                Installing version ->
                    [ working ("Installing Hunker " ++ versionLabel version ++ "…") ]

                Reconnecting version _ ->
                    [ working ("Waiting for Hunker " ++ versionLabel version ++ " to restart…") ]

                Installed version ->
                    [ p [ attribute "role" "status" ] [ text ("Hunker " ++ versionLabel version ++ " is running. Finish any drafts before reloading this tab.") ]
                    , a [ class "update-primary", href "", target "_self" ] [ text "Reload Hunker" ]
                    ]

                Failed error ->
                    [ p [ attribute "role" "alert" ] [ text (ApiError.message error) ], checkButton ]
    in
    div [ class "update-content" ] (h2 [] [ text "Hunker updates" ] :: details)
