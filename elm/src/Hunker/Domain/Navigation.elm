module Hunker.Domain.Navigation exposing (Group, Index, Kind(..), Location, Site, Symbol, Usage(..), decoder, empty)

import Dict exposing (Dict)
import Hunker.Decode as Helper
import Hunker.Diff exposing (Side(..))
import Hunker.Domain.Signal as Signal exposing (Signal)
import Json.Decode as D exposing (Decoder)


type alias Index =
    { symbols : List Symbol, references : Dict String (List Site), groups : List Group }


type alias Symbol =
    { name : String, label : String, kind : Kind, location : Location, signals : List Signal }


type Kind
    = Function
    | Type
    | Value


type alias Location =
    { path : String, side : Side, line : Int }


type Usage
    = Definition
    | Call
    | Test
    | Reference


type alias Site =
    { kind : Usage, location : Location, preview : String }


type alias Group =
    { pattern : String, matches : List Site, exceptions : List Site }


empty : Index
empty =
    { symbols = [], references = Dict.empty, groups = [] }


decoder : Decoder Index
decoder =
    let
        str key =
            D.field key D.string

        location =
            D.field "location"
                (D.map3 Location
                    (str "path")
                    (D.field "side" (Helper.enum "side" [ ( "Old", OldSide ), ( "New", NewSide ) ]))
                    (D.field "line" D.int)
                )

        symbol =
            D.map5 Symbol
                (str "name")
                (str "label")
                (D.field "kind" (Helper.enum "symbol kind" [ ( "Function", Function ), ( "Type", Type ), ( "Value", Value ) ]))
                location
                (D.field "signals" (D.list Signal.decoder))

        sites =
            D.list
                (D.map3 Site
                    (D.field "kind" (Helper.enum "usage" [ ( "Definition", Definition ), ( "Call", Call ), ( "Test", Test ), ( "Reference", Reference ) ]))
                    location
                    (str "preview")
                )

        group =
            D.map3 Group (str "pattern") (D.field "matches" sites) (D.field "exceptions" sites)
    in
    D.map3 Index (D.field "symbols" (D.list symbol)) (D.field "references" (D.dict sites)) (D.field "groups" (D.list group))
