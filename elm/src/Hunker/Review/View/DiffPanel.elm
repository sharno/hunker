module Hunker.Review.View.DiffPanel exposing (Actions, Layout, LineOptions, Panel, Selection(..), fileAnchor, hunkAnchor, layout, lineAnchor, lineOptions, view)

import Dict
import Html exposing (Attribute, Html, a, article, button, code, div, footer, header, section, span, strong, text)
import Html.Attributes exposing (attribute, class, classList, disabled, href, id, style, type_)
import Html.Events exposing (onClick)
import Hunker.ApiError as ApiError
import Hunker.Decode
import Hunker.Diff as Diff exposing (DiffLine, Hunk, Kind(..), SideLine, SplitRow)
import Hunker.Domain.Definition as Definition
import Hunker.Domain.FileRole as FileRole exposing (FileRole)
import Hunker.Domain.Review as Review exposing (AnalysisFeature(..), CommentSide(..), DependencyChange(..), FileChange, FileStatus(..), FullFile, HunkKind(..), MoveMatch(..))
import Hunker.Domain.Settings exposing (Feature(..), ViewMode(..), Visibility(..), Whitespace(..))
import Hunker.Domain.Source as Source exposing (FilePresentation, Presentation)
import Hunker.Keyboard as Keyboard
import Hunker.PreparedDiff as PreparedDiff
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Collaboration as Collaboration exposing (Anchor)
import Hunker.Review.DiffView as DiffView
import Hunker.Review.FileIndex as FileIndex
import Hunker.Review.View.Collaboration as CollaborationView
import Hunker.Review.View.Signals as Signals
import Hunker.SemanticMove as SemanticMove exposing (Endpoint(..))
import Hunker.SourceView as SourceView
import Hunker.Target as Target exposing (Target(..))
import Hunker.View.Icon as Icon
import Json.Decode


type alias Actions msg =
    { visibleFile : String -> msg
    , setFileVisibility : String -> Visibility -> msg
    , toggleFullFile : String -> msg
    , toggleReviewed : String -> msg
    , setHunkVisibility : String -> String -> Visibility -> msg
    , toggleSourceFold : String -> String -> msg
    , selectLine : String -> Diff.Side -> Int -> msg
    , definition : Definition.Origin -> msg
    , selectGutter : String -> Target.Point -> msg
    , openInlineComposer : Anchor -> msg
    , collaboration : CollaborationView.Actions msg
    }


type alias Config msg =
    { target : Maybe Target
    , highlighted : Diff.Side -> Int -> Bool
    , patchHunk : CommentSide -> Int -> Maybe String
    , composing : Maybe Anchor
    , selectedRange : Maybe Target.Lines
    , layout : Layout
    , lineOptions : LineOptions
    , defaultVisibility : Visibility
    , file : FileIndex.File
    , diff : DiffView.FileState
    , collaboration : Collaboration.FileState
    , githubFileUrl : String
    , actions : Actions msg
    }


{-| View mode and review capability as one closed value, so lazy panels
compare a single stable argument.
-}
type Layout
    = SplitReview
    | SplitReadOnly
    | UnifiedReview
    | UnifiedReadOnly


{-| Rendering preferences as one closed value for the same reason.
-}
type LineOptions
    = IgnoreWhitespaceWithSyntax
    | IgnoreWhitespaceWithoutSyntax
    | PreserveWhitespaceWithSyntax
    | PreserveWhitespaceWithoutSyntax


{-| Pull requests accept inline review comments; other reviews are read-only.
-}
layout : ViewMode -> Bool -> Layout
layout viewMode reviewable =
    case ( viewMode, reviewable ) of
        ( Split, True ) ->
            SplitReview

        ( Split, False ) ->
            SplitReadOnly

        ( Unified, True ) ->
            UnifiedReview

        ( Unified, False ) ->
            UnifiedReadOnly


lineOptions : Whitespace -> Feature -> LineOptions
lineOptions whitespace syntax =
    case ( whitespace, syntax ) of
        ( IgnoreWhitespace, Enabled ) ->
            IgnoreWhitespaceWithSyntax

        ( IgnoreWhitespace, Disabled ) ->
            IgnoreWhitespaceWithoutSyntax

        ( ShowWhitespace, Enabled ) ->
            PreserveWhitespaceWithSyntax

        ( ShowWhitespace, Disabled ) ->
            PreserveWhitespaceWithoutSyntax


type Selection
    = Selected
    | Unselected


type alias Panel msg =
    Maybe Target -> Layout -> LineOptions -> Visibility -> String -> FileIndex.File -> DiffView.FileState -> Collaboration.FileState -> Html msg


