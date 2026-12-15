module Main exposing (Model, Msg(..), init, main, update, view)

import Browser
import Browser.Events
import Browser.Navigation as Navigation
import Html exposing (Html, a, button, div, form, h2, header, input, li, main_, p, section, span, strong, text, ul)
import Html.Attributes exposing (attribute, class, classList, href, placeholder, type_, value)
import Html.Events exposing (onClick, onInput, onSubmit)
import Hunker.Api as Api
import Hunker.ApiError as ApiError exposing (ApiError)
import Hunker.CommandPalette as Palette
import Hunker.Domain.Git as Git
import Hunker.Domain.Repository as RepositoryDomain
import Hunker.Domain.ReviewRequests as Requests
import Hunker.Domain.Settings as Settings exposing (SettingsDocument, Visibility(..))
import Hunker.Effect as Effect exposing (Effect)
import Hunker.GitHub as GitHub
import Hunker.Keyboard as Keyboard
import Hunker.Page.Home as Home
import Hunker.Page.Repository as Repository
import Hunker.Page.Review as Review
import Hunker.Page.ReviewRequests as ReviewRequests
import Hunker.Page.Settings as SettingsPage
import Hunker.Recent as Recent exposing (Recent)
import Hunker.Route as Route exposing (Route)
import Hunker.Settings.Sync as SettingsSync
import Hunker.Updates as Updates
import Hunker.View.Icon as Icon
import Json.Decode as Decode
import Time
import Url exposing (Url)


type AppState
    = Booting Route
    | BootFailed Route ApiError
    | Ready SettingsSync.Sync Page


type Page
    = HomePage Home.Model
    | ReviewRequestsPage ReviewRequests.Model
    | SettingsPage SettingsPage.Model
    | RepositoryPage Repository.Model
    | ReviewPage Review.Model
    | NotFoundPage String


{-| An earlier timer must never hide a newer error, even on the same URL.
-}
type GithubAttempt
    = GithubAttempt Int


type alias GithubInput =
    { draft : String
    , attempt : GithubAttempt
    , error : Maybe Route.GithubInputError
    }


type Overlay
    = Closed
    | Shortcuts
    | Commands Palette.Model
    | UpdateDialog


type alias Cache =
    { home : Maybe RepositoryDomain.RepositoryCatalog
    , inboxes : Recent Requests.Scope Requests.Inbox
    , repositories : Repository.Cache
    , reviews : Recent String Review.Snapshot
    }


emptyCache : Cache
emptyCache =
    { home = Nothing, inboxes = Recent.empty, repositories = Repository.emptyCache, reviews = Recent.empty }


type alias Model =
    { state : AppState
    , githubInput : GithubInput
    , chord : Keyboard.Chord
    , overlay : Overlay
    , updates : Updates.Model
    , cache : Cache
    , visibility : Browser.Events.Visibility
    , visit : Int
    }


type alias RuntimeModel =
    { key : Navigation.Key
    , app : Model
    }


type Msg
    = LinkClicked Browser.UrlRequest
    | UrlChanged Url
    | PageResponse Int Msg
    | VisibilityChanged Browser.Events.Visibility
    | Revalidate
    | SettingsChecked SettingsSync.Revision (Maybe SettingsDocument)
    | SettingsLoaded SettingsDocument
    | SettingsLoadFailed ApiError
    | SettingsSaved SettingsSync.Revision SettingsDocument
    | SettingsSaveFailed SettingsSync.Revision ApiError
    | RetriedBootstrap
    | RetriedSettingsSave
    | ChangedGitHubInput String
    | SubmittedGitHubInput
    | DismissedGitHubError GithubAttempt
    | ChangedTopBar Visibility
    | TopBarFocusSettled
    | ViewportReset
    | PressedKey String
    | ToggledHelp
    | OpenedPalette
    | PaletteMsg Palette.Msg
    | OpenedUpdates
    | UpdatesMsg Updates.Msg
    | ClosedOverlay
    | ShortcutFocusSettled
    | HomeMsg Home.Msg
    | ReviewRequestsMsg ReviewRequests.Msg
    | SettingsMsg SettingsPage.Msg
    | RepositoryMsg Repository.Msg
    | ReviewMsg Review.Msg


main : Program () RuntimeModel Msg
main =
    Browser.application
        { init = runtimeInit
        , onUrlChange = UrlChanged
        , onUrlRequest = LinkClicked
        , subscriptions = .app >> subscriptions
        , update = runtimeUpdate
        , view = .app >> view
        }


init : () -> Url -> ignoredKey -> ( Model, Effect Msg )
init _ url _ =
    ( { state = Booting (Route.fromUrl url), githubInput = { draft = "", attempt = GithubAttempt 0, error = Nothing }, chord = Keyboard.idle, overlay = Closed, updates = Updates.init, visit = 0, cache = emptyCache, visibility = Browser.Events.Visible }
    , Effect.batch [ Api.loadSettings SettingsLoaded SettingsLoadFailed, Effect.map UpdatesMsg Updates.check ]
    )


