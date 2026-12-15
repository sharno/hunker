{
  description = "Hunker release builds";
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    crane.url = "github:ipetkov/crane";
    rust-overlay = {
      url = "github:oxalica/rust-overlay";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      nixpkgs,
      crane,
      rust-overlay,
      ...
    }:
    let
      inherit (nixpkgs) lib;
      forSystems = lib.genAttrs [
        "aarch64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      packages = forSystems (
        system:
        let
          pkgs = import nixpkgs {
            inherit system;
            overlays = [ rust-overlay.overlays.default ];
          };
          ui = import ./nix/frontend.nix { inherit pkgs; };
          build =
            target:
            import ./nix/server.nix {
              inherit pkgs crane target;
              inherit (ui) assets;
            };
          native = build pkgs.stdenv.hostPlatform.rust.rustcTarget;
        in
        {
          default = native;
          inherit (ui) assets extension;
          inherit (native) core deps;
        }
        // lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
          intel = build "x86_64-apple-darwin";
        }
      );
    in
    {
      inherit packages;
    };
}
