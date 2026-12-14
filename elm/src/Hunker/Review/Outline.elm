module Hunker.Review.Outline exposing (Model, Request, Source, collapse, content, init, path, settle, toggle)

import Array exposing (Array)
import Dict exposing (Dict)
import Hunker.ApiError exposing (ApiError)
import Hunker.Diff exposing (Side(..))
import Hunker.Domain.Navigation exposing (Symbol)
import Hunker.Domain.Review exposing (FullFile)
import Hunker.Domain.Source as Source exposing (Presentation)
import Hunker.Remote exposing (Remote(..))
import Hunker.Review.Session as Session
import Set exposing (Set)


{-| The outline owns its expansions. Fetching the implementation here must
never turn on full-file mode in the diff. Share one request per file.
-}
type Model
    = Model Session.Id (Set ( String, String, Int )) (Dict String (Remote Request ApiError Contents))


type Request
    = Request Session.Id String


type alias Contents =
    { old : Source, new : Source }


type alias Source =
    { lines : Array String, presentation : Presentation }


init : Session.Id -> Model
init session =
    Model session Set.empty Dict.empty


collapse : Model -> Model
collapse (Model session _ files) =
    Model session Set.empty files


path : Request -> String
path (Request _ file) =
    file


key : Symbol -> ( String, String, Int )
key symbol =
    let
        location =
            symbol.location
    in
    ( location.path
    , symbol.label
    , case location.side of
        NewSide ->
            location.line

        OldSide ->
            negate location.line
    )


toggle : Symbol -> Model -> ( Model, Maybe Request )
toggle symbol (Model session expanded files) =
    let
        location =
            symbol.location

        open =
            Set.insert (key symbol) expanded

        request =
            Request session location.path

        load =
            ( Model session open (Dict.insert location.path (Loading request) files), Just request )

        flip =
            if Set.member (key symbol) expanded then
                ( Model session (Set.remove (key symbol) expanded) files, Nothing )

            else
                ( Model session open files, Nothing )
    in
    case Dict.get location.path files |> Maybe.withDefault NotAsked of
        Failure _ _ ->
            load

        NotAsked ->
            load

        Loading _ ->
            flip

        Success _ _ ->
            flip


settle : Request -> Result ApiError FullFile -> Model -> Model
settle request result ((Model session expanded files) as model) =
    let
        source presentation contents =
            { lines = Array.fromList (String.lines contents), presentation = presentation }
    in
    case Dict.get (path request) files of
        Just (Loading expected) ->
            if expected == request then
                let
                    next =
                        case result of
                            Err error ->
                                Failure request error

                            Ok full ->
                                Success request
                                    { old = source (Source.fileOld full.presentation) full.oldText
                                    , new = source (Source.fileNew full.presentation) full.newText
                                    }
                in
                Model session expanded (Dict.insert (path request) next files)

            else
                model

        _ ->
            model


content : Symbol -> Model -> Remote Request ApiError Source
content symbol (Model _ expanded files) =
    let
        location =
            symbol.location
    in
    if Set.member (key symbol) expanded then
        case Dict.get location.path files |> Maybe.withDefault NotAsked of
            Success request file ->
                case location.side of
                    OldSide ->
                        Success request file.old

                    NewSide ->
                        Success request file.new

            Loading request ->
                Loading request

            Failure request error ->
                Failure request error

            NotAsked ->
                NotAsked

    else
        NotAsked