runtimeInit : () -> Url -> Navigation.Key -> ( RuntimeModel, Cmd Msg )
runtimeInit flags url key =
    let
        ( app, effect ) =
            init flags url ()
    in
    ( { key = key, app = app }, Effect.perform key effect )


runtimeUpdate : Msg -> RuntimeModel -> ( RuntimeModel, Cmd Msg )
runtimeUpdate msg runtime =
    let
        ( app, effect ) =
            update msg runtime.app
    in
    ( { runtime | app = app }, Effect.perform runtime.key effect )


subscriptions : Model -> Sub Msg
subscriptions model =
    case model.state of
        Ready _ _ ->
            Sub.batch
                [ Time.every (6 * 60 * 60 * 1000) (always (UpdatesMsg Updates.Poll))
                , Browser.Events.onKeyDown (Decode.map PressedKey Keyboard.decoder)
                , Browser.Events.onVisibilityChange VisibilityChanged
                , if model.visibility == Browser.Events.Visible then
                    Time.every 120000 (always Revalidate)

                  else
                    Sub.none
                ]

        Booting _ ->
            Sub.none

        BootFailed _ _ ->
            Sub.none


revalidate : Page -> Model -> ( Model, Effect Msg )
revalidate page model =
    case page of
        RepositoryPage _ ->
            step (RepositoryMsg Repository.Revalidate) model

        ReviewPage _ ->
            step (ReviewMsg Review.Revalidate) model

        HomePage _ ->
            step (HomeMsg Home.Retried) model

        ReviewRequestsPage _ ->
            step (ReviewRequestsMsg ReviewRequests.Revalidate) model

        SettingsPage _ ->
            checkSettings model

        NotFoundPage _ ->
            unchanged model


checkSettings : Model -> ( Model, Effect Msg )
checkSettings model =
    case model.state of
        Ready sync (SettingsPage page) ->
            case SettingsSync.check sync of
                Just ( checking, revision ) ->
                    ( { model | state = Ready checking (SettingsPage page) }
                    , Api.loadSettings (Just >> SettingsChecked revision) (always (SettingsChecked revision Nothing))
                        |> Effect.map (PageResponse model.visit)
                    )

                Nothing ->
                    unchanged model

        _ ->
            unchanged model


update : Msg -> Model -> ( Model, Effect Msg )
update msg model =
    let
        ( next, effect ) =
            step msg model
    in
    -- The server verifies the persisted model before sending any excerpts.
    case next.state of
        Ready sync (ReviewPage review) ->
            case SettingsSync.status sync of
                SettingsSync.Saved _ ->
                    case Review.startHighlights (SettingsSync.value sync) review of
                        Just ( started, generate ) ->
                            ( { next | state = Ready sync (ReviewPage started) }, Effect.batch [ effect, Effect.map (PageResponse next.visit << ReviewMsg) generate ] )

                        Nothing ->
                            ( next, effect )

                _ ->
                    ( next, effect )

        _ ->
            ( next, effect )


