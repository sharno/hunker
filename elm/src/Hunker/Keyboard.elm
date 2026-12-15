module Hunker.Keyboard exposing
    ( Binding
    , Chord
    , Command(..)
    , GlobalCommand(..)
    , Keys(..)
    , Page(..)
    , RepositoryCommand(..)
    , ReviewCommand(..)
    , Section
    , decoder
    , hint
    , idle
    , keyLabels
    , keycap
    , onSubmitShortcut
    , sections
    , step
    , submitHint
    , toggleCommand
    )

{-| Keyboard shortcuts, as GitHub's: single keys and `g` chords that act only
while focus is outside a text field. One binding table drives both the
dispatcher and the help dialog, so they cannot disagree.
-}

import Html
import Html.Attributes as Attributes
import Html.Events
import Hunker.Domain.FileRole as FileRole
import Hunker.Domain.ReviewRequests as Requests
import Hunker.Domain.Settings as Settings
import Json.Decode as Decode exposing (Decoder)


{-| One key, or a two-key chord such as `g c`.
-}
type Keys
    = Key String
    | Then String String


type Command
    = Global GlobalCommand
    | Review ReviewCommand
    | Repository RepositoryCommand


type GlobalCommand
    = ToggleHelp
    | Dismiss
    | FocusLocation
    | GoHome
    | GoReviewRequests
    | GoSettings
    | GoCode
    | GoPulls
    | GoHistory
    | OpenPalette
    | OpenGitHub
    | ShowUpdates
    | ToggleBar
    | Refresh
    | FilterRequests
    | SetScope Requests.Scope


type ReviewCommand
    = NextFile
    | PreviousFile
    | ShowTree
    | ShowEdits
    | ShowThreads
    | ToggleScope
    | ToggleInline
    | ToggleOption Settings.Toggle
    | ShowHighlights
    | ShowOutline
    | ShowAi
    | ShowSymbols
    | ShowConversation
    | NextUnreviewed
    | PreviousUnreviewed
    | NextThread
    | PreviousThread
    | NextFunction
    | PreviousFunction
    | NextMatch
    | PreviousMatch
    | NextHunk
    | PreviousHunk
    | MarkViewed
    | ToggleFile
    | ToggleFullFile
    | ToggleLayout
    | ToggleWhitespace
    | ToggleComments
    | ToggleSidebar
    | FocusFilter
    | ShowCommits
    | ShowDescription
    | ShowFiles


type RepositoryCommand
    = FocusSearch


{-| The page decides which bindings apply besides the global ones.
-}
type Page
    = ReviewPage
    | PullOverview
    | StandaloneDiff
    | StandaloneOverview
    | RepositoryPage
    | InboxPage
    | OtherPage


type alias Binding =
    { keys : Keys
    , command : Command
    , description : String
    }


type alias Section =
    { title : String
    , bindings : List Binding
    }


{-| The first key of a chord waits for its second; any other key starts over.
-}
type Chord
    = Idle
    | After String


idle : Chord
idle =
    Idle


paletteShortcut : String
paletteShortcut =
    "Mod+Shift+P"


globalBindings : List Binding
globalBindings =
    [ { keys = Key paletteShortcut, command = Global OpenPalette, description = "Open command palette" }
    , { keys = Key "Mod+K", command = Global OpenPalette, description = "Open command palette" }
    , { keys = Then "g" "o", command = Global OpenGitHub, description = "Open in GitHub" }
    , { keys = Then "g" "u", command = Global ShowUpdates, description = "Show Hunker updates" }
    , { keys = Then "g" "b", command = Global ToggleBar, description = "Hide or show the top bar" }
    , { keys = Key "?", command = Global ToggleHelp, description = "Show keyboard shortcuts" }
    , { keys = Key "/", command = Global FocusLocation, description = "Open a GitHub URL" }
    , { keys = Key "Escape", command = Global Dismiss, description = "Close dialogs and menus" }
    , { keys = Then "g" "h", command = Global GoHome, description = "Go to local repositories" }
    , { keys = Then "g" "r", command = Global GoReviewRequests, description = "Go to review requests" }
    , { keys = Then "g" "m", command = Global GoHistory, description = "Go to repository commits" }
    , { keys = Then "g" "c", command = Global GoCode, description = "Go to the repository's code" }
    , { keys = Then "g" "p", command = Global GoPulls, description = "Go to the repository's pull requests" }
    , { keys = Then "g" "s", command = Global GoSettings, description = "Go to settings" }
    ]