view : Actions msg -> Selection -> Panel msg
view actions selection target layout_ lineOptions_ defaultVisibility githubFileUrl fileModel diff collaboration =
    let
        hint command =
            case selection of
                Selected ->
                    Keyboard.hint (Keyboard.Review command)

                Unselected ->
                    text ""

        config =
            { target = target
            , highlighted = \_ _ -> False
            , patchHunk = \_ _ -> Nothing
            , composing = Collaboration.inlineAnchor collaboration
            , selectedRange =
                case target of
                    Just (Selection _ lines) ->
                        if lines.first == lines.last then
                            Nothing

                        else
                            Target.commentRange (FileIndex.prepared fileModel).hunks lines

                    _ ->
                        Nothing
            , layout = layout_
            , lineOptions = lineOptions_
            , defaultVisibility = defaultVisibility
            , file = fileModel
            , diff = diff
            , collaboration = collaboration
            , githubFileUrl = githubFileUrl
            , actions = actions
            }

        file =
            FileIndex.change fileModel

        visibility =
            DiffView.fileVisibility config.defaultVisibility config.diff

        collapsed =
            visibility == Collapsed

        fullFile =
            DiffView.fileFullFile config.diff

        reviewed =
            DiffView.fileIsReviewed config.diff
    in
    article
        ([ classList [ ( "diff-panel", True ), ( "is-active", reviewed ) ]
         , id (fileAnchor file.path)
         , attribute "aria-current" (ariaBool (selection == Selected))
         , Html.Events.on "hunker-visible-file" (Json.Decode.succeed (actions.visibleFile file.path))
         ]
            ++ gutterEvents config file
        )
        [ header [ class "diff-file-header" ]
            [ button
                [ type_ "button"
                , class "file-header-main"
                , attribute "aria-expanded" (ariaBool (not collapsed))
                , onClick (config.actions.setFileVisibility file.path (opposite visibility))
                ]
                [ span [ class "file-collapse" ] [ Icon.disclosure collapsed ]
                , hint Keyboard.ToggleFile
                , span [ class ("file-status status-" ++ Review.fileStatusToString file.status), attribute "title" (Review.fileStatusToString file.status) ] [ Icon.view (Icon.fileStatus file.status) ]
                , strong [] [ text file.path ]
                , case file.status of
                    FileRenamed previousPath ->
                        span [ class "previous-path" ] [ text ("from " ++ previousPath) ]

                    FileModified ->
                        text ""

                    FileAdded ->
                        text ""

                    FileDeleted ->
                        text ""
                , roleBadge file.role
                , span [ class "file-delta" ]
                    [ span [ class "plus" ] [ text ("+" ++ String.fromInt file.additions) ]
                    , span [ class "minus" ] [ text ("−" ++ String.fromInt file.deletions) ]
                    ]
                ]
            , div [ class "file-actions", attribute "data-ignore-file-collapse" "true" ]
                [ functionPicker config file.path
                , fullFileButton (hint Keyboard.ToggleFullFile) config.actions file.path fullFile
                , a [ href config.githubFileUrl, attribute "title" "Open on GitHub", attribute "aria-label" "Open on GitHub" ] [ Icon.view Icon.LinkExternal ]
                , if DiffView.dismissed config.diff then
                    span [ class "changed-review" ] [ text "Changed since review" ]

                  else
                    text ""
                , button [ type_ "button", disabled (DiffView.saving config.diff), onClick (config.actions.toggleReviewed file.path) ]
                    [ text
                        (if DiffView.saving config.diff then
                            "Saving…"

                         else if reviewed then
                            "Reviewed"

                         else
                            "Mark reviewed"
                        )
                    , hint Keyboard.MarkViewed
                    ]
                ]
            ]
        , dependencySummary config
        , if collapsed then
            text ""

          else
            div []
                [ case fullFile of
                    Success _ full ->
                        fullFileDiff config file full

                    Failure _ error ->
                        div [ class "diff-error" ] [ text (ApiError.message error) ]

                    Loading _ ->
                        patchDiff config file

                    NotAsked ->
                        patchDiff config file
                , CollaborationView.detachedThreads config.target config.actions.collaboration config.collaboration file.path
                , footer [ class "diff-footer" ]
                    [ span [] [ text "End of patch" ]
                    , case ( isReview config.layout, Diff.lastAnchor (preparedHunks config) ) of
                        ( True, Just ( side, line ) ) ->
                            button [ type_ "button", onClick (config.actions.openInlineComposer { path = file.path, lines = Target.single side line }) ] [ text "+ Add a review comment" ]

                        ( True, Nothing ) ->
                            text ""

                        ( False, _ ) ->
                            text ""
                    ]
                ]
        ]