step : Msg -> Model -> ( Model, Effect Msg )
step msg model =
    let
        field =
            model.githubInput

        clearWarning =
            { model | githubInput = { field | error = Nothing } }
    in
    case ( msg, model.state ) of
        ( PageResponse visit response, _ ) ->
            if visit == model.visit then
                step response model

            else
                unchanged model

        ( VisibilityChanged visibility, Ready _ page ) ->
            let
                next =
                    { model | visibility = visibility }
            in
            if visibility == Browser.Events.Visible && model.visibility == Browser.Events.Hidden then
                revalidate page next

            else
                unchanged next

        ( Revalidate, Ready _ page ) ->
            if model.visibility == Browser.Events.Visible then
                revalidate page model

            else
                unchanged model

        ( SettingsChecked revision result, Ready sync (SettingsPage page) ) ->
            applySettingsTransition (SettingsPage page) model ( SettingsSync.checked revision result sync, Nothing )

        ( LinkClicked (Browser.Internal url), _ ) ->
            ( model, Effect.PushUrl (Url.toString url) )

        ( LinkClicked (Browser.External url), _ ) ->
            ( model, Effect.LoadExternal url )

        ( UrlChanged url, Ready sync page ) ->
            enterRoute sync (Route.fromUrl url) (Just page) { clearWarning | overlay = Closed, chord = Keyboard.idle }

        ( UrlChanged url, BootFailed _ error ) ->
            ( { clearWarning | state = BootFailed (Route.fromUrl url) error }, Effect.none )

        ( UrlChanged url, Booting _ ) ->
            ( { clearWarning | state = Booting (Route.fromUrl url) }, Effect.none )

        ( SettingsLoaded document, Booting route ) ->
            enterRoute (SettingsSync.loaded document) route Nothing model

        ( SettingsLoaded document, BootFailed route _ ) ->
            enterRoute (SettingsSync.loaded document) route Nothing model

        ( SettingsLoadFailed error, Booting route ) ->
            ( { model | state = BootFailed route error }, Effect.none )

        ( SettingsSaved revision document, Ready sync page ) ->
            applySettingsTransition page model (SettingsSync.saved revision document sync)

        ( SettingsSaveFailed revision error, Ready sync page ) ->
            ( { model | state = Ready (SettingsSync.failed revision error sync) page }, Effect.none )

        ( RetriedBootstrap, BootFailed route _ ) ->
            ( { model | state = Booting route }, Api.loadSettings SettingsLoaded SettingsLoadFailed )

        ( RetriedSettingsSave, Ready sync page ) ->
            applySettingsTransition page model (SettingsSync.queue (SettingsSync.value sync) sync)

        ( ChangedGitHubInput draft, _ ) ->
            unchanged { model | githubInput = { field | draft = draft, error = Nothing } }

        ( SubmittedGitHubInput, _ ) ->
            case Route.fromGithubString (String.trim field.draft) of
                Ok route ->
                    ( clearWarning, Effect.PushUrl (Route.toPath route) )

                Err error ->
                    let
                        (GithubAttempt previous) =
                            field.attempt

                        attempt =
                            GithubAttempt (previous + 1)
                    in
                    ( { model | githubInput = { field | attempt = attempt, error = Just error } }
                    , Effect.After 6000 (DismissedGitHubError attempt)
                    )

        ( DismissedGitHubError attempt, _ ) ->
            if attempt == field.attempt then
                unchanged clearWarning

            else
                unchanged model

        ( ChangedTopBar visibility, Ready _ _ ) ->
            queueChanges [ Settings.SetTopBar visibility ] clearWarning
                |> addEffect
                    (Effect.Focus
                        (case visibility of
                            Collapsed ->
                                "show-top-bar"

                            Expanded ->
                                "hide-top-bar"
                        )
                        TopBarFocusSettled
                    )

        ( TopBarFocusSettled, _ ) ->
            unchanged model

        ( ViewportReset, _ ) ->
            unchanged model

        ( PressedKey key, Ready sync page ) ->
            case ( model.overlay, key ) of
                ( UpdateDialog, "Escape" ) ->
                    update ClosedOverlay model

                ( UpdateDialog, _ ) ->
                    unchanged model

                ( Commands _, "Escape" ) ->
                    update ClosedOverlay model

                ( Commands _, _ ) ->
                    unchanged model

                _ ->
                    case Keyboard.step (keyboardPage page) key model.chord of
                        ( chord, Just command ) ->
                            runShortcut sync page command { clearWarning | chord = chord }

                        ( chord, Nothing ) ->
                            unchanged { model | chord = chord }

        ( OpenedPalette, _ ) ->
            ( { clearWarning | overlay = Commands Palette.init, chord = Keyboard.idle }, Effect.Focus "command-query" ShortcutFocusSettled )

        ( PaletteMsg message, Ready sync page ) ->
            case model.overlay of
                Commands palette ->
                    case Palette.update message palette of
                        ( _, Just chosen ) ->
                            runShortcut sync page chosen { model | overlay = Closed }

                        ( next, Nothing ) ->
                            unchanged { model | overlay = Commands next }

                _ ->
                    unchanged model

        ( OpenedUpdates, _ ) ->
            unchanged { clearWarning | overlay = UpdateDialog, chord = Keyboard.idle }

        ( UpdatesMsg message, _ ) ->
            let
                ( updates, effect ) =
                    Updates.update message model.updates
            in
            ( { model | updates = updates }, Effect.map UpdatesMsg effect )

        ( ClosedOverlay, _ ) ->
            unchanged { model | overlay = Closed, chord = Keyboard.idle }

        ( ToggledHelp, _ ) ->
            toggleHelp model

        ( ShortcutFocusSettled, _ ) ->
            unchanged model

        ( HomeMsg message, Ready sync (HomePage home) ) ->
            Home.update message home |> mapPage HomePage HomeMsg sync model

        ( ReviewRequestsMsg message, Ready sync (ReviewRequestsPage requests) ) ->
            ReviewRequests.update message requests |> mapPage ReviewRequestsPage ReviewRequestsMsg sync model

        ( SettingsMsg message, Ready sync (SettingsPage settingsPage) ) ->
            let
                ( updated, changes ) =
                    SettingsPage.update message settingsPage
            in
            queueChanges changes { model | state = Ready sync (SettingsPage updated) }

        ( RepositoryMsg message, Ready sync (RepositoryPage repository) ) ->
            Repository.update message repository |> mapPage RepositoryPage RepositoryMsg sync model

        ( ReviewMsg message, Ready sync (ReviewPage review) ) ->
            let
                ( updated, effect, changes ) =
                    Review.update (SettingsSync.value sync) message review
            in
            queueChanges changes { model | state = Ready sync (ReviewPage updated) }
                |> addEffect (Effect.map (PageResponse model.visit << ReviewMsg) effect)

        -- Everything else is a response or message for a state that has since
        -- been replaced: a page message after navigating away, or a settings
        -- or boot response that arrives outside its state.
        _ ->
            unchanged model


