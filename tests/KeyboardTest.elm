module KeyboardTest exposing (suite)

import Expect
import Hunker.CommandPalette as Palette
import Hunker.Keyboard as Keyboard exposing (Command(..), GlobalCommand(..), Page(..), ReviewCommand(..))
import Json.Decode as Decode
import Json.Encode as Encode
import Test exposing (Test, describe, test)


suite : Test
suite =
    describe "Keyboard shortcuts"
        [ describe "chords"
            [ test "a single key runs its command" <|
                \() ->
                    press ReviewPage [ "j" ]
                        |> Expect.equal [ Just (Review NextFile) ]
            , test "g waits for the second key of a chord" <|
                \() ->
                    press ReviewPage [ "g", "c" ]
                        |> Expect.equal [ Nothing, Just (Global GoCode) ]
            , test "a key that breaks a chord runs on its own" <|
                \() ->
                    press ReviewPage [ "g", "j" ]
                        |> Expect.equal [ Nothing, Just (Review NextFile) ]
            , test "an unbound key after g cancels the chord" <|
                \() ->
                    press OtherPage [ "g", "z", "c" ]
                        |> Expect.equal [ Nothing, Nothing, Nothing ]
            , test "review keys do nothing outside a review" <|
                \() ->
                    press OtherPage [ "j", "?" ]
                        |> Expect.equal [ Nothing, Just (Global ToggleHelp) ]
            , test "every page binds each key sequence once" <|
                \() ->
                    [ ReviewPage, PullOverview, StandaloneDiff, StandaloneOverview, RepositoryPage, InboxPage, OtherPage ]
                        |> List.map
                            (\page ->
                                let
                                    keys =
                                        Keyboard.sections page |> List.concatMap .bindings |> List.map (.keys >> Keyboard.keyLabels)
                                in
                                List.length keys - List.length (unique keys)
                            )
                        |> Expect.equal [ 0, 0, 0, 0, 0, 0, 0 ]
            , test "description and commits only offer PR navigation, standalone diffs only offer diff controls" <|
                \() ->
                    ( press PullOverview [ "j", "f" ], press StandaloneDiff [ "j", "d" ] )
                        |> Expect.equal ( [ Nothing, Just (Review ShowFiles) ], [ Just (Review NextFile), Nothing ] )
            ]
        , describe "command palette"
            [ test "filters by subsequence and collapses aliases" <|
                \() ->
                    Palette.results ReviewPage "> nxthnk"
                        |> List.map .command
                        |> Expect.equal [ Review NextHunk ]
            , test "only commands for the current page are included" <|
                \() ->
                    Palette.results OtherPage "hunk" |> List.map .command |> Expect.equal [ Global ShowUpdates ]
            , test "modifier shortcuts work in an editor without capturing normal text" <|
                \() ->
                    [ keyEvent "k" [ ( "ctrlKey", True ) ] "TEXTAREA", keyEvent "P" [ ( "metaKey", True ), ( "shiftKey", True ) ] "INPUT" ]
                        |> List.map (decode >> Result.toMaybe)
                        |> Expect.equal [ Just "Mod+K", Just "Mod+Shift+P" ]
            ]
        , describe "key events"
            [ test "a plain key on the page is a shortcut" <|
                \() ->
                    decode (keyEvent "?" [ ( "shiftKey", True ) ] "BODY")
                        |> Expect.equal (Ok "?")
            , test "a key with Cmd, Ctrl, or Alt belongs to the browser" <|
                \() ->
                    [ "metaKey", "ctrlKey", "altKey" ]
                        |> List.map (\modifier -> decode (keyEvent "c" [ ( modifier, True ) ] "BODY") |> Result.toMaybe)
                        |> Expect.equal [ Nothing, Nothing, Nothing ]
            , test "typing in a field is not a shortcut" <|
                \() ->
                    [ "INPUT", "TEXTAREA", "SELECT" ]
                        |> List.map (\tag -> decode (keyEvent "j" [] tag) |> Result.toMaybe)
                        |> Expect.equal [ Nothing, Nothing, Nothing ]
            , test "Escape still closes dialogs from a field" <|
                \() ->
                    decode (keyEvent "Escape" [] "INPUT")
                        |> Expect.equal (Ok "Escape")
            ]
        ]


press : Page -> List String -> List (Maybe Command)
press page keys =
    keys
        |> List.foldl
            (\key ( chord, commands ) ->
                let
                    ( next, command ) =
                        Keyboard.step page key chord
                in
                ( next, command :: commands )
            )
            ( Keyboard.idle, [] )
        |> Tuple.second
        |> List.reverse


unique : List a -> List a
unique =
    List.foldr
        (\item kept ->
            if List.member item kept then
                kept

            else
                item :: kept
        )
        []


decode : Encode.Value -> Result String String
decode event =
    Decode.decodeValue Keyboard.decoder event |> Result.mapError Decode.errorToString


keyEvent : String -> List ( String, Bool ) -> String -> Encode.Value
keyEvent key modifiers tag =
    let
        modifier name =
            ( name, Encode.bool (List.member ( name, True ) modifiers) )
    in
    Encode.object
        [ ( "key", Encode.string key )
        , modifier "ctrlKey"
        , modifier "metaKey"
        , modifier "altKey"
        , modifier "shiftKey"
        , ( "isComposing", Encode.bool False )
        , ( "target", Encode.object [ ( "tagName", Encode.string tag ), ( "isContentEditable", Encode.bool False ) ] )
        ]