fullFileButton : Html msg -> Actions msg -> String -> Remote request error value -> Html msg
fullFileButton hint actions path fullFile =
    let
        ( label, loading ) =
            case fullFile of
                Loading _ ->
                    ( "Loading…", True )

                Success _ _ ->
                    ( "Patch", False )

                Failure _ _ ->
                    ( "Retry full file", False )

                NotAsked ->
                    ( "Full file", False )
    in
    button [ type_ "button", disabled loading, onClick (actions.toggleFullFile path) ] [ text label, hint ]


opposite : Visibility -> Visibility
opposite visibility =
    case visibility of
        Expanded ->
            Collapsed

        Collapsed ->
            Expanded


ariaBool : Bool -> String
ariaBool value =
    if value then
        "true"

    else
        "false"


{-| Code needs no badge; every other role says what the file is for.
-}
roleBadge : FileRole -> Html msg
roleBadge role =
    let
        badge =
            span [ class ("role-badge role-" ++ FileRole.toKey role) ] [ text (FileRole.label role) ]
    in
    case role of
        FileRole.Source ->
            text ""

        FileRole.Config ->
            badge

        FileRole.Test ->
            badge

        FileRole.Fixture ->
            badge

        FileRole.Snapshot ->
            badge

        FileRole.Lockfile ->
            badge

        FileRole.Generated ->
            badge

        FileRole.Vendored ->
            badge

        FileRole.Docs ->
            badge


hunkLabel : HunkKind -> Html msg
hunkLabel kind =
    span [ class "hunk-note" ]
        [ text
            (case kind of
                CodeHunk ->
                    ""

                FormattingHunk ->
                    "formatting"

                TestHunk ->
                    "tests"

                ImportHunk { added, removed } ->
                    "imports"
                        ++ (if added > 0 then
                                " +" ++ String.fromInt added

                            else
                                ""
                           )
                        ++ (if removed > 0 then
                                " −" ++ String.fromInt removed

                            else
                                ""
                           )

                MovedHunk path ->
                    "moved code · " ++ path
            )
        ]


{-| A lockfile's dependency changes, shown whether or not the patch is open:
they are what a reviewer reads instead of the patch.
-}
dependencySummary : Config msg -> Html msg
dependencySummary config =
    case FileIndex.analysis config.file |> Maybe.map .dependencies of
        Just (FeatureComplete []) ->
            div [ class "dependency-summary" ] [ span [ class "dependency-empty" ] [ text "No dependency versions changed" ] ]

        Just (FeatureComplete changes) ->
            div [ class "dependency-summary" ]
                [ strong [] [ text (dependencyCount changes) ]
                , div [ class "dependency-chips" ] (List.map dependencyChip changes)
                ]

        Just (FeatureSkipped _) ->
            text ""

        Just FeatureDisabled ->
            text ""

        Nothing ->
            text ""


dependencyCount : List DependencyChange -> String
dependencyCount changes =
    let
        count predicate noun =
            case List.length (List.filter predicate changes) of
                0 ->
                    Nothing

                amount ->
                    Just (String.fromInt amount ++ " " ++ noun)
    in
    [ count isUpdated "updated", count isAdded "added", count isRemoved "removed" ]
        |> List.filterMap identity
        |> String.join " · "


isUpdated : DependencyChange -> Bool
isUpdated change =
    case change of
        DependencyUpdated _ _ ->
            True

        DependencyAdded _ _ ->
            False

        DependencyRemoved _ _ ->
            False


isAdded : DependencyChange -> Bool
isAdded change =
    case change of
        DependencyAdded _ _ ->
            True

        DependencyUpdated _ _ ->
            False

        DependencyRemoved _ _ ->
            False


isRemoved : DependencyChange -> Bool
isRemoved change =
    case change of
        DependencyRemoved _ _ ->
            True

        DependencyAdded _ _ ->
            False

        DependencyUpdated _ _ ->
            False


dependencyChip : DependencyChange -> Html msg
dependencyChip change =
    let
        versions =
            String.join ", "
    in
    case change of
        DependencyAdded name added ->
            span [ class "dependency-chip is-added" ] [ text ("+ " ++ name ++ " " ++ versions added) ]

        DependencyRemoved name removed ->
            span [ class "dependency-chip is-deleted" ] [ text ("− " ++ name ++ " " ++ versions removed) ]

        DependencyUpdated name { from, to } ->
            span [ class "dependency-chip is-updated" ]
                [ text
                    (name
                        ++ " "
                        ++ (case ( from, to ) of
                                ( [], _ ) ->
                                    "+" ++ versions to

                                ( _, [] ) ->
                                    "−" ++ versions from

                                _ ->
                                    versions from ++ " → " ++ versions to
                           )
                    )
                ]


