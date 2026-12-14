module Hunker.Domain.Definition exposing (Origin, Request, Resolution(..), State, Target, Transition(..), choose, decoder, settle)

import Hunker.ApiError exposing (ApiError)
import Hunker.Decode
import Hunker.Diff as Diff
import Hunker.Remote exposing (Remote(..))
import Json.Decode as Decode exposing (Decoder)


type alias Origin =
    { path : String, side : Diff.Side, line : Int, column : Int }


type alias Request scope =
    { scope : scope, origin : Origin }


type alias State scope =
    Remote (Request scope) ApiError { name : String, targets : List Target }


type Transition scope
    = Show (State scope)
    | Open Origin Target


settle : Request scope -> Result ApiError Resolution -> State scope -> Transition scope
settle request result state =
    if state /= Loading request then
        Show state

    else
        case result of
            Err error ->
                Show (Failure request error)

            Ok (Jump target) ->
                Open request.origin target

            Ok (Candidates name targets) ->
                Show (Success request { name = name, targets = targets })


choose : Target -> State scope -> Transition scope
choose target state =
    case state of
        Success request choices ->
            if List.member target choices.targets then
                Open request.origin target

            else
                Show state

        _ ->
            Show state


type Resolution
    = Jump Target
    | Candidates String (List Target)


type alias Target =
    { path : String, line : Int, signature : String }


decoder : Decoder Resolution
decoder =
    let
        target =
            Decode.map3 Target
                (Decode.field "path" Decode.string)
                (Decode.field "line" Decode.int)
                (Decode.field "signature" Decode.string)
    in
    Hunker.Decode.tagged "_tag"
        "definition"
        [ ( "Jump", Decode.map Jump (Decode.field "target" target) )
        , ( "Candidates", Decode.map2 Candidates (Decode.field "name" Decode.string) (Decode.field "targets" (Decode.list target)) )
        ]