surfaceBindings : List Binding
surfaceBindings =
    [ { keys = Key "f", command = Review ShowFiles, description = "Show the changed files" }
    , { keys = Key "h", command = Review ShowHighlights, description = "Show deterministic highlights" }
    , { keys = Key "H", command = Review ShowAi, description = "Show AI highlights" }
    , { keys = Key "O", command = Review ShowOutline, description = "Show the outline" }
    ]


reviewBindings : List Binding
reviewBindings =
    [ { keys = Key "j", command = Review NextFile, description = "Next file" }
    , { keys = Key "k", command = Review PreviousFile, description = "Previous file" }
    , { keys = Key "ArrowRight", command = Review NextHunk, description = "Next hunk" }
    , { keys = Key "ArrowLeft", command = Review PreviousHunk, description = "Previous hunk" }
    , { keys = Then "g" "t", command = Review ShowTree, description = "Show the file tree" }
    , { keys = Then "g" "e", command = Review ShowEdits, description = "Show repeated edits" }
    , { keys = Key "a", command = Review ToggleScope, description = "Switch between one file and full diff" }
    , { keys = Key "l", command = Review ToggleInline, description = "Cycle inline diff mode" }
    , { keys = Key "s", command = Review ShowSymbols, description = "Find a changed symbol" }
    , { keys = Key "]", command = Review NextUnreviewed, description = "Next unreviewed file" }
    , { keys = Key "[", command = Review PreviousUnreviewed, description = "Previous unreviewed file" }
    , { keys = Key "}", command = Review NextFunction, description = "Next changed function" }
    , { keys = Key "{", command = Review PreviousFunction, description = "Previous changed function" }
    , { keys = Key "'", command = Review NextMatch, description = "Next search result" }
    , { keys = Key ";", command = Review PreviousMatch, description = "Previous search result" }
    , { keys = Key "n", command = Review NextHunk, description = "Next hunk" }
    , { keys = Key "p", command = Review PreviousHunk, description = "Previous hunk" }
    , { keys = Key "v", command = Review MarkViewed, description = "Mark file reviewed and open the next one" }
    , { keys = Key "x", command = Review ToggleFile, description = "Collapse or expand the file" }
    , { keys = Key "e", command = Review ToggleFullFile, description = "Show the full file or the patch" }
    , { keys = Key "t", command = Review FocusFilter, description = "Filter changed files" }
    , { keys = Key "u", command = Review ToggleLayout, description = "Switch between split and unified" }
    , { keys = Key "w", command = Review ToggleWhitespace, description = "Hide or show whitespace changes" }
    , { keys = Key "b", command = Review ToggleSidebar, description = "Hide or show the file tree" }
    ]
        ++ List.map (\( key, option ) -> { keys = Key key, command = Review (toggleCommand option), description = "Toggle " ++ String.toLower (Settings.toggleLabel option).title })
            [ ( "m", Settings.SemanticToggle )
            , ( "y", Settings.SyntaxToggle )
            , ( "z", Settings.DiffColorsToggle )
            , ( "T", Settings.TestHunksToggle )
            , ( "I", Settings.ImportHunksToggle )
            , ( "F", Settings.FormattingToggle )
            , ( "M", Settings.MovesToggle )
            , ( "G", Settings.RoleToggle FileRole.Generated )
            ]


toggleCommand : Settings.Toggle -> ReviewCommand
toggleCommand option =
    case option of
        Settings.WhitespaceToggle ->
            ToggleWhitespace

        Settings.ReviewsToggle ->
            ToggleComments

        _ ->
            ToggleOption option


pullDiffBindings : List Binding
pullDiffBindings =
    [ { keys = Key "i", command = Review ToggleComments, description = "Hide or show GitHub comments" }
    , { keys = Then "g" "d", command = Review ShowThreads, description = "Show discussion threads" }
    ]