commentSide : Diff.Side -> CommentSide
commentSide side =
    case side of
        Diff.OldSide ->
            LeftSide

        Diff.NewSide ->
            RightSide


diffSide : CommentSide -> Diff.Side
diffSide side =
    case side of
        LeftSide ->
            Diff.OldSide

        RightSide ->
            Diff.NewSide


functionPicker : Config msg -> String -> Html msg
functionPicker config path =
    let
        targets =
            FileIndex.functions config.file

        key target =
            lineAnchor path target.side target.line

        choose =
            targets
                |> List.map (\target -> ( key target, config.actions.selectLine path target.side target.line ))
                |> Hunker.Decode.enum "changed function"

        item target =
            Html.option [ Html.Attributes.value (key target) ]
                [ text (target.label ++ " · " ++ lineLabel target.side target.line) ]
    in
    case targets of
        [] ->
            text ""

        _ ->
            Html.select
                [ class "function-picker"
                , attribute "aria-label" ("Jump to changed function in " ++ path)
                , Html.Attributes.value ""
                , Html.Events.on "change" (Json.Decode.at [ "target", "value" ] choose)
                ]
                (Html.option [ Html.Attributes.value "", disabled True ] [ text "Functions" ] :: List.map item targets)


lineLabel : Diff.Side -> Int -> String
lineLabel side number =
    (case side of
        Diff.OldSide ->
            "−"

        Diff.NewSide ->
            "+"
    )
        ++ String.fromInt number


lineAnchor : String -> Diff.Side -> Int -> String
lineAnchor path side number =
    "diff-line-" ++ lineLabel side number ++ "-" ++ path


patchDiff : Config msg -> FileChange -> Html msg
patchDiff config file =
    div [ class (layoutClass config.layout) ] (List.map (hunkView config file) (preparedHunks config))


layoutClass : Layout -> String
layoutClass layout_ =
    if isSplit layout_ then
        "split-diff"

    else
        "unified-diff"


hunkView : Config msg -> FileChange -> Hunk -> Html msg
hunkView config file hunk =
    let
        note =
            FileIndex.hunkNote hunk.id config.file

        fold =
            case Maybe.map .kind note of
                Just CodeHunk ->
                    Nothing

                other ->
                    other

        targets =
            Maybe.map .functions note |> Maybe.withDefault []

        label =
            case targets of
                [] ->
                    hunk.header

                _ ->
                    let
                        range =
                            String.split "@@" hunk.header |> List.take 2 |> String.join "@@"
                    in
                    range
                        ++ "@@ "
                        ++ String.join ", " (List.map .label (List.take 2 targets))
                        ++ (if List.length targets > 2 then
                                " +" ++ String.fromInt (List.length targets - 2)

                            else
                                ""
                           )

        editing =
            case config.composing of
                Just anchor ->
                    Target.touches anchor.lines hunk

                Nothing ->
                    False

        discussion =
            Collaboration.unresolved config.collaboration
                |> List.any
                    (\root ->
                        case root.anchor of
                            Review.OnLines lines ->
                                Target.touches lines hunk

                            Review.OutdatedLines _ ->
                                False

                            Review.OnFile ->
                                False
                    )

        visibility =
            DiffView.hunkVisibility
                (case fold of
                    Just _ ->
                        if discussion then
                            Expanded

                        else
                            Collapsed

                    Nothing ->
                        Expanded
                )
                hunk.id
                config.diff

        collapsed =
            visibility == Collapsed

        rows =
            Diff.splitRows (ignoresWhitespace config.lineOptions && not editing && not discussion && fold /= Just FormattingHunk && not (linked config hunk)) hunk

        selected =
            { config | highlighted = Target.highlight config.target rows, patchHunk = \_ _ -> Just hunk.id }

        sourceForSide =
            analysisPresentation config
    in
    section [ class "diff-hunk", id (hunkAnchor file.path hunk.id) ]
        [ button
            [ type_ "button"
            , class "hunk-header"
            , attribute "aria-expanded" (ariaBool (not collapsed))
            , onClick (config.actions.setHunkVisibility file.path hunk.id (opposite visibility))
            ]
            [ Icon.disclosure collapsed
            , code [ attribute "title" label ] [ text label ]
            , Signals.view (List.concatMap (\target -> List.map (Tuple.pair target.label) target.signals) targets)
            , fold |> Maybe.map hunkLabel |> Maybe.withDefault (text "")
            ]
        , if collapsed then
            text ""

          else
            case FileIndex.hunkMoves hunk.id config.file of
                [] ->
                    text ""

                links ->
                    div [ class "move-links" ] (List.map (moveView config) links)
        , if collapsed then
            text ""

          else if isSplit config.layout then
            chunkedLines "split-lines" (List.map (splitRowView selected file sourceForSide) rows)

          else
            chunkedLines "unified-lines" (List.map (unifiedLineView selected file sourceForSide) (Diff.unifiedLines rows))
        ]


