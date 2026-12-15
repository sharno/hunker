module Hunker.Review.Highlights exposing (Item, Report, Request, State, begin, decoder, reuse, settle)

import Hunker.ApiError exposing (ApiError)
import Hunker.Domain.Navigation as Navigation
import Hunker.Domain.Settings exposing (HighlightModel)
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Session as Session
import Json.Decode as Decode exposing (Decoder)


type Request
    = Request Session.Id HighlightModel


type alias Report =
    { sampled : Int, eligible : Int, items : List Item }


type alias Item =
    { label : String, location : Navigation.Location, change : String, summary : String }


type alias State =
    Remote Request ApiError Report


reuse : Session.Id -> Maybe HighlightModel -> State -> State
reuse session model state =
    case state of
        Success (Request previous selected) _ ->
            if previous == session && Just selected == model then
                state

            else
                NotAsked

        _ ->
            NotAsked


begin : Session.Id -> HighlightModel -> State -> Maybe Request
begin session model state =
    case state of
        Loading _ ->
            Nothing

        NotAsked ->
            Just (Request session model)

        Failure _ _ ->
            Nothing

        Success _ _ ->
            Nothing


settle : Request -> Result ApiError Report -> State -> State
settle request result state =
    if state == Loading request then
        case result of
            Ok report ->
                Success request report

            Err error ->
                Failure request error

    else
        state


decoder : Decoder Report
decoder =
    Decode.map3 Report
        (Decode.field "sampled" Decode.int)
        (Decode.field "eligible" Decode.int)
        (Decode.field "items"
            (Decode.list
                (Decode.map4 Item
                    (Decode.field "label" Decode.string)
                    (Decode.field "location" Navigation.locationDecoder)
                    (Decode.field "change" Decode.string)
                    (Decode.field "summary" Decode.string)
                )
            )
        )
