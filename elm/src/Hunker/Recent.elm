module Hunker.Recent exposing (Recent, empty, get, put, remove)

{-| A small, tab-local history of successful reads. Keys are domain identities
(including revision where relevant), never untyped JSON or browser URLs.
-}


type Recent key value
    = Recent (List ( key, value ))


empty : Recent key value
empty =
    Recent []


get : key -> Recent key value -> Maybe value
get key (Recent entries) =
    List.filter (Tuple.first >> (==) key) entries |> List.head |> Maybe.map Tuple.second


remove : key -> Recent key value -> Recent key value
remove key (Recent entries) =
    Recent (List.filter (Tuple.first >> (/=) key) entries)


put : key -> value -> Recent key value -> Recent key value
put key value (Recent entries) =
    Recent (List.take 3 (( key, value ) :: List.filter (Tuple.first >> (/=) key) entries))