splitRowView : Config msg -> FileChange -> (CommentSide -> Presentation) -> SplitRow -> Html msg
splitRowView config file sourceForSide row =
    div [ class "split-row" ]
        [ splitCell config file LeftSide "left" (sourceForSide LeftSide) row.left
        , splitCell config file RightSide "right" (sourceForSide RightSide) row.right
        ]


emptyCell : List (Attribute msg) -> Html msg
emptyCell attributes =
    div attributes [ span [ class "line-number" ] [], span [ class "line-marker" ] [], code [ class "line-code" ] [] ]


splitCell : Config msg -> FileChange -> CommentSide -> String -> Presentation -> Maybe SideLine -> Html msg
splitCell config file side sideClass presentation maybeLine =
    case maybeLine of
        Nothing ->
            emptyCell [ class ("split-cell " ++ sideClass ++ " is-empty") ]

        Just line ->
            if isFoldedAway config file.path side line.number presentation then
                emptyCell [ class ("split-cell " ++ sideClass ++ " is-empty is-folded-away") ]

            else
                lineView config
                    file
                    { oldContext = Nothing, side = side, number = line.number, kind = line.kind, text = line.text, presentation = presentation }
                    (\decoration -> class ("split-cell " ++ sideClass ++ " " ++ kindClass line.kind ++ decoration))
                    [ lineNumberButton config file.path side line.number ]


type alias RenderedLine =
    { oldContext : Maybe Int
    , side : CommentSide
    , number : Int
    , kind : Kind
    , text : String
    , presentation : Presentation
    }


{-| The shared body of a split cell and a unified line: gutter, code with
overlays, move link, and the threads anchored to the line.
-}
lineView : Config msg -> FileChange -> RenderedLine -> (String -> Attribute msg) -> List (Html msg) -> Html msg
lineView config file line container gutter =
    div [ container (moveClass config line.side line.number ++ targetClass config (diffSide line.side) line.number), id (lineAnchor file.path (diffSide line.side) line.number) ]
        (gutter
            ++ [ foldMarker config file.path line.side line.presentation line.number line.kind
               , code [ class "line-code" ]
                    (highlightedLine config line.side line.presentation line.number line.text
                        ++ foldSummary config file.path line.side line.presentation line.number
                    )
               , case config.composing of
                    Just anchor ->
                        if anchor.lines.last == Target.Point (diffSide line.side) line.number then
                            CollaborationView.inlineComposer config.actions.collaboration config.collaboration (fileAnchor file.path) file.path

                        else
                            text ""

                    Nothing ->
                        text ""
               , CollaborationView.lineThreads config.target config.actions.collaboration config.collaboration file.path line.side line.number
               , case line.oldContext of
                    Just old ->
                        CollaborationView.lineThreads config.target config.actions.collaboration config.collaboration file.path LeftSide old

                    Nothing ->
                        text ""
               ]
        )


unifiedLineView : Config msg -> FileChange -> (CommentSide -> Presentation) -> DiffLine -> Html msg
unifiedLineView config file sourceForSide line =
    let
        ( anchorSide, number ) =
            Diff.lineAnchor line

        side =
            commentSide anchorSide

        oldGutter =
            case line of
                Diff.ContextLine context ->
                    span ([ class "line-number old", id (lineAnchor file.path Diff.OldSide context.old) ] ++ gutterAttributes config LeftSide context.old)
                        [ lineLink config LeftSide context.old ]

                Diff.RemovedLine removed ->
                    lineNumberButton config file.path LeftSide removed.old

                Diff.AddedLine _ ->
                    span [ class "line-number old" ] []

        oldContext =
            case line of
                Diff.ContextLine context ->
                    Just context.old

                Diff.AddedLine _ ->
                    Nothing

                Diff.RemovedLine _ ->
                    Nothing
    in
    lineView config
        file
        { oldContext = oldContext, side = side, number = number, kind = Diff.lineKind line, text = Diff.lineText line, presentation = sourceForSide side }
        (\decoration -> class ("unified-line " ++ kindClass (Diff.lineKind line) ++ decoration ++ (oldContext |> Maybe.map (targetClass config Diff.OldSide) |> Maybe.withDefault "")))
        [ oldGutter
        , case line of
            Diff.RemovedLine _ ->
                span [ class "line-number" ] []

            Diff.ContextLine _ ->
                lineNumberButton config file.path side number

            Diff.AddedLine _ ->
                lineNumberButton config file.path side number
        ]


