module Hunker.Review.View.Signals exposing (Tone(..), label, ordered, tone, view)

{-| Badges for the facts the server read from changed functions. The hunk
header and the Symbols list share them. Safety and error-handling changes
take the attention color and come first; structural facts stay neutral. A
row shows two badges and folds the rest into one `+N` badge whose title lists
them, so a long list never wraps a header and no fact disappears.
-}

import Html exposing (Html, span, text)
import Html.Attributes exposing (attribute, class)
import Hunker.Domain.Signal exposing (Construct(..), Signal(..), Visibility(..))


type Tone
    = Attention
    | Neutral


{-| A construct that can make a function fail, arriving, or an error handler
leaving, warrants a closer look; everything else is a fact to notice.
-}
tone : Signal -> Tone
tone signal =
    case signal of
        Added construct _ ->
            if risky construct then
                Attention

            else
                Neutral

        Removed construct _ ->
            if risky construct then
                Neutral

            else
                Attention

        VisibilityChanged _ ->
            Neutral

        SignatureChanged ->
            Neutral


{-| Constructs that add a way to fail; the others handle failure.
-}
risky : Construct -> Bool
risky construct =
    case construct of
        Unsafe ->
            True

        Panic ->
            True

        Unwrap ->
            True

        NonNull ->
            True

        Lock ->
            True

        Catch ->
            False


label : Signal -> String
label signal =
    case signal of
        Added construct count ->
            constructName construct ++ " +" ++ String.fromInt count

        Removed construct count ->
            constructName construct ++ " −" ++ String.fromInt count

        VisibilityChanged { from, to } ->
            visibilityName from ++ " → " ++ visibilityName to

        SignatureChanged ->
            "signature"


constructName : Construct -> String
constructName construct =
    case construct of
        Unsafe ->
            "unsafe"

        Panic ->
            "panic"

        Unwrap ->
            "unwrap"

        NonNull ->
            "non-null !"

        Catch ->
            "catch"

        Lock ->
            "lock"


visibilityName : Visibility -> String
visibilityName visibility =
    case visibility of
        Public ->
            "public"

        Restricted ->
            "restricted"

        Private ->
            "private"


{-| Attention first, each tone in the server's order.
-}
ordered : List ( String, Signal ) -> List ( String, Signal )
ordered signals =
    let
        ( attention, neutral ) =
            List.partition (\( _, signal ) -> tone signal == Attention) signals
    in
    attention ++ neutral


{-| Signals tagged with the function they describe.
-}
view : List ( String, Signal ) -> Html msg
view signals =
    let
        describe ( function, signal ) =
            function ++ ": " ++ label signal

        badge (( _, signal ) as item) =
            span
                [ class
                    (case tone signal of
                        Attention ->
                            "signal signal-attention"

                        Neutral ->
                            "signal"
                    )
                , attribute "title" (describe item)
                ]
                [ text (label signal) ]
    in
    case ordered signals of
        [] ->
            text ""

        all ->
            let
                rest =
                    List.drop 2 all
            in
            span [ class "signal-list" ]
                (List.map badge (List.take 2 all)
                    ++ (case rest of
                            [] ->
                                []

                            _ ->
                                [ span
                                    [ class
                                        (if List.any (\( _, signal ) -> tone signal == Attention) rest then
                                            "signal signal-more signal-attention"

                                         else
                                            "signal signal-more"
                                        )
                                    , attribute "title" (String.join "\n" (List.map describe rest))
                                    , attribute "aria-label" (String.join ", " (List.map describe rest))
                                    ]
                                    [ text ("+" ++ String.fromInt (List.length rest)) ]
                                ]
                       )
                )
