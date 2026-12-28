{
  pkgs,
  crane,
  target,
  assets,
}:
let
  inherit (pkgs) lib;
  root = ../.;
  source =
    sets:
    lib.fileset.toSource {
      inherit root;
      fileset = lib.fileset.unions sets;
    };
  # A static executable runs outside the Nix store. Keep the existing GNU
  # release identifier because installed clients use it for update downloads.
  linux = pkgs.stdenv.hostPlatform.isLinux;
  musl = pkgs.pkgsStatic.stdenv.cc;
  rustTarget = if linux then lib.replaceStrings [ "-gnu" ] [ "-musl" ] target else target;
  rust = pkgs.rust-bin.stable.latest.minimal.override { targets = [ rustTarget ]; };
  craneLib = (crane.mkLib pkgs).overrideToolchain rust;
  common = {
    strictDeps = true;
    doCheck = false;
    CARGO_BUILD_TARGET = rustTarget;
    nativeBuildInputs = [ pkgs.cmake ];
  }
  // lib.optionalAttrs linux {
    TARGET_CC = "${musl}/bin/${musl.targetPrefix}cc";
    TARGET_CXX = "${musl}/bin/${musl.targetPrefix}c++";
    CARGO_BUILD_RUSTFLAGS = "-C target-feature=+crt-static";
  };
  # Only the executable carries the release version. Exclude its manifest
  # and lock entry so a version bump can reuse the entire server library.
  lock = builtins.fromTOML (builtins.readFile ../Cargo.lock);
  workspace = (builtins.fromTOML (builtins.readFile ../Cargo.toml)).workspace;
  coreArgs = common // {
    pname = "hunker-core";
    version = "0";
    src = source [
      (lib.fileset.difference ../server/src (
        lib.fileset.unions [
          ../server/src/main.rs
          ../server/src/frontend.rs
        ]
      ))
    ];
    cargoLockParsed = lock // {
      package = builtins.filter (p: p.name != "hunker") lock.package;
    };
    postPatch = ''
      cp ${
        craneLib.writeTOML "Cargo.toml" {
          workspace = workspace // {
            members = [ "server/src" ];
          };
        }
      } Cargo.toml
    '';
    buildPhaseCargoCommand = "cargo build --release --locked -p hunker-core";
  };
  deps = craneLib.buildDepsOnly coreArgs;
  core = craneLib.mkCargoDerivation (coreArgs // { cargoArtifacts = deps; });
in
craneLib.buildPackage (
  common
  // {
    pname = "hunker";
    version = (builtins.fromTOML (builtins.readFile ../server/Cargo.toml)).package.version;
    src = source [
      ../server
      ../Cargo.toml
      ../Cargo.lock
    ];
    cargoArtifacts = core;
    HUNKER_ASSETS = assets;
    HUNKER_RELEASE_TARGET = target;
    # Nixpkgs replaces the SDK's universal iconv stub with a host-only dylib
    # under /nix/store. Link to the copy provided by macOS on both CPUs.
    preBuild = lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
      export NIX_LDFLAGS="-L${pkgs.apple-sdk.src}/usr/lib $NIX_LDFLAGS"
    '';
    postPatch = ''
      ln -s ${assets} elm
      mkdir -p node_modules/@highlightjs
      ln -s ${assets}/highlight node_modules/@highlightjs/cdn-assets
      ln -s ${assets}/dompurify node_modules/dompurify
      ln -s ${assets}/mermaid node_modules/mermaid
    '';
    passthru = { inherit core deps; };
  }
)