inboxBindings : List Binding
inboxBindings =
    [ { keys = Key "t", command = Global FilterRequests, description = "Filter review requests" }
    , { keys = Key "a", command = Global (SetScope Requests.All), description = "Show all review requests" }
    , { keys = Key "d", command = Global (SetScope Requests.Direct), description = "Show direct review requests" }
    , { keys = Key "m", command = Global (SetScope Requests.Teams), description = "Show team review requests" }
    ]


refresh : Binding
refresh =
    { keys = Key "r", command = Global Refresh, description = "Refresh from GitHub" }


pullBindings : List Binding
pullBindings =
    [ { keys = Key "o", command = Review ShowConversation, description = "Show the conversation" }
    , { keys = Key ".", command = Review NextThread, description = "Next thread in the current filter" }
    , { keys = Key ",", command = Review PreviousThread, description = "Previous thread in the current filter" }
    , { keys = Key "c", command = Review ShowCommits, description = "Show the commits" }
    , { keys = Key "d", command = Review ShowDescription, description = "Show the pull request description" }
    ]


repositoryBindings : List Binding
repositoryBindings =
    [ { keys = Key "t", command = Repository FocusSearch, description = "Search the repository" } ]


{-| The bindings in effect on a page, global ones first.
-}
sections : Page -> List Section
sections page =
    let
        available binding =
            case page of
                OtherPage ->
                    not (List.member binding.command (Global OpenGitHub :: repositoryLinks))

                InboxPage ->
                    not (List.member binding.command repositoryLinks)

                _ ->
                    True

        repositoryLinks =
            List.map Global [ GoCode, GoPulls, GoHistory ]
    in
    { title = "Everywhere", bindings = List.filter available globalBindings }
        :: (case page of
                ReviewPage ->
                    [ { title = "Reviewing a change", bindings = refresh :: (surfaceBindings ++ reviewBindings ++ pullBindings ++ pullDiffBindings) } ]

                PullOverview ->
                    [ { title = "Pull request", bindings = refresh :: (surfaceBindings ++ pullBindings) } ]

                StandaloneDiff ->
                    [ { title = "Reviewing a change", bindings = refresh :: (surfaceBindings ++ reviewBindings) } ]

                StandaloneOverview ->
                    [ { title = "Reviewing a change", bindings = refresh :: surfaceBindings } ]

                RepositoryPage ->
                    [ { title = "Browsing a repository", bindings = repositoryBindings } ]

                InboxPage ->
                    [ { title = "Review requests", bindings = refresh :: inboxBindings } ]

                OtherPage ->
                    []
           )


{-| Feeds one key to the chord. A completed binding yields its command; the
first key of a chord waits for the next one.
-}
step : Page -> String -> Chord -> ( Chord, Maybe Command )
step page key chord =
    let
        bindings =
            List.concatMap .bindings (sections page)

        completes binding =
            case ( chord, binding.keys ) of
                ( Idle, Key only ) ->
                    only == key

                ( After first, Then expected second ) ->
                    first == expected && second == key

                ( Idle, Then _ _ ) ->
                    False

                ( After _, Key _ ) ->
                    False

        starts binding =
            case binding.keys of
                Then first _ ->
                    first == key

                Key _ ->
                    False
    in
    case List.filter completes bindings of
        binding :: _ ->
            ( Idle, Just binding.command )

        [] ->
            case chord of
                After _ ->
                    step page key Idle

                Idle ->
                    if List.any starts bindings then
                        ( After key, Nothing )

                    else
                        ( Idle, Nothing )


{-| Only explicit palette combinations and Escape can reach the dispatcher
while typing. Leave composition and other browser shortcuts alone.
-}
decoder : Decoder String
decoder =
    Decode.oneOf [ paletteKey, plainKey ]


