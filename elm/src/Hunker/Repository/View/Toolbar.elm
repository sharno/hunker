module Hunker.Repository.View.Toolbar exposing (Config, Tab(..), identity, tabs)

import Html exposing (Html, button, div, nav, span, strong, text)
import Html.Attributes exposing (attribute, class, classList, type_)
import Html.Events exposing (onClick)
import Hunker.Keyboard as Keyboard
import Hunker.View.Icon as Icon exposing (Icon)


type Tab
    = FilesTab
    | PullsTab
    | CommitsTab


type alias Config msg =
    { activeTab : Tab
    , selectedTab : Tab -> msg
    }


{-| The repository's name in the app bar.
-}
identity : String -> Html msg
identity repository =
    div [ class "repository-identity" ]
        [ span [] [ text "Local repository" ]
        , strong [] [ text repository ]
        ]


{-| GitHub's repository navigation: one underlined tab per view.
-}
tabs : Config msg -> Html msg
tabs config =
    nav [ class "repository-tabs", attribute "aria-label" "Repository view" ]
        [ tabButton config Keyboard.GoCode Icon.Code "Code" FilesTab
        , tabButton config Keyboard.GoPulls Icon.PullRequest "Pull requests" PullsTab
        , tabButton config Keyboard.GoHistory Icon.Commit "Commits" CommitsTab
        ]


tabButton : Config msg -> Keyboard.GlobalCommand -> Icon -> String -> Tab -> Html msg
tabButton config command icon label tab =
    button
        [ type_ "button"
        , classList [ ( "repository-tab", True ), ( "is-active", tab == config.activeTab ) ]
        , attribute "aria-current"
            (if tab == config.activeTab then
                "page"

             else
                "false"
            )
        , onClick (config.selectedTab tab)
        ]
        [ Icon.view icon, span [] [ text label ], Keyboard.hint (Keyboard.Global command) ]
