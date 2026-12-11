module Hunker.Review.View.Landing exposing (Actions, controls, stack)

{-| The merge box and the stack switcher of a pull-request review.
-}

import Html exposing (Html, a, button, code, div, li, nav, ol, option, select, span, strong, text)
import Html.Attributes exposing (attribute, class, classList, disabled, href, selected, title, type_, value)
import Html.Events exposing (on, onClick)
import Hunker.ApiError as ApiError
import Hunker.Domain.Landing as Landing exposing (Landing(..), MergeAction(..), MergeMethod, MergeState(..), Methods, Readiness(..), StackEntry, Stage(..))
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Landing as ReviewLanding exposing (Action(..))
import Hunker.View.Icon as Icon
import Json.Decode as Decode


type alias Actions msg =
    { chooseMethod : MergeMethod -> msg
    , confirm : MergeAction -> msg
    , cancel : msg
    , land : MergeAction -> msg
    }


{-| The pull requests this one is stacked with, linked through `pullPath`.
A pull request on its own shows nothing.
-}
stack : (Int -> String) -> Int -> ReviewLanding.Model -> Html msg
stack pullPath current model =
    case ReviewLanding.status model of
        Success _ status ->
            if List.length status.stack.pulls > 1 then
                nav [ class "pull-stack", attribute "aria-label" "Stacked pull requests" ]
                    [ span [ class "pull-stack-trunk", title "The branch the stack lands on" ] [ Icon.view Icon.Stack, code [] [ text status.stack.trunk ] ]
                    , ol [] (List.map (stackEntry pullPath current) status.stack.pulls)
                    ]

            else
                text ""

        Loading _ ->
            text ""

        NotAsked ->
            text ""

        Failure _ _ ->
            text ""


stackEntry : (Int -> String) -> Int -> StackEntry -> Html msg
stackEntry pullPath current entry =
    let
        isCurrent =
            entry.number == current
    in
    li [ classList [ ( "is-current", isCurrent ), ( "is-draft", entry.stage == DraftPull ) ] ]
        [ a
            (href (pullPath entry.number)
                :: title entry.title
                :: (if isCurrent then
                        [ attribute "aria-current" "page" ]

                    else
                        []
                   )
            )
            [ strong [] [ text ("#" ++ String.fromInt entry.number) ]
            , span [] [ text entry.title ]
            ]
        ]


{-| What landing the pull request takes, and the control that starts it.
-}
controls : Actions msg -> ReviewLanding.Model -> Html msg
controls actions model =
    case ReviewLanding.status model of
        NotAsked ->
            text ""

        Loading _ ->
            div [ class "landing is-loading" ] [ text "Checking merge status…" ]

        Failure _ error ->
            div [ class "landing is-error", attribute "role" "alert" ] [ text ("Merge status unavailable: " ++ ApiError.message error) ]

        Success _ status ->
            let
                action =
                    ReviewLanding.landingAction model
            in
            div [ class "landing" ]
                (mergeState actions model action status.merge
                    ++ [ case action of
                            Idle (Just error) ->
                                div [ class "landing-error", attribute "role" "alert" ] [ text (ApiError.message error) ]

                            Idle Nothing ->
                                text ""

                            Confirming _ ->
                                text ""

                            Sending _ ->
                                text ""
                       ]
                )


mergeState : Actions msg -> ReviewLanding.Model -> Action -> MergeState -> List (Html msg)
mergeState actions model action state =
    case state of
        Merged ->
            [ badge "is-merged" Icon.Merge "Merged" ]

        Closed ->
            [ badge "is-closed" Icon.PullRequest "Closed" ]

        ReadOnly ->
            []

        Draft ->
            [ badge "is-draft" Icon.PullRequest "Draft", note "Mark it ready for review on GitHub to merge." ]

        Queued position ->
            [ badge "is-queued"
                Icon.MergeQueue
                (case position of
                    Just place ->
                        "Queued #" ++ String.fromInt place

                    Nothing ->
                        "Queued"
                )
            , undo actions action RemoveFromQueue "Remove from queue"
            ]

        AutoMergeEnabled method ->
            [ badge "is-auto"
                Icon.Merge
                (case method of
                    Just chosen ->
                        "Auto-merge: " ++ Landing.methodLabel chosen

                    Nothing ->
                        "Merges when ready"
                )
            , undo actions action DisableAutoMerge "Disable auto-merge"
            ]

        Open readiness landing ->
            readinessNote readiness :: landingControls actions model action landing