keyboardPage : Page -> Keyboard.Page
keyboardPage page =
    case page of
        ReviewPage review ->
            let
                subject =
                    (Review.location review).subject

                forSurface diff overview =
                    case Route.surface subject of
                        Just (Route.DiffFiles _) ->
                            diff

                        _ ->
                            overview
            in
            case subject of
                Route.PullRequest _ _ ->
                    forSurface Keyboard.ReviewPage Keyboard.PullOverview

                Route.Commit _ _ ->
                    forSurface Keyboard.StandaloneDiff Keyboard.StandaloneOverview

                Route.Compare _ _ ->
                    forSurface Keyboard.StandaloneDiff Keyboard.StandaloneOverview

        RepositoryPage _ ->
            Keyboard.RepositoryPage

        HomePage _ ->
            Keyboard.OtherPage

        ReviewRequestsPage _ ->
            Keyboard.InboxPage

        SettingsPage _ ->
            Keyboard.OtherPage

        NotFoundPage _ ->
            Keyboard.OtherPage


{-| Runs one shortcut. Every shortcut but the help toggle also closes the
help dialog, as GitHub's does.
-}
runShortcut : SettingsSync.Sync -> Page -> Keyboard.Command -> Model -> ( Model, Effect Msg )
runShortcut sync page command model =
    let
        closed =
            { model | overlay = Closed }

        visit route =
            ( closed, Effect.PushUrl (Route.toPath route) )

        onReview message =
            case page of
                ReviewPage _ ->
                    update (ReviewMsg message) closed

                HomePage _ ->
                    unchanged closed

                ReviewRequestsPage _ ->
                    unchanged closed

                SettingsPage _ ->
                    unchanged closed

                RepositoryPage _ ->
                    unchanged closed

                NotFoundPage _ ->
                    unchanged closed

        toRepository view_ =
            case pageRepository page of
                Just repository ->
                    visit (Route.Repository { repository = repository, view = view_ })

                Nothing ->
                    unchanged closed
    in
    case command of
        Keyboard.Global Keyboard.OpenGitHub ->
            ( closed, githubDestination page |> Maybe.map Effect.OpenTab |> Maybe.withDefault Effect.none )

        Keyboard.Global Keyboard.OpenPalette ->
            update OpenedPalette closed

        Keyboard.Global Keyboard.ShowUpdates ->
            update OpenedUpdates closed

        Keyboard.Global Keyboard.ToggleBar ->
            update
                (ChangedTopBar
                    (if (SettingsSync.value sync).topBar == Expanded then
                        Collapsed

                     else
                        Expanded
                    )
                )
                closed

        Keyboard.Global Keyboard.GoHistory ->
            toRepository (Route.CommitsView Nothing)

        Keyboard.Global Keyboard.Refresh ->
            case page of
                ReviewRequestsPage _ ->
                    update (ReviewRequestsMsg ReviewRequests.Refresh) closed

                _ ->
                    onReview Review.Refreshed

        Keyboard.Global Keyboard.FilterRequests ->
            ( closed, Effect.Focus ReviewRequests.filterId ShortcutFocusSettled )

        Keyboard.Global (Keyboard.SetScope scope) ->
            visit (Route.ReviewRequests scope)

        Keyboard.Global Keyboard.ToggleHelp ->
            toggleHelp model

        Keyboard.Global Keyboard.Dismiss ->
            case page of
                RepositoryPage _ ->
                    update (RepositoryMsg Repository.DismissDefinition) closed

                _ ->
                    onReview (Review.ReadyMsg Review.ClosedDiffOptions)

        Keyboard.Global Keyboard.FocusLocation ->
            let
                focus =
                    Effect.Focus githubLocationId ShortcutFocusSettled
            in
            if (SettingsSync.value sync).topBar == Collapsed then
                queueChanges [ Settings.SetTopBar Expanded ] closed |> addEffect focus

            else
                ( closed, focus )

        Keyboard.Global Keyboard.GoHome ->
            visit Route.Home

        Keyboard.Global Keyboard.GoReviewRequests ->
            visit (Route.ReviewRequests Requests.All)

        Keyboard.Global Keyboard.GoSettings ->
            visit Route.Settings

        Keyboard.Global Keyboard.GoCode ->
            toRepository (Route.FilesView { ref = Nothing, file = Nothing, search = Route.NoSearch })

        Keyboard.Global Keyboard.GoPulls ->
            toRepository (Route.PullsView RepositoryDomain.OpenPulls)

        Keyboard.Review reviewCommand ->
            onReview (Review.ReadyMsg (Review.Shortcut reviewCommand))

        Keyboard.Repository Keyboard.FocusSearch ->
            ( closed, Effect.Focus "repository-search" ShortcutFocusSettled )


