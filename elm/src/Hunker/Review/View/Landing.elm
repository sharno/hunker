module Hunker.Review.View.Landing exposing (Actions, ReviewerActions, approvalBlock, controls, reviewers, stack, state)

{-| The merge box, the state pill, the reviewers and the stack switcher of a
pull-request review.
-}

import Html exposing (Html, a, button, code, div, input, li, nav, ol, option, p, select, span, strong, text, ul)
import Html.Attributes exposing (attribute, autofocus, class, classList, disabled, href, id, placeholder, selected, title, type_, value)
import Html.Events exposing (on, onClick, onInput)
import Hunker.ApiError as ApiError
import Hunker.Domain.Landing as Landing exposing (Access(..), Approval(..), ApprovalBlock(..), Blocker(..), Landing(..), MergeAction(..), MergeMethod, MergeState(..), Methods, PullStatus, Readiness(..), Requestable, Reviewer, ReviewerChange(..), ReviewerName(..), ReviewerState(..), StackEntry, Stage(..))
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Landing as ReviewLanding exposing (Action(..))
import Hunker.Review.ReviewerRequests as ReviewerRequests exposing (Picker(..))
import Hunker.View.Icon as Icon
import Json.Decode as Decode


type alias Actions msg =
    { chooseMethod : MergeMethod -> msg
    , confirm : MergeAction -> msg
    , cancel : msg
    , land : MergeAction -> msg
    }


