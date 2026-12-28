module Hunker.Review.View.Collaboration exposing
    ( Actions
    , conversationThread
    , detachedThreads
    , inlineComposer
    , lineThreads
    , reviewComposer
    )

import Html exposing (Html, a, article, button, div, form, h2, header, p, span, strong, text, textarea)
import Html.Attributes exposing (attribute, class, classList, disabled, href, id, placeholder, title, type_, value)
import Html.Events exposing (onClick, onInput, onSubmit)
import Hunker.ApiError as ApiError exposing (ApiError)
import Hunker.Diff as Diff
import Hunker.Domain.Review as Review exposing (CommentSide, ReviewAction(..), ReviewComment)
import Hunker.Keyboard as Keyboard
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Collaboration as Collaboration exposing (Inline(..), ReplyDraft(..), ReviewDraft(..), ReviewOutcome(..), Thread)
import Hunker.Review.View.Landing as LandingView
import Hunker.Target as Target
import Hunker.View.GitHubMarkdown as GitHubMarkdown
import Hunker.View.Icon as Icon
import Hunker.View.Time as TimeView


type alias Actions msg =
    { toggleThread : String -> Int -> msg
    , toggleResolution : String -> Int -> msg
    , changeReply : String -> Int -> String -> msg
    , submitReply : String -> Int -> msg
    , changeInlineBody : String -> String -> msg
    , cancelInline : String -> msg
    , submitInline : String -> msg
    , changeReviewBody : String -> msg
    , submitReview : ReviewAction -> msg
    }


lineThreads : Maybe Target.Target -> Actions msg -> Collaboration.FileState -> String -> CommentSide -> Int -> Html msg
lineThreads selection actions collaboration path side lineNumber =
    case Collaboration.threadsAt side lineNumber collaboration of
        [] ->
            text ""

        threads ->
            div [ class "inline-review-threads" ] (List.map (threadView selection actions collaboration path) threads)


detachedThreads : Maybe Target.Target -> Actions msg -> Collaboration.FileState -> String -> Html msg
detachedThreads selection actions collaboration path =
    case Collaboration.detachedThreads collaboration of
        [] ->
            text ""

        threads ->
            div [ class "detached-review-threads" ] (List.map (threadView selection actions collaboration path) threads)


rangeLabel : Target.Lines -> String
rangeLabel lines =
    let
        label point =
            (if point.side == Diff.OldSide then
                "−"

             else
                "+"
            )
                ++ String.fromInt point.number
    in
    if lines.first == lines.last then
        "line " ++ label lines.first

    else
        "lines " ++ label lines.first ++ " to " ++ label lines.last


inlineComposer : Actions msg -> Collaboration.FileState -> String -> String -> Html msg
inlineComposer actions collaboration fileAnchor path =
    let
        composer anchor body sending error =
            form [ class "inline-comment-composer", onSubmit (actions.submitInline path) ]
                [ header [] [ strong [] [ text ("Comment on " ++ rangeLabel anchor.lines) ] ]
                , textarea [ id ("inline-comment-" ++ fileAnchor), placeholder "Leave a review comment on GitHub…", value body, disabled sending, onInput (actions.changeInlineBody path), Keyboard.onSubmitShortcut (actions.submitInline path) ] []
                , div []
                    [ button [ type_ "button", disabled sending, onClick (actions.cancelInline path) ] [ text "Cancel" ]
                    , button [ type_ "submit", disabled (sending || String.trim body == "") ]
                        [ text
                            (if sending then
                                "Adding…"

                             else
                                "Add comment"
                            )
                        , Keyboard.submitHint
                        ]
                    ]
                , case error of
                    Just Collaboration.DraftInUse ->
                        div [ class "form-error", attribute "role" "alert" ] [ text "Finish or cancel this draft before commenting on a different line." ]

                    Just (Collaboration.PostFailed failure) ->
                        apiErrorView (Just failure)

                    Nothing ->
                        text ""
                ]
    in
    case Collaboration.inline collaboration of
        InlineClosed ->
            text ""

        Composing anchor body error ->
            composer anchor body False error

        SubmittingInline _ anchor body ->
            composer anchor body True Nothing