toggleHelp : Model -> ( Model, Effect Msg )
toggleHelp model =
    case model.overlay of
        Shortcuts ->
            unchanged { model | overlay = Closed }

        _ ->
            ( { model | overlay = Shortcuts, chord = Keyboard.idle }, Effect.Focus closeHelpId ShortcutFocusSettled )


githubDestination : Page -> Maybe String
githubDestination page =
    case page of
        ReviewPage review ->
            GitHub.url (Route.Review (Review.githubLocation review))

        _ ->
            GitHub.url (pageRoute page)


pageRepository : Page -> Maybe Git.RepositoryId
pageRepository page =
    case page of
        RepositoryPage repository ->
            Just (Repository.repositoryLocation repository).repository

        ReviewPage review ->
            Just (Review.location review).repository

        HomePage _ ->
            Nothing

        ReviewRequestsPage _ ->
            Nothing

        SettingsPage _ ->
            Nothing

        NotFoundPage _ ->
            Nothing


githubLocationId : String
githubLocationId =
    "github-location"


closeHelpId : String
closeHelpId =
    "close-keyboard-help"


mapPage : (childModel -> Page) -> (childMsg -> Msg) -> SettingsSync.Sync -> Model -> ( childModel, Effect childMsg ) -> ( Model, Effect Msg )
mapPage toPage toMsg sync model ( childModel, childEffect ) =
    ( { model | state = Ready sync (toPage childModel) }, Effect.map (PageResponse model.visit << toMsg) childEffect )


{-| The single route transition for cold loads, history moves, and pasted
URLs. A route for the page already shown navigates within it; a route to
another screen also starts at the top of the page.
-}
enterRoute : SettingsSync.Sync -> Route -> Maybe Page -> Model -> ( Model, Effect Msg )
enterRoute sync route current model =
    let
        -- File jumps and PR tabs share a session. Only leaving its owner
        -- invalidates pending reads, including a fast A -> B -> A round trip.
        open () =
            enterPage (SettingsSync.cancelCheck sync)
                route
                current
                { model | visit = model.visit + 1, cache = remember current model.cache }

        entered =
            case ( route, current ) of
                ( Route.Review location, Just (ReviewPage review) ) ->
                    if Route.sameDiff location (Review.location review) then
                        Review.navigate location review |> mapPage ReviewPage ReviewMsg sync model

                    else
                        open ()

                ( Route.Repository location, Just (RepositoryPage repository) ) ->
                    if Repository.sameCheckout location repository then
                        Repository.navigate location repository |> mapPage RepositoryPage RepositoryMsg sync model

                    else
                        open ()

                _ ->
                    if Maybe.map pageRoute current == Just route then
                        unchanged model

                    else
                        open ()
    in
    if Maybe.map (pageRoute >> Route.sameScreen route) current == Just True then
        entered

    else
        entered |> addEffect (Effect.ResetViewport ViewportReset)


remember : Maybe Page -> Cache -> Cache
remember current cache =
    case current of
        Just (HomePage home) ->
            { cache | home = Home.snapshot home }

        Just (ReviewRequestsPage requests) ->
            case ReviewRequests.snapshot requests of
                Just inbox ->
                    { cache | inboxes = Recent.put requests.scope inbox cache.inboxes }

                Nothing ->
                    cache

        Just (RepositoryPage repository) ->
            { cache | repositories = Repository.remember repository }

        Just (ReviewPage review) ->
            case Review.snapshot review of
                Just snapshot ->
                    { cache | reviews = Recent.put (Route.diffUrl (Review.location review)) snapshot cache.reviews }

                Nothing ->
                    cache

        Just (SettingsPage _) ->
            cache

        Just (NotFoundPage _) ->
            cache

        Nothing ->
            cache


pageRoute : Page -> Route
pageRoute page =
    case page of
        HomePage _ ->
            Route.Home

        ReviewRequestsPage requests ->
            Route.ReviewRequests requests.scope

        SettingsPage _ ->
            Route.Settings

        RepositoryPage repository ->
            Route.Repository (Repository.repositoryLocation repository)

        ReviewPage review ->
            Route.Review (Review.location review)

        NotFoundPage path ->
            Route.NotFound path


