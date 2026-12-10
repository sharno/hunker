module Hunker.Domain.FileRole exposing
    ( FileRole(..)
    , Group(..)
    , all
    , decoder
    , group
    , groupLabel
    , groups
    , label
    , plural
    , toKey
    )

{-| What a changed file is for, decoded from the server's classification.
Groups order a review: code first, generated material last.
-}

import Hunker.Decode
import Json.Decode exposing (Decoder)


type FileRole
    = Source
    | Config
    | Test
    | Fixture
    | Snapshot
    | Lockfile
    | Generated
    | Vendored
    | Docs


type Group
    = CodeGroup
    | ConfigGroup
    | TestGroup
    | DocsGroup
    | GeneratedGroup


all : List FileRole
all =
    [ Source, Config, Test, Fixture, Snapshot, Lockfile, Generated, Vendored, Docs ]


toKey : FileRole -> String
toKey role =
    case role of
        Source ->
            "source"

        Config ->
            "config"

        Test ->
            "test"

        Fixture ->
            "fixture"

        Snapshot ->
            "snapshot"

        Lockfile ->
            "lockfile"

        Generated ->
            "generated"

        Vendored ->
            "vendored"

        Docs ->
            "docs"


label : FileRole -> String
label role =
    case role of
        Source ->
            "code"

        Config ->
            "config"

        Test ->
            "test"

        Fixture ->
            "fixture"

        Snapshot ->
            "snapshot"

        Lockfile ->
            "lockfile"

        Generated ->
            "generated"

        Vendored ->
            "vendored"

        Docs ->
            "docs"


plural : FileRole -> String
plural role =
    case role of
        Source ->
            "code files"

        Config ->
            "config files"

        Test ->
            "tests"

        Fixture ->
            "test fixtures"

        Snapshot ->
            "snapshots"

        Lockfile ->
            "lockfiles"

        Generated ->
            "generated files"

        Vendored ->
            "vendored files"

        Docs ->
            "docs"


group : FileRole -> Group
group role =
    case role of
        Source ->
            CodeGroup

        Config ->
            ConfigGroup

        Test ->
            TestGroup

        Fixture ->
            TestGroup

        Snapshot ->
            TestGroup

        Docs ->
            DocsGroup

        Lockfile ->
            GeneratedGroup

        Generated ->
            GeneratedGroup

        Vendored ->
            GeneratedGroup


{-| Every group in review order: code first, generated material last.
-}
groups : List Group
groups =
    [ CodeGroup, ConfigGroup, TestGroup, DocsGroup, GeneratedGroup ]


groupLabel : Group -> String
groupLabel value =
    case value of
        CodeGroup ->
            "Code"

        ConfigGroup ->
            "Config"

        TestGroup ->
            "Tests"

        DocsGroup ->
            "Docs"

        GeneratedGroup ->
            "Generated & lockfiles"


decoder : Decoder FileRole
decoder =
    Hunker.Decode.enum "file role" (List.map (\role -> ( toKey role, role )) all)
