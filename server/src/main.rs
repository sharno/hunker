mod frontend;

fn main() -> std::process::ExitCode {
    hunker_core::start(
        hunker_core::Build {
            version: env!("CARGO_PKG_VERSION"),
            target: env!("HUNKER_TARGET"),
            fixtures: concat!(
                env!("CARGO_MANIFEST_DIR"),
                "/../elm/src/Hunker/Generated/ContractFixtures.elm"
            ),
        },
        frontend::ASSETS,
    )
}
