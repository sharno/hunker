use std::{env, path::Path, process::Command};

fn main() {
    println!("cargo:rerun-if-env-changed=HUNKER_RELEASE_TARGET");
    println!(
        "cargo:rustc-env=HUNKER_TARGET={}",
        env::var("HUNKER_RELEASE_TARGET")
            .or_else(|_| env::var("TARGET"))
            .expect("Cargo target")
    );
    let manifest_dir = env::var("CARGO_MANIFEST_DIR").expect("Cargo provides CARGO_MANIFEST_DIR");
    let workspace = Path::new(&manifest_dir)
        .parent()
        .expect("server belongs to the Hunker workspace");
    let output = env::var("OUT_DIR").expect("Cargo provides OUT_DIR");
    let output = Path::new(&output);

    // The flake builds Elm and Tailwind separately from the platform binaries.
    println!("cargo:rerun-if-env-changed=HUNKER_ASSETS");
    if let Some(assets) = env::var_os("HUNKER_ASSETS") {
        for name in ["app.js", "app.css"] {
            let asset = Path::new(&assets).join(name);
            println!("cargo:rerun-if-changed={}", asset.display());
            std::fs::copy(asset, output.join(name)).expect("copy compiled frontend");
        }
        return;
    }

    println!("cargo:rerun-if-changed={}", workspace.join("elm").display());
    println!(
        "cargo:rerun-if-changed={}",
        workspace.join("elm.json").display()
    );

    run(
        workspace,
        &workspace.join("node_modules/.bin/elm"),
        &[
            "make",
            "elm/src/Main.elm",
            "--optimize",
            "--output",
            output.join("app.js").to_string_lossy().as_ref(),
        ],
        "Elm compiler",
    );
    run(
        workspace,
        &workspace.join("node_modules/.bin/tailwindcss"),
        &[
            "-i",
            "elm/styles.css",
            "-o",
            output.join("app.css").to_string_lossy().as_ref(),
            "--minify",
        ],
        "Tailwind compiler",
    );
}

fn run(workspace: &Path, executable: &Path, arguments: &[&str], name: &str) {
    assert!(
        executable.is_file(),
        "{name} is unavailable at {}. Run `bun install` before building Hunker.",
        executable.display()
    );
    let status = Command::new(executable)
        .args(arguments)
        .current_dir(workspace)
        .status()
        .unwrap_or_else(|error| panic!("Could not start {name}: {error}"));
    assert!(status.success(), "{name} failed with {status}");
}
