module Hunker.Domain.Signal exposing (Construct(..), Signal(..), Visibility(..), decoder)

{-| Facts the server reads from a changed function's two syntax trees: a
construct it gained or lost, a changed visibility, or a changed signature.
They are badges, never a score.
-}

import Hunker.Decode
import Json.Decode as Decode exposing (Decoder)


type Construct
    = Unsafe
    | Panic
    | Unwrap
    | NonNull
    | Catch
    | Lock


type Visibility
    = Public
    | Restricted
    | Private


type Signal
    = Added Construct Int
    | Removed Construct Int
    | VisibilityChanged { from : Visibility, to : Visibility }
    | SignatureChanged


decoder : Decoder Signal
decoder =
    let
        construct =
            Decode.field "construct"
                (Hunker.Decode.enum "construct"
                    [ ( "Unsafe", Unsafe )
                    , ( "Panic", Panic )
                    , ( "Unwrap", Unwrap )
                    , ( "NonNull", NonNull )
                    , ( "Catch", Catch )
                    , ( "Lock", Lock )
                    ]
                )

        count =
            Decode.field "count" Decode.int

        visibility key =
            Decode.field key
                (Hunker.Decode.enum "visibility"
                    [ ( "Public", Public ), ( "Restricted", Restricted ), ( "Private", Private ) ]
                )
    in
    Hunker.Decode.tagged "_tag"
        "signal"
        [ ( "Added", Decode.map2 Added construct count )
        , ( "Removed", Decode.map2 Removed construct count )
        , ( "VisibilityChanged", Decode.map2 (\from to -> VisibilityChanged { from = from, to = to }) (visibility "from") (visibility "to") )
        , ( "SignatureChanged", Decode.succeed SignatureChanged )
        ]