linked : Config msg -> Hunk -> Bool
linked config hunk =
    case config.target of
        Just (Selection _ lines) ->
            Target.touches lines hunk

        Just (Comment _) ->
            True

        Just (File _) ->
            False

        Nothing ->
            False


targetClass : Config msg -> Diff.Side -> Int -> String
targetClass config side number =
    if config.highlighted side number then
        " is-target"

    else
        ""


moveClass : Config msg -> CommentSide -> Int -> String
moveClass config side number =
    let
        endpoint =
            case side of
                LeftSide ->
                    Source

                RightSide ->
                    Destination
    in
    case FileIndex.moveAt endpoint number config.file of
        Just moved ->
            " line-move move-tone-" ++ String.fromInt (SemanticMove.tone moved)

        Nothing ->
            ""


moveView : Config msg -> ( Endpoint, Review.MovedBlock ) -> Html msg
moveView config ( endpoint, moved ) =
    let
        ( direction, path, ( side, line ) ) =
            case endpoint of
                Source ->
                    ( "Moved to", moved.toPath, ( Diff.NewSide, moved.toLine ) )

                Destination ->
                    ( "Moved from", moved.fromPath, ( Diff.OldSide, moved.fromLine ) )

        destination =
            direction ++ " " ++ path ++ ":" ++ String.fromInt line

        jump =
            button [ type_ "button", class "move-jump", attribute "title" destination, onClick (config.actions.selectLine path side line) ]
                [ text destination ]

        body =
            case moved.matched of
                ExactMove ->
                    span [ class "move-title" ] [ text moved.label ]

                EditedMove edits ->
                    Html.details [ class "move-comparison" ]
                        [ Html.summary [] [ strong [] [ text "Compare edits" ], code [] [ text moved.label ] ]
                        , div [ class "move-patch" ] (List.map (comparisonHunk moved) edits)
                        ]
    in
    div [ class "move-summary", id (SemanticMove.anchor moved endpoint) ] [ body, jump ]


comparisonHunk : Review.MovedBlock -> Diff.Hunk -> Html msg
comparisonHunk moved hunk =
    let
        row line =
            let
                ( old, new, marker ) =
                    case line of
                        Diff.ContextLine both ->
                            ( String.fromInt (moved.fromLine + both.old - 1), String.fromInt (moved.toLine + both.new - 1), " " )

                        Diff.RemovedLine removed ->
                            ( String.fromInt (moved.fromLine + removed.old - 1), "", "-" )

                        Diff.AddedLine added ->
                            ( "", String.fromInt (moved.toLine + added.new - 1), "+" )
            in
            div [ class ("comparison-line " ++ kindClass (Diff.lineKind line)) ]
                [ span [] [ text old ], span [] [ text new ], span [] [ text marker ], code [] [ text (Diff.lineText line) ] ]
    in
    div [ class "comparison-hunk" ] (List.map row hunk.lines)


{-| Keep pointer tracking out of the Elm render loop. One delegated
listener per panel decodes the same L/R points as GitHub permalinks.
-}
gutterEvents : Config msg -> FileChange -> List (Attribute msg)
gutterEvents config file =
    let
        point field =
            Json.Decode.at [ "detail", field ] Json.Decode.string
                |> Json.Decode.andThen
                    (\raw ->
                        case Target.point raw of
                            Just position ->
                                Json.Decode.succeed position

                            Nothing ->
                                Json.Decode.fail "Invalid diff position"
                    )

        range first last =
            config.actions.openInlineComposer { path = file.path, lines = Target.Lines first last }
    in
    if isReview config.layout then
        [ Html.Events.on "hunker-select" (Json.Decode.map (config.actions.selectGutter file.path) (point "last"))
        , Html.Events.on "hunker-range" (Json.Decode.map2 range (point "first") (point "last"))
        ]
            ++ (case config.target of
                    Just (Selection _ lines) ->
                        [ attribute "data-range-start" (Target.formatPoint lines.first) ]

                    _ ->
                        []
               )

    else
        []


gutterAttributes : Config msg -> CommentSide -> Int -> List (Attribute msg)
gutterAttributes config side number =
    case config.patchHunk side number of
        Just hunk ->
            if isReview config.layout then
                [ attribute "data-review-line" (Target.formatPoint (Target.Point (diffSide side) number))
                , attribute "data-review-hunk" hunk
                ]

            else
                []

        Nothing ->
            []


