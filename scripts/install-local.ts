// Runs this checkout as the Hunker on this Mac, so a change is live one command
// after it is written. Releases through Homebrew are for everyone else.
//
//   bun run install:local               build, install, (re)start
//   bun run install:local --uninstall   stop and remove
//
// It builds the release binary and the extension, installs the binary at
// ~/.local/bin/hunker, and runs it as a launchd agent that starts at login.
// Load Chrome's unpacked extension from extension/dist once; later builds
// update it in place (reload it in chrome://extensions to pick them up).
import { spawnSync } from "node:child_process";
import {
  copyFileSync,
  mkdirSync,
  renameSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import { homedir, userInfo } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("..", import.meta.url));
const label = "dev.hunker.local";
const brewLabel = "sh.brew.hunker";
const home = homedir();
const binary = join(home, ".local/bin/hunker");
const plist = join(home, "Library/LaunchAgents", `${label}.plist`);
const log = join(home, "Library/Logs/hunker.log");
const domain = `gui/${userInfo().uid}`;
const port = process.env["HUNKER_PORT"] ?? "5173";

type Action = "install" | "uninstall";

function parseAction(argv: readonly string[]): Action {
  switch (argv.join(" ")) {
    case "":
      return "install";
    case "--uninstall":
      return "uninstall";
    default:
      return fail("Usage: bun run install:local [--uninstall]");
  }
}

function fail(message: string): never {
  console.error(message);
  process.exit(1);
}

function run(command: string, args: readonly string[]): void {
  const result = spawnSync(command, args, { cwd: root, stdio: "inherit" });
  if (result.status !== 0) {
    fail(`${command} ${args.join(" ")} failed.`);
  }
}

function succeeds(command: string, args: readonly string[]): boolean {
  return spawnSync(command, args, { stdio: "ignore" }).status === 0;
}

function isCargoMetadata(
  value: unknown,
): value is { target_directory: string } {
  return (
    typeof value === "object" &&
    value !== null &&
    "target_directory" in value &&
    typeof value.target_directory === "string"
  );
}

function targetDirectory(): string {
  const result = spawnSync(
    "cargo",
    ["metadata", "--format-version", "1", "--no-deps"],
    { cwd: root, encoding: "utf8" },
  );
  if (result.status !== 0) {
    fail("cargo metadata failed.");
  }
  const metadata: unknown = JSON.parse(result.stdout);
  return isCargoMetadata(metadata)
    ? metadata.target_directory
    : fail("cargo metadata has no target_directory.");
}

const escapeXml = (text: string) =>
  text.replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;");

// The agent gets the installing shell's PATH so it finds the same git and gh.
const agent = () => `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>${label}</string>
  <key>ProgramArguments</key><array><string>${escapeXml(binary)}</string></array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key><string>${escapeXml(process.env["PATH"] ?? "/usr/bin:/bin")}</string>
    <key>HUNKER_PORT</key><string>${escapeXml(port)}</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>${escapeXml(log)}</string>
  <key>StandardErrorPath</key><string>${escapeXml(log)}</string>
</dict>
</plist>
`;

const pause = (milliseconds: number): Promise<void> =>
  new Promise((done) => setTimeout(done, milliseconds));

// bootout returns while launchd still tears the agent down, and a bootstrap
// in that window fails with an I/O error, so wait until it is gone.
async function unloaded(deadline: number): Promise<boolean> {
  if (!succeeds("launchctl", ["print", `${domain}/${label}`])) {
    return true;
  }
  if (Date.now() > deadline) {
    return false;
  }
  await pause(100);
  return unloaded(deadline);
}

async function stop(): Promise<void> {
  // bootout fails when the agent is not loaded, which is the state we want.
  succeeds("launchctl", ["bootout", `${domain}/${label}`]);
  if (!(await unloaded(Date.now() + 10_000))) {
    fail(`launchd still runs ${label} after bootout.`);
  }
}

// The new agent's /api/about, or undefined once the deadline passes.
async function answers(deadline: number): Promise<string | undefined> {
  const about = await fetch(`http://127.0.0.1:${port}/api/about`)
    .then((response) => (response.ok ? response.text() : undefined))
    .catch(() => undefined);
  if (about !== undefined || Date.now() > deadline) {
    return about;
  }
  await pause(250);
  return answers(deadline);
}

async function install(): Promise<void> {
  if (succeeds("launchctl", ["print", `${domain}/${brewLabel}`])) {
    fail(
      "Homebrew's Hunker service holds the port. Stop it first:\n  brew services stop sharno/tap/hunker",
    );
  }
  run("cargo", ["build", "--release", "--locked", "-p", "hunker"]);
  run("bun", ["run", "extension:build"]);

  // Replace the binary by rename: overwriting a running executable in place
  // can kill it with a code-signing fault.
  mkdirSync(join(home, ".local/bin"), { recursive: true });
  copyFileSync(join(targetDirectory(), "release/hunker"), `${binary}.new`);
  renameSync(`${binary}.new`, binary);

  mkdirSync(join(home, "Library/LaunchAgents"), { recursive: true });
  writeFileSync(plist, agent());
  await stop();
  run("launchctl", ["bootstrap", domain, plist]);

  const about = await answers(Date.now() + 15_000);
  if (about === undefined) {
    fail(`Hunker did not answer on port ${port}. See ${log}.`);
  }
  console.log(`Hunker runs from this checkout: ${about}`);
  console.log(
    `Chrome extension: load or reload ${join(root, "extension/dist")}`,
  );
}

async function uninstall(): Promise<void> {
  await stop();
  rmSync(plist, { force: true });
  rmSync(binary, { force: true });
  console.log("Removed the local Hunker agent and binary.");
}

const action = parseAction(process.argv.slice(2));
switch (action) {
  case "install":
    await install();
    break;
  case "uninstall":
    await uninstall();
    break;
}