enterPage : SettingsSync.Sync -> Route -> Maybe Page -> Model -> ( Model, Effect Msg )
enterPage sync route current model =
    case route of
        Route.Review location ->
            let
                cache =
                    model.cache

                url =
                    Route.diffUrl location
            in
            Review.init (SettingsSync.value sync) (Recent.get url cache.reviews) location
                |> mapPage ReviewPage ReviewMsg sync { model | cache = { cache | reviews = Recent.remove url cache.reviews } }

        Route.Repository location ->
            Repository.init model.cache.repositories location |> mapPage RepositoryPage RepositoryMsg sync model

        Route.Home ->
            Home.init model.cache.home |> mapPage HomePage HomeMsg sync model

        Route.ReviewRequests scope ->
            let
                query =
                    case current of
                        Just (ReviewRequestsPage previous) ->
                            previous.filter.query

                        _ ->
                            ""
            in
            ReviewRequests.init (Recent.get scope model.cache.inboxes) model.visit scope query
                |> mapPage ReviewRequestsPage ReviewRequestsMsg sync model

        Route.Settings ->
            let
                next =
                    { model | state = Ready sync (SettingsPage SettingsPage.init) }
            in
            case current of
                Nothing ->
                    unchanged next

                Just _ ->
                    checkSettings next

        Route.NotFound path ->
            unchanged { model | state = Ready sync (NotFoundPage path) }


queueChanges : List Settings.Change -> Model -> ( Model, Effect Msg )
queueChanges changes model =
    case ( changes, model.state ) of
        ( [], _ ) ->
            unchanged model

        ( _, Ready sync page ) ->
            applySettingsTransition page model (SettingsSync.queue (List.foldl Settings.apply (SettingsSync.value sync) changes) sync)

        ( _, Booting _ ) ->
            unchanged model

        ( _, BootFailed _ _ ) ->
            unchanged model


applySettingsTransition : Page -> Model -> ( SettingsSync.Sync, Maybe SettingsSync.SaveRequest ) -> ( Model, Effect Msg )
applySettingsTransition page model ( sync, request ) =
    let
        roots settings =
            ( settings.repositoriesRoot, settings.cacheRoot )

        cache =
            case model.state of
                Ready previous _ ->
                    if roots (SettingsSync.value previous) == roots (SettingsSync.value sync) then
                        model.cache

                    else
                        emptyCache

                _ ->
                    model.cache
    in
    ( { model | state = Ready sync page, cache = cache }
    , case request of
        Just save ->
            Api.saveSettings save.settings (SettingsSaved save.revision) (SettingsSaveFailed save.revision)

        Nothing ->
            Effect.none
    )


addEffect : Effect Msg -> ( Model, Effect Msg ) -> ( Model, Effect Msg )
addEffect additional ( model, effect ) =
    ( model, Effect.batch [ effect, additional ] )


view : Model -> Browser.Document Msg
view model =
    { title = documentTitle model
    , body =
        [ div [ classList [ ( "hunker-app", True ), ( "top-bar-hidden", topBar model == Just Collapsed ) ] ]
            [ topBarView model
            , saveFailureBanner model
            , pageView model
            , overlayView model
            ]
        ]
    }


topBar : Model -> Maybe Visibility
topBar model =
    case model.state of
        Ready sync _ ->
            Just (SettingsSync.value sync).topBar

        Booting _ ->
            Nothing

        BootFailed _ _ ->
            Nothing


documentTitle : Model -> String
documentTitle model =
    case model.state of
        Ready _ (ReviewPage review) ->
            Review.title review

        Ready _ (RepositoryPage repository) ->
            Repository.repositoryName repository ++ " · Hunker"

        Ready _ (SettingsPage _) ->
            "Settings · Hunker"

        Ready _ (HomePage _) ->
            "Local repositories · Hunker"

        Ready _ (ReviewRequestsPage _) ->
            "Review requests · Hunker"

        Ready _ (NotFoundPage _) ->
            "Not found · Hunker"

        BootFailed _ _ ->
            "Could not start · Hunker"

        Booting _ ->
            "Loading · Hunker"