readinessNote : Readiness -> Html msg
readinessNote readiness =
    case readiness of
        Ready ->
            badge "is-ready" Icon.Check "Ready to merge"

        Behind ->
            note "The branch is behind its base."

        Blocked ->
            note "Required reviews or checks are missing."

        Pending ->
            note "Checks are still running."

        Conflicts ->
            note "This branch has conflicts to resolve on GitHub."


landingControls : Actions msg -> ReviewLanding.Model -> Action -> Landing -> List (Html msg)
landingControls actions model action landing =
    case landing of
        MergeNow methods ->
            withMethods actions model action methods MergeWith Landing.methodLabel

        AutoMerge methods ->
            withMethods actions model action methods AutoMergeWith (\method -> "Enable auto-merge (" ++ shortLabel method ++ ")")

        Enqueue ->
            [ land actions action AddToQueue "Add to merge queue" ]

        EnqueueWhenReady ->
            [ land actions action AddToQueueWhenReady "Merge when ready" ]

        Unavailable ->
            []


withMethods : Actions msg -> ReviewLanding.Model -> Action -> Methods -> (MergeMethod -> MergeAction) -> (MergeMethod -> String) -> List (Html msg)
withMethods actions model action methods toAction label =
    let
        chosen =
            ReviewLanding.chosenMethod methods model

        all =
            methods.default :: methods.others
    in
    [ case methods.others of
        [] ->
            text ""

        _ ->
            select
                [ class "landing-method"
                , attribute "aria-label" "Merge method"
                , disabled (isSending action)
                , on "change" (Decode.map actions.chooseMethod (methodAt all))
                ]
                (List.indexedMap
                    (\index method -> option [ value (String.fromInt index), selected (method == chosen) ] [ text (shortLabel method) ])
                    all
                )
    , land actions action (toAction chosen) (label chosen)
    ]


{-| Reads the chosen option back by its position in the list it was rendered
from, so an unknown value sends no message.
-}
methodAt : List MergeMethod -> Decode.Decoder MergeMethod
methodAt methods =
    Html.Events.targetValue
        |> Decode.andThen
            (\index ->
                case String.toInt index |> Maybe.andThen (\position -> List.head (List.drop position methods)) of
                    Just method ->
                        Decode.succeed method

                    Nothing ->
                        Decode.fail ("No merge method at " ++ index)
            )


shortLabel : MergeMethod -> String
shortLabel method =
    case method of
        Landing.MergeCommit ->
            "merge commit"

        Landing.Squash ->
            "squash"

        Landing.Rebase ->
            "rebase"


{-| A landing action takes a confirming second click.
-}
land : Actions msg -> Action -> MergeAction -> String -> Html msg
land actions action mergeAction label =
    case action of
        Confirming pending ->
            if pending == mergeAction then
                div [ class "landing-confirm" ]
                    [ button [ type_ "button", class "is-primary", onClick (actions.land mergeAction) ] [ text ("Confirm: " ++ label) ]
                    , button [ type_ "button", onClick actions.cancel ] [ text "Cancel" ]
                    ]

            else
                button [ type_ "button", class "is-primary", onClick (actions.confirm mergeAction) ] [ text label ]

        Sending _ ->
            button [ type_ "button", class "is-primary", disabled True ] [ text "Working…" ]

        Idle _ ->
            button [ type_ "button", class "is-primary", onClick (actions.confirm mergeAction) ] [ text label ]


undo : Actions msg -> Action -> MergeAction -> String -> Html msg
undo actions action mergeAction label =
    button [ type_ "button", disabled (isSending action), onClick (actions.land mergeAction) ]
        [ text
            (if isSending action then
                "Working…"

             else
                label
            )
        ]


isSending : Action -> Bool
isSending action =
    case action of
        Sending _ ->
            True

        Idle _ ->
            False

        Confirming _ ->
            False


badge : String -> Icon.Icon -> String -> Html msg
badge kind icon label =
    span [ class ("landing-badge " ++ kind) ] [ Icon.view icon, text label ]


note : String -> Html msg
note label =
    span [ class "landing-note" ] [ text label ]