type alias ReviewerActions msg =
    { togglePicker : Bool -> msg
    , search : String -> msg
    , change : ReviewerChange -> msg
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


loaded : ReviewLanding.Model -> Maybe PullStatus
loaded model =
    case ReviewLanding.status model of
        Success _ status ->
            Just status

        Loading _ ->
            Nothing

        NotAsked ->
            Nothing

        Failure _ _ ->
            Nothing


{-| GitHub's state pill: open, draft, merged or closed. A queued or
auto-merging pull request is still open.
-}
state : ReviewLanding.Model -> Html msg
state model =
    case Maybe.map .merge (loaded model) of
        Just Merged ->
            pill "is-merged" Icon.Merge "Merged"

        Just Closed ->
            pill "is-closed" Icon.PullRequest "Closed"

        Just Draft ->
            pill "is-draft" Icon.PullRequest "Draft"

        Just (Queued _) ->
            pill "is-open" Icon.PullRequest "Open"

        Just (AutoMergeEnabled _) ->
            pill "is-open" Icon.PullRequest "Open"

        Just (Open _ _) ->
            pill "is-open" Icon.PullRequest "Open"

        Nothing ->
            text ""


pill : String -> Icon.Icon -> String -> Html msg
pill kind icon label =
    span [ class ("pull-state " ++ kind) ] [ Icon.view icon, text label ]


{-| Who approved, asked for changes or commented, and who is asked to review.
A viewer with write access requests, re-requests and withdraws reviews here.
-}
reviewers : ReviewerActions msg -> ReviewerRequests.Model -> ReviewLanding.Model -> Html msg
reviewers actions requests model =
    case loaded model of
        Just status ->
            let
                controls_ =
                    if canRequest status then
                        Just { actions = actions, sending = changing requests }

                    else
                        Nothing
            in
            case ( status.reviewers, controls_ ) of
                ( [], Nothing ) ->
                    text ""

                _ ->
                    div [ class "pull-reviewers", attribute "aria-label" "Reviewers" ]
                        (span [ class "pull-reviewers-label" ] [ text "Reviewers" ]
                            :: List.map (reviewer controls_) status.reviewers
                            ++ (case controls_ of
                                    Just editable ->
                                        [ picker editable requests status, changeError requests ]

                                    Nothing ->
                                        []
                               )
                        )

        Nothing ->
            text ""


type alias Controls msg =
    { actions : ReviewerActions msg
    , sending : Bool
    }


changing : ReviewerRequests.Model -> Bool
changing requests =
    case ReviewerRequests.change requests of
        ReviewerRequests.Sending _ ->
            True

        ReviewerRequests.Idle _ ->
            False


{-| Requests need write access and an open pull request.
-}
canRequest : PullStatus -> Bool
canRequest status =
    case ( status.access, status.merge ) of
        ( ReadOnly, _ ) ->
            False

        ( Write, Merged ) ->
            False

        ( Write, Closed ) ->
            False

        ( Write, Draft ) ->
            True

        ( Write, Queued _ ) ->
            True

        ( Write, AutoMergeEnabled _ ) ->
            True

        ( Write, Open _ _ ) ->
            True


reviewerLabel : ReviewerName -> String
reviewerLabel name =
    case name of
        Requestable who ->
            Landing.requestableLabel who

        Bot login ->
            "@" ++ login


reviewer : Maybe (Controls msg) -> Reviewer -> Html msg
reviewer controls_ item =
    let
        name =
            reviewerLabel item.name

        ( kind, icon, stance ) =
            case item.state of
                Approved ->
                    ( "is-approved", Just Icon.Check, "approved" )

                RequestedChanges ->
                    ( "is-changes", Just Icon.Diff, "requested changes" )

                Commented ->
                    ( "is-commented", Just Icon.Discussion, "commented" )

                Requested ->
                    ( "is-requested", Nothing, "review requested" )

                Dismissed ->
                    ( "is-dismissed", Nothing, "review dismissed" )

        action =
            case ( controls_, item.name ) of
                ( Just editable, Requestable who ) ->
                    let
                        ( change, glyph, label ) =
                            case item.state of
                                Requested ->
                                    ( WithdrawRequest who, Icon.X, "Withdraw review request from " ++ name )

                                Approved ->
                                    ( RequestReview who, Icon.Sync, "Request another review from " ++ name )

                                RequestedChanges ->
                                    ( RequestReview who, Icon.Sync, "Request another review from " ++ name )

                                Commented ->
                                    ( RequestReview who, Icon.Sync, "Request another review from " ++ name )

                                Dismissed ->
                                    ( RequestReview who, Icon.Sync, "Request another review from " ++ name )
                    in
                    button
                        [ type_ "button"
                        , class "pull-reviewer-action"
                        , attribute "aria-label" label
                        , title label
                        , disabled editable.sending
                        , onClick (editable.actions.change change)
                        ]
                        [ Icon.view glyph ]

                ( Just _, Bot _ ) ->
                    text ""

                ( Nothing, _ ) ->
                    text ""
    in
    span [ class ("pull-reviewer " ++ kind) ]
        [ span [ class "pull-reviewer-name", title (name ++ " " ++ stance) ]
            [ case icon of
                Just glyph ->
                    Icon.view glyph

                Nothing ->
                    span [ class "pull-reviewer-dot", attribute "aria-hidden" "true" ] []
            , text name
            ]
        , action
        ]


{-| A native popover: the browser opens it, closes it on Escape or an outside
click, and focuses the search field; Elm follows its `toggle` events.
-}
picker : Controls msg -> ReviewerRequests.Model -> PullStatus -> Html msg
picker editable requests status =
    let
        query =
            case ReviewerRequests.picker requests of
                Shown typed _ ->
                    typed

                Hidden ->
                    ""

        requested =
            List.filterMap
                (\item ->
                    case ( item.name, item.state ) of
                        ( Requestable who, Requested ) ->
                            Just who

                        _ ->
                            Nothing
                )
                status.reviewers

        candidates =
            case ReviewerRequests.picker requests of
                Shown _ (Success _ found) ->
                    List.filter (\match -> not (List.member match.reviewer requested)) found

                Shown _ _ ->
                    []

                Hidden ->
                    []

        submitFirst =
            case ( candidates, editable.sending ) of
                ( first :: _, False ) ->
                    [ on "keydown"
                        (Decode.field "key" Decode.string
                            |> Decode.andThen
                                (\key ->
                                    if key == "Enter" then
                                        Decode.succeed (editable.actions.change (RequestReview first.reviewer))

                                    else
                                        Decode.fail "not Enter"
                                )
                        )
                    ]

                _ ->
                    []

        results =
            case ReviewerRequests.picker requests of
                Hidden ->
                    []

                Shown _ NotAsked ->
                    []

                Shown _ (Loading _) ->
                    [ p [ class "reviewer-picker-note" ] [ text "Searching…" ] ]

                Shown _ (Failure _ error) ->
                    [ p [ class "reviewer-picker-note is-error", attribute "role" "alert" ] [ text (ApiError.message error) ] ]

                Shown typed (Success _ _) ->
                    case candidates of
                        [] ->
                            [ p [ class "reviewer-picker-note" ]
                                [ text
                                    (if String.isEmpty (String.trim typed) then
                                        "Type to search people and teams."

                                     else
                                        "No one else matches."
                                    )
                                ]
                            ]

                        _ ->
                            [ ul [ class "reviewer-candidates" ] (List.map (candidateRow editable) candidates) ]
    in
    div [ class "reviewer-picker" ]
        [ button
            [ type_ "button"
            , class "reviewer-picker-toggle"
            , attribute "popovertarget" "reviewer-picker"
            , title "Request a review"
            ]
            [ Icon.view Icon.Person
            , text
                (if editable.sending then
                    "Updating…"

                 else
                    "Request"
                )
            ]
        , div
            [ id "reviewer-picker"
            , attribute "popover" "auto"
            , attribute "aria-label" "Request a review"
            , on "toggle" (Decode.map (editable.actions.togglePicker << (==) "open") (Decode.field "newState" Decode.string))
            ]
            (input
                -- A text field, not type=search: Escape closes the popover
                -- instead of first clearing the query.
                ([ type_ "text"
                 , id "reviewer-picker-search"
                 , class "reviewer-picker-search"
                 , placeholder "Search people and teams"
                 , attribute "aria-label" "Search people and teams"
                 , autofocus True
                 , value query
                 , onInput editable.actions.search
                 ]
                    ++ submitFirst
                )
                []
                :: results
            )
        ]


candidateRow : Controls msg -> Landing.Candidate -> Html msg
candidateRow editable item =
    let
        ( glyph, source ) =
            case ( item.reviewer, item.source ) of
                ( Landing.User _, Landing.Suggested ) ->
                    ( Icon.Person, Just "Suggested" )

                ( Landing.User _, Landing.YourTeam ) ->
                    ( Icon.Person, Nothing )

                ( Landing.User _, Landing.Match ) ->
                    ( Icon.Person, Nothing )

                ( Landing.Team _, Landing.YourTeam ) ->
                    ( Icon.People, Just "Your team" )

                ( Landing.Team _, Landing.Suggested ) ->
                    ( Icon.People, Nothing )

                ( Landing.Team _, Landing.Match ) ->
                    ( Icon.People, Nothing )
    in
    li []
        [ button
            [ type_ "button"
            , class "reviewer-candidate"
            , disabled editable.sending
            , onClick (editable.actions.change (RequestReview item.reviewer))
            ]
            [ Icon.view glyph
            , strong [] [ text (Landing.requestableLabel item.reviewer) ]
            , case item.title of
                Just name ->
                    span [ class "reviewer-candidate-title" ] [ text name ]

                Nothing ->
                    text ""
            , case source of
                Just label ->
                    span [ class "reviewer-candidate-source" ] [ text label ]

                Nothing ->
                    text ""
            ]
        ]


changeError : ReviewerRequests.Model -> Html msg
changeError requests =
    case ReviewerRequests.change requests of
        ReviewerRequests.Idle (Just ( change, error )) ->
            let
                what =
                    case change of
                        RequestReview who ->
                            "request a review from " ++ Landing.requestableLabel who

                        WithdrawRequest who ->
                            "withdraw the request from " ++ Landing.requestableLabel who
            in
            span [ class "pull-reviewers-error", attribute "role" "alert" ]
                [ text ("Could not " ++ what ++ ": " ++ ApiError.message error) ]

        ReviewerRequests.Idle Nothing ->
            text ""

        ReviewerRequests.Sending _ ->
            text ""


{-| Why approving cannot change anything now, when it cannot.
-}
approvalBlock : ReviewLanding.Model -> Maybe String
approvalBlock model =
    case Maybe.map .approval (loaded model) of
        Just (ApprovalUnavailable reason) ->
            Just
                (case reason of
                    AlreadyMerged ->
                        "This pull request is already merged."

                    AlreadyClosed ->
                        "This pull request is closed."

                    OwnPullRequest ->
                        "GitHub does not let you approve your own pull request."

                    InMergeQueue ->
                        "This pull request is already in the merge queue."

                    AlreadyApproved ->
                        "You already approved the latest commit."
                )

        Just ApprovalAllowed ->
            Nothing

        Nothing ->
            Nothing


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
                (mergeState actions model action status.access status.merge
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


mergeState : Actions msg -> ReviewLanding.Model -> Action -> Access -> MergeState -> List (Html msg)
mergeState actions model action access merge =
    let
        writable controls_ =
            case access of
                Write ->
                    controls_

                ReadOnly ->
                    []
    in
    case merge of
        Merged ->
            []

        Closed ->
            []

        Draft ->
            writable [ note "Mark it ready for review on GitHub to merge." ]

        Queued position ->
            badge "is-queued"
                Icon.MergeQueue
                (case position of
                    Just place ->
                        "Queued #" ++ String.fromInt place

                    Nothing ->
                        "Queued"
                )
                :: writable [ undo actions action RemoveFromQueue "Remove from queue" ]

        AutoMergeEnabled method ->
            badge "is-auto"
                Icon.Merge
                (case method of
                    Just chosen ->
                        "Auto-merge: " ++ Landing.methodLabel chosen

                    Nothing ->
                        "Merges when ready"
                )
                :: writable [ undo actions action DisableAutoMerge "Disable auto-merge" ]

        Open readiness landing ->
            readinessNotes readiness ++ landingControls actions model action landing


readinessNotes : Readiness -> List (Html msg)
readinessNotes readiness =
    case readiness of
        Ready ->
            [ badge "is-ready" Icon.Check "Ready to merge" ]

        Behind ->
            [ note "The branch is behind its base." ]

        Blocked blockers ->
            List.map blocker blockers

        Pending ->
            [ note "Checks are still running." ]

        Conflicts ->
            [ note "This branch has conflicts to resolve on GitHub." ]


blocker : Blocker -> Html msg
blocker item =
    let
        ( kind, label ) =
            case item of
                ReviewRequired ->
                    ( "is-review", "Review required" )

                ChangesRequested ->
                    ( "is-changes", "Changes requested" )

                ChecksFailing ->
                    ( "is-failing", "Checks failing" )

                ChecksPending ->
                    ( "is-pending", "Checks running" )

                BranchRule ->
                    ( "is-rule", "Blocked by a branch rule" )
    in
    span [ class ("landing-blocker " ++ kind) ] [ text label ]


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