{-| Settings controls only appear once settings are loaded; before that the
bar offers only navigation.
-}
topBarView : Model -> Html Msg
topBarView model =
    case topBar model of
        Just Collapsed ->
            button
                [ type_ "button"
                , attribute "id" "show-top-bar"
                , classList [ ( "top-bar-reveal", True ), ( "has-update", Updates.needsAttention model.updates ) ]
                , attribute "aria-label" "Show top bar"
                , attribute "title" "Show top bar"
                , onClick (ChangedTopBar Expanded)
                ]
                [ Icon.view Icon.ArrowDown, Keyboard.hint (Keyboard.Global Keyboard.ToggleBar) ]

        Just Expanded ->
            appBar model
                [ case model.state of
                    Ready _ page ->
                        githubDestination page
                            |> Maybe.map (GitHub.navigation (pageRepository page))
                            |> Maybe.withDefault (text "")

                    _ ->
                        text ""
                , button [ class "app-bar-button command-trigger", type_ "button", attribute "aria-label" "Command palette", attribute "title" "Command palette", onClick OpenedPalette ]
                    [ Icon.view Icon.Search, Keyboard.hint (Keyboard.Global Keyboard.OpenPalette) ]
                , a
                    [ class "app-bar-button"
                    , href (Route.toPath (Route.ReviewRequests Requests.All))
                    , attribute "aria-label" "Review requests"
                    , attribute "title" "Review requests (g r)"
                    , attribute "aria-current"
                        (case model.state of
                            Ready _ (ReviewRequestsPage _) ->
                                "page"

                            _ ->
                                "false"
                        )
                    ]
                    [ Icon.view Icon.PullRequest
                    , span [ class "app-bar-label" ] [ text "Review requests" ]
                    , Keyboard.hint (Keyboard.Global Keyboard.GoReviewRequests)
                    ]
                , Updates.indicator model.updates OpenedUpdates (Keyboard.hint (Keyboard.Global Keyboard.ShowUpdates))
                , button
                    [ type_ "button"
                    , class "app-bar-button app-bar-help"
                    , attribute "aria-label" "Keyboard shortcuts"
                    , attribute "title" "Keyboard shortcuts (?)"
                    , onClick ToggledHelp
                    ]
                    [ text "?" ]
                , a [ class "app-bar-button", href "/settings", attribute "aria-label" "Settings", attribute "title" "Settings" ]
                    [ span [ class "app-bar-label" ] [ text "Settings" ]
                    , span [ class "app-bar-settings-icon", attribute "aria-hidden" "true" ] [ Icon.view Icon.Gear ]
                    , Keyboard.hint (Keyboard.Global Keyboard.GoSettings)
                    ]
                , button
                    [ type_ "button"
                    , attribute "id" "hide-top-bar"
                    , class "top-bar-toggle"
                    , attribute "aria-label" "Hide top bar"
                    , attribute "title" "Hide top bar"
                    , onClick (ChangedTopBar Collapsed)
                    ]
                    [ Icon.view Icon.ArrowUp, Keyboard.hint (Keyboard.Global Keyboard.ToggleBar) ]
                ]

        Nothing ->
            appBar model []


appBar : Model -> List (Html Msg) -> Html Msg
appBar model actions =
    let
        field =
            model.githubInput

        dismiss =
            DismissedGitHubError field.attempt

        -- Tabbing to Open or Dismiss is still inside this form.
        leftForm =
            Decode.oneOf [ Decode.at [ "relatedTarget", "form", "id" ] Decode.string, Decode.succeed "" ]
                |> Decode.andThen
                    (\formId ->
                        if formId == "github-url-form" then
                            Decode.fail "still in the URL form"

                        else
                            Decode.succeed dismiss
                    )
    in
    header [ class "app-bar" ]
        [ a [ class "brand", href "/" ]
            [ span [ class "brand-mark" ] [ text "H" ]
            , span [ class "brand-name" ] [ text "hunker" ]
            , Keyboard.hint (Keyboard.Global Keyboard.GoHome)
            ]
        , pageToolbar model
        , form [ class "github-location-form", attribute "id" "github-url-form", onSubmit SubmittedGitHubInput, Html.Events.on "focusout" leftForm ]
            [ input
                [ type_ "text"
                , attribute "id" githubLocationId
                , attribute "aria-label" "GitHub URL"
                , placeholder "Paste any GitHub URL"
                , value field.draft
                , onInput ChangedGitHubInput
                , attribute "aria-invalid"
                    (case field.error of
                        Just _ ->
                            "true"

                        Nothing ->
                            "false"
                    )
                ]
                []
            , Keyboard.hint (Keyboard.Global Keyboard.FocusLocation)
            , button [ type_ "submit" ] [ text "Open", Keyboard.keycap "↵" ]
            , case field.error of
                Just error ->
                    div [ class "github-location-error", attribute "role" "alert" ]
                        [ span [] [ text (githubInputErrorMessage error) ]
                        , button [ type_ "button", attribute "aria-label" "Dismiss URL error", onClick dismiss ] [ text "×" ]
                        ]

                Nothing ->
                    text ""
            ]
        , div [ class "app-bar-actions" ] actions
        ]