paletteKey : Decoder String
paletteKey =
    Decode.map5 (\key ctrl meta alt shift -> ( String.toLower key, (ctrl /= meta) && not alt, shift ))
        (Decode.field "key" Decode.string)
        (Decode.field "ctrlKey" Decode.bool)
        (Decode.field "metaKey" Decode.bool)
        (Decode.field "altKey" Decode.bool)
        (Decode.field "shiftKey" Decode.bool)
        |> Decode.andThen
            (\press ->
                case press of
                    ( "p", True, True ) ->
                        Decode.succeed paletteShortcut

                    ( "k", True, False ) ->
                        Decode.succeed "Mod+K"

                    _ ->
                        Decode.fail "not a palette shortcut"
            )
        |> Decode.andThen
            (\key ->
                Decode.oneOf [ Decode.field "isComposing" Decode.bool, Decode.succeed False ]
                    |> Decode.andThen
                        (\composing ->
                            if composing then
                                Decode.fail "composing"

                            else
                                Decode.succeed key
                        )
            )


plainKey : Decoder String
plainKey =
    Decode.map3
        (\key modified editable -> { key = key, modified = modified, editable = editable })
        (Decode.field "key" Decode.string)
        (Decode.map4 (\ctrl meta alt composing -> ctrl || meta || alt || composing)
            (Decode.field "ctrlKey" Decode.bool)
            (Decode.field "metaKey" Decode.bool)
            (Decode.field "altKey" Decode.bool)
            (Decode.oneOf [ Decode.field "isComposing" Decode.bool, Decode.succeed False ])
        )
        (Decode.oneOf [ Decode.at [ "target" ] editableTarget, Decode.succeed False ])
        |> Decode.andThen
            (\press ->
                if press.modified || (press.editable && press.key /= "Escape") then
                    Decode.fail "not a shortcut"

                else
                    Decode.succeed press.key
            )


editableTarget : Decoder Bool
editableTarget =
    Decode.map2 (||)
        (Decode.field "tagName" Decode.string |> Decode.map (\tag -> List.member tag [ "INPUT", "TEXTAREA", "SELECT" ]))
        (Decode.oneOf [ Decode.field "isContentEditable" Decode.bool, Decode.succeed False ])


{-| Cmd+Enter or Ctrl+Enter in a comment field submits it, as on GitHub.
-}
onSubmitShortcut : msg -> Html.Attribute msg
onSubmitShortcut message =
    Html.Events.preventDefaultOn "keydown"
        (Decode.map3 (\key ctrl meta -> key == "Enter" && (ctrl || meta))
            (Decode.field "key" Decode.string)
            (Decode.field "ctrlKey" Decode.bool)
            (Decode.field "metaKey" Decode.bool)
            |> Decode.andThen
                (\submits ->
                    if submits then
                        Decode.succeed ( message, True )

                    else
                        Decode.fail "not a submit shortcut"
                )
        )


{-| The keys to press, as the help dialog prints them.
-}
keyLabels : Keys -> List String
keyLabels keys =
    case keys of
        Key only ->
            [ label only ]

        Then first second ->
            [ label first, label second ]


label : String -> String
label key =
    case key of
        "ArrowRight" ->
            "→"

        "ArrowLeft" ->
            "←"

        "Escape" ->
            "Esc"

        _ ->
            key


allBindings : List Binding
allBindings =
    globalBindings ++ [ refresh ] ++ surfaceBindings ++ reviewBindings ++ pullBindings ++ pullDiffBindings ++ repositoryBindings ++ inboxBindings


bindingFor : Command -> List Binding -> Maybe Binding
bindingFor command remaining =
    case remaining of
        [] ->
            Nothing

        first :: rest ->
            if first.command == command then
                Just first

            else
                bindingFor command rest


hint : Command -> Html.Html msg
hint command =
    bindingFor command allBindings
        |> Maybe.map (.keys >> keyLabels >> String.join " " >> keycap)
        |> Maybe.withDefault (Html.text "")


submitHint : Html.Html msg
submitHint =
    keycap "Mod+Enter"


keycap : String -> Html.Html msg
keycap keys =
    Html.kbd
        [ Attributes.class "shortcut-hint"
        , Attributes.attribute "aria-hidden" "true"
        , Attributes.attribute "data-keys" (String.replace "Mod" "Ctrl" keys)
        , Attributes.attribute "data-mac" (String.replace "Mod+" "⌘" keys |> String.replace "Shift+" "⇧" |> String.replace "Enter" "↵")
        ]
        []
