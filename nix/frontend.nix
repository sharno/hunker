{ pkgs }:
let
  inherit (pkgs) lib;
  elm = lib.importJSON ../elm.json;
  hashes = import ./elm-hashes.nix;
  packages =
    elm.dependencies.direct
    // elm.dependencies.indirect
    // elm.test-dependencies.direct
    // elm.test-dependencies.indirect;
  elmHome = pkgs.elmPackages.fetchElmDeps {
    elmVersion = elm.elm-version;
    # Nixpkgs' registry predates several versions in elm.json. Elm requires
    # a registry even when every package is already present in ELM_HOME.
    registryDat =
      pkgs.runCommand "registry.dat"
        {
          nativeBuildInputs = [ pkgs.bun ];
          versions = builtins.toJSON packages;
        }
        ''
          bun ${./registry.js} > "$out"
        '';
    elmPackages = lib.mapAttrs (name: version: {
      inherit version;
      sha256 = hashes.${name};
    }) packages;
  };
  javascript = pkgs.runCommand "hunker-elm" { nativeBuildInputs = [ pkgs.elmPackages.elm ]; } ''
    cp ${../elm.json} elm.json
    mkdir elm
    cp -R ${../elm/src} elm/src
    ${elmHome}
    elm make elm/src/Main.elm --optimize --output=app.js
    mv app.js $out
  '';
  css = pkgs.runCommand "hunker-css" { nativeBuildInputs = [ pkgs.tailwindcss_4 ]; } ''
    cp -R ${../elm} elm
    tailwindcss -i elm/styles.css -o $out --minify
  '';
  package = lib.importJSON ../package.json;
  highlight = pkgs.fetchurl {
    url = "https://registry.npmjs.org/@highlightjs/cdn-assets/-/cdn-assets-${
      package.devDependencies."@highlightjs/cdn-assets"
    }.tgz";
    hash = "sha512-KvOKXODaiFmId9xaq3xc5xCL66wVLUuOngDbO9B/kewbFTqdGbn2nJxNhN3H5R1cgDTVj6R8vH0zgiNDEGjpDw==";
  };
  dompurify = pkgs.fetchurl {
    url = "https://registry.npmjs.org/dompurify/-/dompurify-${package.devDependencies.dompurify}.tgz";
    hash = "sha512-9fRTM0QJhaSDzR2y4Ym59AW3J3wvNIsQrFQmDilCsExEA/Daks2t5UXh75tE38PB7v8S2/3+JP1UT89Zo9YvEg==";
  };
  mermaid = pkgs.fetchurl {
    url = "https://registry.npmjs.org/mermaid/-/mermaid-${package.devDependencies.mermaid}.tgz";
    hash = "sha512-8uCLCSeow+N6CrNzAB54lbNFipC1DOPXZeOTeSlfvJaNUohg0A9eebmJNxs4Ik/OyEDqmF2thvyCzkwkmNnTtg==";
  };
in
{
  assets = pkgs.runCommand "hunker-assets" { } ''
    mkdir -p $out/highlight $out/dompurify $out/mermaid
    cp ${../elm/markdown.js} $out/markdown.js
    tar -xzf ${dompurify} --strip-components=1 -C $out/dompurify package/LICENSE package/dist/purify.min.js
    # Keep both outputs reachable when CI collects the rest of the store.
    ln -s ${javascript} $out/app.js
    ln -s ${css} $out/app.css
    cp ${../elm/viewport.js} $out/viewport.js
    cp ${../elm/time.js} $out/time.js
    tar -xzf ${highlight} --strip-components=1 -C $out/highlight package/LICENSE package/highlight.min.js
    tar -xzf ${mermaid} --strip-components=1 -C $out/mermaid package/LICENSE package/dist/mermaid.min.js
  '';

  extension = pkgs.runCommand "hunker-extension" { nativeBuildInputs = [ pkgs.bun ]; } ''
    cp -R ${../extension} extension
    chmod -R u+w extension
    ${package.scripts."extension:build"}
    mv extension/dist $out
  '';
}
