module Hunker.Domain.Navigation exposing (Declaration, Edit, Group, Index, Kind(..), Location, Site, Symbol, Usage(..), decoder, empty, highlightCount, locationDecoder)

import Dict exposing (Dict)
import Hunker.Decode as Helper
import Hunker.Diff exposing (Side(..))
import Hunker.Domain.Signal as Signal exposing (Signal)
import Json.Decode as D exposing (Decoder)


type alias Index =
    { symbols : List Symbol, highlights : List Symbol, edits : List Edit, references : Dict String (List Site), groups : List Group }


type alias Edit =
    { location : Location, before : Maybe String, after : String }


highlightCount : Index -> Int
highlightCount index =
    List.length index.highlights + List.length index.edits


type alias Symbol =
    { name : String, label : String, kind : Kind, location : Location, signals : List Signal, declaration : Maybe Declaration }


type alias Declaration =
    { header : String, previous : Maybe String, firstLine : Int, lastLine : Int }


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
    { symbols = [], highlights = [], edits = [], references = Dict.empty, groups = [] }


locationDecoder : Decoder Location
locationDecoder =
    D.map3 Location
        (D.field "path" D.string)
        (D.field "side" (Helper.enum "side" [ ( "Old", OldSide ), ( "New", NewSide ) ]))
        (D.field "line" D.int)


decoder : Decoder Index
decoder =
    let
        str key =
            D.field key D.string

        location =
            D.field "location" locationDecoder

        symbol =
            D.map6 Symbol
                (str "name")
                (str "label")
                (D.field "kind" (Helper.enum "symbol kind" [ ( "Function", Function ), ( "Type", Type ), ( "Value", Value ) ]))
                location
                (D.field "signals" (D.list Signal.decoder))
                (D.field "declaration"
                    (D.nullable
                        (D.map4 Declaration (str "header") (D.field "previous" (D.nullable D.string)) (D.field "firstLine" D.int) (D.field "lastLine" D.int))
                    )
                )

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
    D.map4
        (\symbols -> Index symbols (List.filter (\item -> not (List.isEmpty item.signals)) symbols))
        (D.field "symbols" (D.list symbol))
        (D.field "edits" (D.list (D.map3 Edit location (D.field "before" (D.nullable D.string)) (str "after"))))
        (D.field "references" (D.dict sites))
        (D.field "groups" (D.list group))