lineNumberButton : Config msg -> String -> CommentSide -> Int -> Html msg
lineNumberButton config path side number =
    let
        attributes =
            gutterAttributes config side number

        single =
            Target.single (diffSide side) number

        lines =
            case config.selectedRange of
                Just selected ->
                    if config.highlighted (diffSide side) number then
                        selected

                    else
                        single

                Nothing ->
                    single

        multiple =
            lines.first /= lines.last
    in
    span (class "line-number" :: attributes)
        [ if List.isEmpty attributes then
            text ""

          else
            button
                [ type_ "button"
                , class "comment-trigger"
                , attribute "title" "Add a comment. Drag or Shift-click to comment on multiple lines."
                , attribute "aria-label"
                    (if multiple then
                        "Add comment on selected lines"

                     else
                        "Add comment on line " ++ String.fromInt number
                    )
                , onClick (config.actions.openInlineComposer { path = path, lines = lines })
                ]
                [ Icon.view Icon.DiffAdded ]
        , lineLink config side number
        ]


lineLink : Config msg -> CommentSide -> Int -> Html msg
lineLink config side number =
    a [ attribute "draggable" "false", href ("#" ++ Target.fragment (Selection (FileIndex.change config.file).diffAnchor (Target.single (diffSide side) number))) ]
        [ text (String.fromInt number) ]


highlightedLine : Config msg -> CommentSide -> Presentation -> Int -> String -> List (Html msg)
highlightedLine config side presentation number source =
    SourceView.line
        (\column -> config.actions.definition { path = (FileIndex.change config.file).path, side = diffSide side, line = number, column = column })
        (showsSyntax config.lineOptions)
        presentation
        number
        source
        (PreparedDiff.rangesFor (diffSide side) number (FileIndex.prepared config.file))


fullFileDiff : Config msg -> FileChange -> FullFile -> Html msg
fullFileDiff config file full =
    let
        rows =
            Diff.fullFileRows (ignoresWhitespace config.lineOptions && config.target == Nothing && config.composing == Nothing && List.isEmpty (Collaboration.unresolved config.collaboration)) (preparedHunks config) full.oldText full.newText

        -- Unchanged lines outside a patch have URLs but no GitHub review
        -- position. Index valid anchors once, never scan hunks per cell.
        patchLines start count =
            preparedHunks config
                |> List.concatMap (\h -> List.range (start h) (start h + count h - 1) |> List.map (\n -> ( n, h.id )))
                |> Dict.fromList

        left =
            patchLines .oldStart .oldCount

        right =
            patchLines .newStart .newCount

        patchHunk side n =
            Dict.get n
                (if side == LeftSide then
                    left

                 else
                    right
                )

        selected =
            { config | highlighted = Target.highlight config.target rows, patchHunk = patchHunk }

        sourceForSide =
            fullPresentation full.presentation

        visible side number =
            not (isFoldedAway config file.path side number (sourceForSide side))
    in
    div [ class "full-file-diff" ]
        [ if isSplit config.layout then
            rows
                |> List.filter
                    (\row ->
                        List.any identity
                            [ row.left |> Maybe.map (.number >> visible LeftSide) |> Maybe.withDefault False
                            , row.right |> Maybe.map (.number >> visible RightSide) |> Maybe.withDefault False
                            ]
                    )
                |> List.map (splitRowView selected file sourceForSide)
                |> chunkedLines "split-lines"

          else
            rows
                |> Diff.unifiedLines
                |> List.filter (\line -> Diff.lineAnchor line |> (\( side, number ) -> visible (commentSide side) number))
                |> List.map (unifiedLineView selected file sourceForSide)
                |> chunkedLines "unified-lines"
        ]


{-| Bounded DOM chunks with `content-visibility: auto` defer layout while
keeping every line searchable by native browser Find.
-}
chunkedLines : String -> List (Html msg) -> Html msg
chunkedLines className lines =
    div [ class className ]
        (lines
            |> chunksOf 160
            |> List.map
                (\chunk ->
                    div
                        [ class "diff-line-chunk"
                        , style "contain-intrinsic-block-size"
                            ("auto " ++ String.fromInt (List.length chunk * 28) ++ "px")
                        ]
                        chunk
                )
        )


chunksOf : Int -> List value -> List (List value)
chunksOf size values =
    let
        help remaining chunks =
            case remaining of
                [] ->
                    List.reverse chunks

                _ ->
                    help (List.drop size remaining) (List.take size remaining :: chunks)
    in
    help values []


isFoldedAway : Config msg -> String -> CommentSide -> Int -> Presentation -> Bool
isFoldedAway config path side number presentation =
    Source.isLineHidden
        (\fold -> DiffView.fileIsSourceFoldCollapsed fold config.diff)
        (sourceNamespace path side)
        number
        presentation


