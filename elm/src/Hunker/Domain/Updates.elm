module Hunker.Domain.Updates exposing (Method(..), Report(..), Version, decoder, toString, versionDecoder)

import Json.Decode as Decode exposing (Decoder)


type Version
    = Version String


toString : Version -> String
toString (Version version) =
    version


type Method
    = Binary
    | Homebrew
    | Manual


type Report
    = Current Version
    | Available Version Version Method
    | Restarting Version


versionDecoder : Decoder Version
versionDecoder =
    Decode.map Version Decode.string


decoder : Decoder Report
decoder =
    let
        current =
            Decode.field "current" versionDecoder

        latest =
            Decode.field "latest" versionDecoder

        method =
            Decode.field "method" Decode.string
                |> Decode.andThen
                    (\value ->
                        case value of
                            "binary" ->
                                Decode.succeed Binary

                            "homebrew" ->
                                Decode.succeed Homebrew

                            "manual" ->
                                Decode.succeed Manual

                            _ ->
                                Decode.fail "Unknown update method"
                    )
    in
    Decode.field "status" Decode.string
        |> Decode.andThen
            (\status ->
                case status of
                    "current" ->
                        Decode.map Current current

                    "available" ->
                        Decode.map3 Available current latest method

                    "restarting" ->
                        Decode.map Restarting latest

                    _ ->
                        Decode.fail "Unknown update status"
            )