reviewComposer : Actions msg -> Collaboration.Model -> Html msg
reviewComposer actions collaboration =
    let
        approvalBlock =
            LandingView.approvalBlock (Collaboration.landing collaboration)

        draft =
            Collaboration.reviewDraft collaboration

        ( body, submitting ) =
            case draft of
                DraftingReview text_ _ ->
                    ( text_, Nothing )

                SubmittingReview request text_ ->
                    ( text_, Just request )
    in
    form [ class "github-review-composer" ]
        [ h2 [] [ text "Submit review" ]
        , textarea [ placeholder "Leave an overall review…", value body, disabled (submitting /= Nothing), onInput actions.changeReviewBody, Keyboard.onSubmitShortcut (actions.submitReview CommentReview) ] []
        , div [] (List.map (reviewButton actions draft body approvalBlock) [ CommentReview, ApproveReview, RequestChangesReview ])
        , case approvalBlock of
            Just reason ->
                p [ class "form-note" ] [ text reason ]

            Nothing ->
                text ""
        , reviewFeedback draft
        ]


{-| A button is disabled while a review is in flight, while a comment or
change request has no summary, and Approve while the server says approving
cannot change anything.
-}
reviewButton : Actions msg -> ReviewDraft -> String -> Maybe String -> ReviewAction -> Html msg
reviewButton actions draft body approvalBlock action =
    let
        blocked =
            case action of
                ApproveReview ->
                    approvalBlock

                CommentReview ->
                    Nothing

                RequestChangesReview ->
                    Nothing

        ( label, submitting ) =
            case draft of
                SubmittingReview _ _ ->
                    ( actionLabel (submittingAction draft == Just action) action, True )

                DraftingReview _ _ ->
                    ( actionLabel False action, False )

        needsSummary =
            action /= ApproveReview && String.trim body == ""
    in
    button
        [ type_ "button"
        , disabled (submitting || needsSummary || blocked /= Nothing)
        , title
            (case blocked of
                Just reason ->
                    reason

                Nothing ->
                    if needsSummary then
                        "Write a review summary first"

                    else
                        label
            )
        , onClick (actions.submitReview action)
        ]
        [ text label
        , if action == CommentReview then
            Keyboard.submitHint

          else
            text ""
        ]


submittingAction : ReviewDraft -> Maybe ReviewAction
submittingAction draft =
    case draft of
        SubmittingReview request _ ->
            Just (Collaboration.reviewRequestAction request)

        DraftingReview _ _ ->
            Nothing


actionLabel : Bool -> ReviewAction -> String
actionLabel inFlight action =
    case ( inFlight, action ) of
        ( True, CommentReview ) ->
            "Commenting…"

        ( True, ApproveReview ) ->
            "Approving…"

        ( True, RequestChangesReview ) ->
            "Requesting changes…"

        ( False, CommentReview ) ->
            "Comment"

        ( False, ApproveReview ) ->
            "Approve"

        ( False, RequestChangesReview ) ->
            "Request changes"


reviewFeedback : ReviewDraft -> Html msg
reviewFeedback draft =
    case draft of
        DraftingReview _ Nothing ->
            text ""

        SubmittingReview _ _ ->
            div [ class "form-status", attribute "role" "status" ] [ text "Submitting review to GitHub…" ]

        DraftingReview _ (Just (ReviewAccepted action)) ->
            div [ class "form-success", attribute "role" "status" ] [ text (reviewSuccessMessage action) ]

        DraftingReview _ (Just (ReviewRejected error)) ->
            apiErrorView (Just error)


reviewSuccessMessage : ReviewAction -> String
reviewSuccessMessage action =
    case action of
        CommentReview ->
            "Review comment submitted to GitHub."

        ApproveReview ->
            "Review approved on GitHub."

        RequestChangesReview ->
            "Changes requested on GitHub."


threadView : Maybe Target.Target -> Actions msg -> Collaboration.FileState -> String -> Thread -> Html msg
threadView selection actions collaboration path thread =
    let
        root =
            thread.root

        collapsed =
            Collaboration.isThreadCollapsed root.id collaboration
    in
    article [ id (Target.commentAnchor root.id), classList [ ( "github-review-thread", True ), ( "is-resolved", root.resolved ), ( "is-linked", selection == Just (Target.Comment root.id) ) ] ]
        [ header [ class "review-thread-header" ]
            [ commentMeta root
            , case Collaboration.resolution root.id collaboration of
                Loading _ ->
                    button [ type_ "button", disabled True ]
                        [ text
                            (if root.resolved then
                                "Reopening…"

                             else
                                "Resolving…"
                            )
                        ]

                _ ->
                    button [ type_ "button", class "thread-action", onClick (actions.toggleResolution path root.id) ]
                        [ text
                            (if root.resolved then
                                "Reopen"

                             else
                                "Resolve conversation"
                            )
                        ]
            , button
                [ type_ "button"
                , attribute "aria-label"
                    ((if collapsed then
                        "Expand"

                      else
                        "Collapse"
                     )
                        ++ " thread by "
                        ++ root.author
                    )
                , attribute "aria-expanded"
                    (if collapsed then
                        "false"

                     else
                        "true"
                    )
                , onClick (actions.toggleThread path root.id)
                ]
                [ if root.resolved then
                    span [ class "resolved-tag" ] [ text "Resolved" ]

                  else
                    text ""
                , case root.anchor of
                    Review.OutdatedLines lines ->
                        span [ class "resolved-tag" ] [ text ("Outdated · " ++ rangeLabel lines) ]

                    Review.OnLines _ ->
                        text ""

                    Review.OnFile ->
                        text ""
                , Icon.disclosure collapsed
                ]
            ]
        , case Collaboration.resolution root.id collaboration of
            Failure _ error ->
                div [ class "form-error", attribute "role" "alert" ] [ text (ApiError.message error) ]

            _ ->
                text ""
        , if collapsed then
            text ""

          else
            div [ class "review-thread-body" ]
                ((case root.anchor of
                    Review.OnLines lines ->
                        if lines.first /= lines.last then
                            [ div [ class "thread-range" ] [ text ("Comment on " ++ rangeLabel lines) ] ]

                        else
                            []

                    _ ->
                        []
                 )
                    ++ [ GitHubMarkdown.view root.bodyHtml ]
                    ++ List.map (commentBody selection) thread.replies
                    ++ [ replyComposer actions collaboration path root.id ]
                )
        ]