foldMarker : Config msg -> String -> CommentSide -> Presentation -> Int -> Kind -> Html msg
foldMarker config path side presentation number kind =
    case Source.foldAt number presentation of
        Nothing ->
            span [ class "line-marker" ] [ text (kindMarker kind) ]

        Just fold ->
            let
                key =
                    Source.foldKey (sourceNamespace path side) fold

                collapsed =
                    DiffView.fileIsSourceFoldCollapsed key config.diff
            in
            button
                [ type_ "button"
                , class "line-marker diff-fold-toggle"
                , attribute "title"
                    ((if collapsed then
                        "Expand "

                      else
                        "Collapse "
                     )
                        ++ fold.label
                    )
                , onClick (config.actions.toggleSourceFold path key)
                ]
                [ Icon.disclosure collapsed ]


foldSummary : Config msg -> String -> CommentSide -> Presentation -> Int -> List (Html msg)
foldSummary config path side presentation number =
    case Source.foldAt number presentation of
        Just fold ->
            if DiffView.fileIsSourceFoldCollapsed (Source.foldKey (sourceNamespace path side) fold) config.diff then
                [ span [ class "source-fold-summary" ] [ text (" … " ++ String.fromInt (fold.endLine - fold.startLine) ++ " lines") ] ]

            else
                []

        Nothing ->
            []


sourceNamespace : String -> CommentSide -> String
sourceNamespace path side =
    path
        ++ (case side of
                LeftSide ->
                    ":left"

                RightSide ->
                    ":right"
           )


analysisPresentation : Config msg -> CommentSide -> Presentation
analysisPresentation config side =
    case FileIndex.analysis config.file |> Maybe.map .syntax of
        Just (FeatureComplete presentation) ->
            presentationForSide side presentation

        Just (FeatureSkipped _) ->
            Source.unsupported

        Just FeatureDisabled ->
            Source.unsupported

        Nothing ->
            Source.unsupported


fullPresentation : FilePresentation -> CommentSide -> Presentation
fullPresentation presentation side =
    presentationForSide side presentation


presentationForSide : CommentSide -> FilePresentation -> Presentation
presentationForSide side presentation =
    case side of
        LeftSide ->
            Source.fileOld presentation

        RightSide ->
            Source.fileNew presentation


preparedHunks : Config msg -> List Hunk
preparedHunks config =
    (FileIndex.prepared config.file).hunks


kindClass : Kind -> String
kindClass kind =
    case kind of
        Addition ->
            "addition"

        Deletion ->
            "deletion"

        Context ->
            "context"


kindMarker : Kind -> String
kindMarker kind =
    case kind of
        Addition ->
            "+"

        Deletion ->
            "−"

        Context ->
            " "


{-| A hunk's DOM id, unique within the review.
-}
hunkAnchor : String -> String -> String
hunkAnchor path hunk =
    fileAnchor path ++ "-hunk-" ++ hunk


{-| A DOM id unique per path: letters and digits are kept and every other
character becomes `-<hex code>-`, so distinct paths never share an id.
-}
fileAnchor : String -> String
fileAnchor path =
    "file-"
        ++ String.concat
            (List.map
                (\character ->
                    if Char.isAlphaNum character then
                        String.fromChar character

                    else
                        "-" ++ hex (Char.toCode character) ++ "-"
                )
                (String.toList path)
            )


hex : Int -> String
hex value =
    let
        digit remainder =
            String.slice remainder (remainder + 1) "0123456789abcdef"

        help remaining digits =
            if remaining < 16 then
                digit remaining ++ digits

            else
                help (remaining // 16) (digit (modBy 16 remaining) ++ digits)
    in
    help value ""


isSplit : Layout -> Bool
isSplit layout_ =
    case layout_ of
        SplitReview ->
            True

        SplitReadOnly ->
            True

        UnifiedReview ->
            False

        UnifiedReadOnly ->
            False


isReview : Layout -> Bool
isReview layout_ =
    case layout_ of
        SplitReview ->
            True

        UnifiedReview ->
            True

        SplitReadOnly ->
            False

        UnifiedReadOnly ->
            False


ignoresWhitespace : LineOptions -> Bool
ignoresWhitespace options =
    case options of
        IgnoreWhitespaceWithSyntax ->
            True

        IgnoreWhitespaceWithoutSyntax ->
            True

        PreserveWhitespaceWithSyntax ->
            False

        PreserveWhitespaceWithoutSyntax ->
            False


showsSyntax : LineOptions -> Feature
showsSyntax options =
    case options of
        IgnoreWhitespaceWithSyntax ->
            Enabled

        PreserveWhitespaceWithSyntax ->
            Enabled

        IgnoreWhitespaceWithoutSyntax ->
            Disabled

        PreserveWhitespaceWithoutSyntax ->
            Disabled