{-| The shortcuts that work on the current page, from the same table the
dispatcher reads.
-}
overlayView : Model -> Html Msg
overlayView model =
    let
        modal title style children =
            Html.node "hunker-modal"
                []
                [ Html.node "dialog"
                    [ class ("keyboard-help-layer " ++ style), attribute "aria-label" title ]
                    [ div [ class "keyboard-help-backdrop", attribute "aria-hidden" "true", onClick ClosedOverlay ] []
                    , section [ class "keyboard-help" ] children
                    ]
                ]

        closeButton =
            button [ type_ "button", attribute "id" closeHelpId, attribute "aria-label" "Close", onClick ClosedOverlay ] [ text "×" ]
    in
    case ( model.overlay, model.state ) of
        ( Shortcuts, Ready _ page ) ->
            modal "Keyboard shortcuts"
                "shortcuts-dialog"
                [ header [] [ h2 [] [ text "Keyboard shortcuts" ], closeButton ]
                , div [ class "keyboard-help-sections" ] (List.map helpSection (Keyboard.sections (keyboardPage page)))
                ]

        ( Commands palette, Ready _ page ) ->
            modal "Command palette"
                "palette-dialog"
                [ Html.map PaletteMsg (Palette.view (keyboardPage page) palette) ]

        ( UpdateDialog, _ ) ->
            modal "Hunker updates" "update-dialog" [ closeButton, Html.map UpdatesMsg (Updates.view model.updates) ]

        _ ->
            text ""


helpSection : Keyboard.Section -> Html Msg
helpSection { title, bindings } =
    section []
        [ h2 [] [ text title ]
        , ul []
            (List.map
                (\binding ->
                    li []
                        [ span [] [ text binding.description ]
                        , span [ class "keyboard-keys", attribute "aria-label" (String.join " " (Keyboard.keyLabels binding.keys) |> String.replace "Mod" "Command or Control") ] (Keyboard.keyLabels binding.keys |> List.map Keyboard.keycap)
                        ]
                )
                bindings
            )
        ]


githubInputErrorMessage : Route.GithubInputError -> String
githubInputErrorMessage error =
    case error of
        Route.UnparseableUrl ->
            "Paste a complete GitHub repository, pull request, compare, commit, or file URL."

        Route.ForeignHost ->
            "Hunker currently accepts github.com or Hunker URLs."

        Route.UnsupportedLocation ->
            "Hunker does not have a focused view for that GitHub URL."


{-| A failed save from any page is reported once in the app chrome; the
settings page shows its own status beside the form.
-}
saveFailureBanner : Model -> Html Msg
saveFailureBanner model =
    case model.state of
        Ready _ (SettingsPage _) ->
            text ""

        Ready sync _ ->
            case SettingsSync.status sync of
                SettingsSync.SaveFailed error ->
                    div [ class "settings-save-banner", attribute "role" "alert" ]
                        [ span [] [ text ("Could not save settings: " ++ ApiError.message error) ]
                        , button [ type_ "button", onClick RetriedSettingsSave ] [ text "Retry" ]
                        ]

                SettingsSync.Saved _ ->
                    text ""

                SettingsSync.SaveInProgress ->
                    text ""

        Booting _ ->
            text ""

        BootFailed _ _ ->
            text ""


pageToolbar : Model -> Html Msg
pageToolbar model =
    case model.state of
        Ready _ (RepositoryPage repository) ->
            div [ class "repository-toolbar" ]
                (Repository.toolbar repository |> List.map (Html.map RepositoryMsg))

        Ready _ (ReviewPage review) ->
            div [ class "review-app-location" ]
                [ span [] [ text "Review" ]
                , strong [] [ text (Git.repositoryToString (Review.location review).repository) ]
                ]

        _ ->
            span [ class "brand-tagline" ] [ text "review the change, not the noise" ]


pageView : Model -> Html Msg
pageView model =
    case model.state of
        Booting _ ->
            stateView "Starting Hunker…" "Loading server-owned settings before choosing the page state."

        BootFailed _ error ->
            main_ [ class "page-state is-error", attribute "role" "alert" ]
                [ strong [] [ text "Could not load Hunker settings" ]
                , p [] [ text (ApiError.message error) ]
                , button [ type_ "button", onClick RetriedBootstrap ] [ text "Try again" ]
                ]

        Ready sync page ->
            let
                settings =
                    SettingsSync.value sync
            in
            case page of
                HomePage home ->
                    Html.map HomeMsg (Home.view home)

                ReviewRequestsPage requests ->
                    Html.map ReviewRequestsMsg (ReviewRequests.view requests)

                SettingsPage settingsPage ->
                    Html.map SettingsMsg (SettingsPage.view (SettingsSync.status sync) settings settingsPage)

                RepositoryPage repository ->
                    Html.map RepositoryMsg (Repository.view settings.syntaxHighlighting repository)

                ReviewPage review ->
                    Html.map ReviewMsg (Review.view settings review)

                NotFoundPage path ->
                    main_ [ class "page-state is-error" ]
                        [ strong [] [ text "Hunker does not have a view for this URL" ]
                        , p [] [ text path ]
                        , a [ href "/" ] [ text "Return to repositories" ]
                        ]


stateView : String -> String -> Html msg
stateView heading detail =
    main_ [ class "page-state" ]
        [ span [ class "loading-spinner" ] []
        , strong [] [ text heading ]
        , p [] [ text detail ]
        ]


unchanged : Model -> ( Model, Effect Msg )
unchanged model =
    ( model, Effect.none )
