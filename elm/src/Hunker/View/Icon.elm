module Hunker.View.Icon exposing (Icon(..), disclosure, fileStatus, view)

{-| GitHub's Octicons (MIT). Each icon is an empty span whose shape is a CSS
mask in `elm/styles.css`, so it takes the text color and costs no SVG nodes in
large trees and diffs.
-}

import Html exposing (Html, span)
import Html.Attributes exposing (attribute, class)
import Hunker.Domain.Review exposing (FileStatus(..))


type Icon
    = ChevronDown
    | ChevronRight
    | Directory
    | File
    | DiffAdded
    | DiffModified
    | DiffRemoved
    | DiffRenamed
    | Check
    | Code
    | PullRequest
    | Merge
    | MergeQueue
    | Stack
    | Commit
    | Discussion
    | Diff
    | Outline
    | Star
    | Search
    | Gear
    | LinkExternal
    | ArrowUp
    | ArrowDown
    | SidebarCollapse
    | SidebarExpand
    | X
    | Sync
    | Person
    | People


view : Icon -> Html msg
view icon =
    span [ class ("octicon octicon-" ++ name icon), attribute "aria-hidden" "true" ] []


{-| The chevron of a collapsible row: right while closed, down while open.
-}
disclosure : Bool -> Html msg
disclosure collapsed =
    view
        (if collapsed then
            ChevronRight

         else
            ChevronDown
        )


fileStatus : FileStatus -> Icon
fileStatus status =
    case status of
        FileAdded ->
            DiffAdded

        FileModified ->
            DiffModified

        FileDeleted ->
            DiffRemoved

        FileRenamed _ ->
            DiffRenamed


name : Icon -> String
name icon =
    case icon of
        ChevronDown ->
            "chevron-down"

        ChevronRight ->
            "chevron-right"

        Directory ->
            "file-directory-fill"

        File ->
            "file"

        DiffAdded ->
            "diff-added"

        DiffModified ->
            "diff-modified"

        DiffRemoved ->
            "diff-removed"

        DiffRenamed ->
            "diff-renamed"

        Check ->
            "check"

        Code ->
            "code"

        PullRequest ->
            "git-pull-request"

        Merge ->
            "git-merge"

        MergeQueue ->
            "git-merge-queue"

        Stack ->
            "stack"

        Discussion ->
            "comment-discussion"

        Diff ->
            "diff"

        Outline ->
            "list-unordered"

        Star ->
            "star"

        Commit ->
            "git-commit"

        Search ->
            "search"

        Gear ->
            "gear"

        X ->
            "x"

        Sync ->
            "sync"

        Person ->
            "person"

        People ->
            "people"

        LinkExternal ->
            "link-external"

        ArrowUp ->
            "arrow-up"

        ArrowDown ->
            "arrow-down"

        SidebarCollapse ->
            "sidebar-collapse"

        SidebarExpand ->
            "sidebar-expand"