{-| A thread as GitHub's conversation shows it under the review that opened
it: the file, the patch lines above the comment, then the thread itself.
-}
conversationThread : Actions msg -> (ReviewComment -> msg) -> Collaboration.FileState -> String -> Thread -> Html msg
conversationThread actions open collaboration path thread =
    div [ class "conversation-thread" ]
        [ header [ class "conversation-thread-file" ]
            [ button [ type_ "button", onClick (open thread.root), title "Show in Files changed" ] [ text path ] ]
        , case thread.root.diffHunk of
            Just hunk ->
                hunkContext hunk

            Nothing ->
                text ""
        , threadView Nothing actions collaboration path thread
        ]


{-| GitHub's hunk ends at the commented line; like GitHub, show its last
four lines.
-}
hunkContext : String -> Html msg
hunkContext hunk =
    let
        lines =
            String.lines hunk |> List.filter (String.startsWith "@@" >> not)

        line source =
            div
                [ classList
                    [ ( "is-addition", String.startsWith "+" source )
                    , ( "is-deletion", String.startsWith "-" source )
                    ]
                ]
                [ text source ]
    in
    Html.code [ class "conversation-hunk" ] (List.map line (List.drop (List.length lines - 4) lines))


commentMeta : ReviewComment -> Html msg
commentMeta comment =
    span [ class "review-comment-meta" ]
        [ case comment.avatarUrl of
            Just url ->
                Html.img [ Html.Attributes.src url, Html.Attributes.alt "", attribute "loading" "lazy" ] []

            Nothing ->
                text ""
        , strong [] [ text comment.author ]
        , a [ href ("#" ++ Target.commentAnchor comment.id), title "Link to this comment" ] [ TimeView.compact comment.createdAt ]
        ]


commentBody : Maybe Target.Target -> ReviewComment -> Html msg
commentBody selection comment =
    div [ classList [ ( "github-review-reply", True ), ( "is-linked", selection == Just (Target.Comment comment.id) ) ], id (Target.commentAnchor comment.id) ]
        [ header [] [ commentMeta comment ]
        , GitHubMarkdown.view comment.bodyHtml
        ]


replyComposer : Actions msg -> Collaboration.FileState -> String -> Int -> Html msg
replyComposer actions collaboration path threadId =
    let
        ( body, sending, error ) =
            case Collaboration.replyDraft threadId collaboration of
                EditingReply draft failure ->
                    ( draft, False, failure )

                SendingReply _ draft ->
                    ( draft, True, Nothing )
    in
    form [ class "review-reply-composer", onSubmit (actions.submitReply path threadId) ]
        [ textarea
            [ placeholder "Write a reply"
            , attribute "aria-label" "Write a reply"
            , Html.Attributes.rows 1
            , value body
            , disabled sending
            , onInput (actions.changeReply path threadId)
            , Keyboard.onSubmitShortcut (actions.submitReply path threadId)
            ]
            []
        , button [ type_ "submit", disabled (sending || String.trim body == "") ]
            [ text
                (if sending then
                    "Replying…"

                 else
                    "Reply"
                )
            , Keyboard.submitHint
            ]
        , apiErrorView error
        ]


apiErrorView : Maybe ApiError -> Html msg
apiErrorView maybeError =
    case maybeError of
        Just error ->
            div [ class "form-error", attribute "role" "alert" ] [ text (ApiError.message error) ]

        Nothing ->
            text ""
