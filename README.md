# Hunker

Review pull requests on your machine, fast. Hunker opens any GitHub pull
request, commit, or comparison as a syntax-highlighted, side-by-side diff with
changed functions, word-level highlights, moved-code detection, and the PR's
review threads. You can reply, comment, and approve without leaving it.

## Quick start

```bash
brew install sharno/tap/hunker && brew services start hunker
```

Open [http://127.0.0.1:5173](http://127.0.0.1:5173) and paste a GitHub pull
request URL. Or replace `github.com` with `127.0.0.1:5173` in any PR URL:

```text
https://github.com/astral-sh/uv/pull/23628
http://127.0.0.1:5173/astral-sh/uv/pull/23628
```

Private repositories use `GITHUB_TOKEN`, `GH_TOKEN`, or your `gh auth login`
session. The token never reaches the browser.

Click **GitHub** or press `g o` to open the current view in a new tab. The link
keeps the selected file, line range or comment. Use the arrow beside **GitHub**
to jump to the repository’s Code, Issues, Pull requests, Actions, Commits or
Releases page.

Open [Review requests](http://127.0.0.1:5173/pulls/reviews) in the top bar or
press `g r` to see GitHub's open review requests across repositories. Choose
**Direct** for requests to you or **Teams** for requests to any of your teams.
Each row shows **You** for a direct request and a badge for each requested team.
Click a team badge to filter the list, then click it again to clear the filter.
You can also filter by repository, PR number, title, or author. Select a row to
open its diff. Each row includes CI, unresolved conversations, viewed files and
new commits since your last review. A + after a count marks a partial result on
large PRs.

Hunker keeps recent pages in memory in each browser tab. When you return, it
shows the last successful result while checking for changes. The visible page
also checks every two minutes and when the tab becomes visible again. Files and
searches reuse results for the same Git revision. If a PR changes while you’re
drafting a review, finish or clear your edits before loading the new revision.
Reloading the browser clears the cache.

Use **Conversation** for the description, general comments, reviews, commits and
checks. Links to individual comments and reviews open the relevant event. Hunker
uses GitHub’s rendered Markdown for descriptions, comments and reviews. It
sanitizes the HTML locally and keeps task lists read-only. **Changes since your
last review** opens a read-only comparison between the reviewed commit and the
head you opened. If history diverged, Hunker labels the common ancestor used by
the comparison. Return to **All files** to post a review. Hunker checks the head
before submitting and pins each submission to the commit you reviewed.

Homebrew works on macOS and Linux. Git must be on `PATH`.

## Update Hunker

Click the version in the top bar or press `g u`. Hunker checks the public GitHub
release feed on startup and every six hours. Choose **Check for updates** for a
fresh check. When an update is available, choose **Update to v…** to install it
and restart the server. Finish any drafts before reloading the tab.

Homebrew installs use `brew upgrade sharno/tap/hunker`. Standalone binaries and
the local launchd install verify the release archive’s SHA-256 and binary
version before replacing the executable. The checkout and unpacked Chrome
extension are separate. Cargo builds show the release link so you can rebuild
from source.

## Open GitHub links in Hunker

The Hunker Chrome extension sends pull requests, commits, and comparisons you
open on GitHub straight to Hunker. It redirects only while Hunker is running, so
GitHub behaves as usual when it isn't.

Paste a link to a changed file, a diff line or range, an inline comment or
reply, or a repository file with `#L42-L50`. Hunker opens the selected file,
expands the relevant hunk or thread, and highlights the target. Click a line
number or comment timestamp to link to it.

For a comment on one line, click **+** next to its number. To comment on
multiple lines, drag in the line-number gutter or click the first number and
Shift-click the last. You can select upwards or downwards within a single patch
hunk. In split view, stay on one side. In unified view, a selection can include
both deletions and additions. The editor opens below the range. Press `⌘ Enter`
or `Ctrl Enter` to post the comment on GitHub.

Until the Chrome Web Store listing is live, load it from the Homebrew install:

1. Open `chrome://extensions` and turn on **Developer mode**.
2. Click **Load unpacked**.
3. Pick the folder this prints:

   ```bash
   echo "$(brew --prefix)/var/hunker/extension"
   ```

`brew upgrade` refreshes that folder in place, so Chrome keeps the extension.
The popup opens the current GitHub page in Hunker, chooses which pages redirect,
and sets the port.

### Bookmarklet

Without the extension, a bookmark opens the GitHub page you are on in Hunker.
Create a bookmark and paste this as its URL:

```text
javascript:void(location.host==='github.com'?location.assign('http://127.0.0.1:5173'+location.pathname+location.search+location.hash):alert('Open a GitHub page first.'))
```

It assumes the default port, 5173; edit the URL if you run Hunker elsewhere.

## What you get

![Word-level changes in a side-by-side Rust diff](docs/screenshots/review.png)

- Side-by-side or unified diffs with syntax highlighting for Rust, TypeScript,
  TSX, JavaScript, JSX, Python, and OpenTofu/HCL
- Word- or character-level change highlights, with whitespace-only changes
  hidden
- Hunk headers name changed functions. Use **Functions** to jump to a change.
- Changed functions carry badges for facts read from both syntax trees: a
  changed signature or visibility, and `unsafe`, panics, `unwrap`/`expect`,
  TypeScript non-null `!`, locks or `catch`/`except` gained or lost. Safety and
  error-handling changes are amber. **Symbols** shows the same badges. Test code
  gets none.
- Move links connect both ends, including methods moved between owners.
  **Compare edits** shows the changes inside a moved declaration.
- **Symbols** searches changed declarations across the PR. **Refs** lists
  possible definitions, callers and tests in changed files, including lines
  outside the patch. Matches use identifier names and can include unrelated
  symbols with the same name.
- **Edits** groups repeated single-line call renames and argument additions or
  removals. Divergent edits appear first. The original diff stays intact.
- The review toolbar (the **Diff options** menu on narrow screens) and
  **Settings** let you fold Rust tests, imports, formatting, unchanged moves and
  generated files independently. Edited moves stay expanded. Whole test files
  have their own setting.
- Full-file expansion pinned to the reviewed revision
- The PR's commits, each viewable as its own diff
- A file tree, change search, and per-file "Mark reviewed" that opens the next
  unreviewed file. PR progress syncs with GitHub. Changed files that lost their
  viewed status are flagged for re-review.

![A review thread on a diff line, with a reply box](docs/screenshots/conversation.png)

- **Threads** starts with unresolved conversations. Choose **All** or
  **Resolved** to see closed discussions. **Mine** limits any filter to threads
  you started or replied to. Selecting a match opens your comment in the diff.
- Hunks with open discussions stay expanded by default. Reply, resolve, reopen,
  comment, approve or request changes from Hunker.
- Merge, squash, or rebase a PR, add it to the merge queue, or turn on
  auto-merge, as `gh pr merge` does. Every merge is pinned to the head you
  reviewed, so GitHub refuses it if the branch moved.
- The PR header shows its state (open, draft, merged, closed), each reviewer's
  latest stance or pending request, and what still blocks the merge: missing
  reviews, requested changes, failing or running checks, or a branch rule.
  **Approve** is disabled with a reason when approving can't change anything:
  the PR is merged, closed, queued, yours, or you already approved its head.
- **Request** in the reviewers row opens a picker with GitHub's suggestions and
  your teams; type to search people and teams, then click or press Enter to ask
  for a review. Each reviewer has a button to withdraw a pending request or ask
  again after they reviewed.
- Stacked PRs: a PR whose base is another open PR's branch shows the whole
  stack, down to the branch it lands on, with links to switch between them
- Local clones: reviews read diffs from your checkout when one exists and fall
  back to GitHub when it doesn't
- Repository pages with a file browser, `git grep` and fuzzy search, branches,
  and pull lists

### Go to definition

Hold ⌘ on macOS or Ctrl elsewhere and click an identifier in a diff or
repository file. Hunker opens the definition, expands hidden context and
highlights the line. Browser Back returns to the use. If several definitions fit
or a method needs type information, pick a signature in the list. Press Escape
to dismiss it.

Hunker uses Tree-sitter to find local bindings, parameters, functions and common
named imports in Rust, Python, JavaScript and TypeScript. Deleted lines use the
base revision. With a local clone, Hunker can also look beyond the changed files
at the same commit without switching branches. This search checks up to 32
matching source files of at most 500 KB each. Dynamic dispatch, re-exports and
macros can leave a name unresolved.

### Review highlights

Open the **Highlights** tab or press `h` on a PR, commit or comparison. With
semantic analysis enabled, each badged function appears once. Safety and
error-handling changes come first, followed by other code changes and examples.
Configuration files and source files without changed functions show a preview of
the first eligible edit. Click a row to jump to its diff.

Choose **AI** or press `Shift+H` to switch to local summaries. Inference is off
by default. To use it, start Ollama locally, run `ollama pull qwen3.5:2b` or
`ollama pull qwen3.5:4b`, and select that model in Highlights or Settings.
Opening AI Highlights starts generation automatically once the selected model is
saved. Opening a regular diff never starts inference. Return to the tab to reuse
results or choose **Rerun** to regenerate them.

Hunker selects an added line for each of up to three changes, prioritizing
badged functions. It sends the selected lines and short excerpts to Ollama on
`127.0.0.1:11434`. Tests, docs and generated files are skipped. The model writes
the explanation. Hunker links the original line in the pinned diff. Verify model
suggestions against the diff before acting on them. They don't change the badges
or post to GitHub.

### Outline

Press `Shift+O` on a PR, commit or comparison to see changed types and function
signatures grouped by file. Expand a signature to read its implementation.
Select the line number on the right to open the diff. File groups follow your
file visibility preferences. Expanding a body leaves the diff folds alone.

### Keyboard shortcuts

Press `?` for the shortcuts on this page. Open the command palette with `⌘⇧P` /
`Ctrl+Shift+P` or `⌘K` / `Ctrl+K`. Type part of a command, use the arrow keys to
select it, then press Enter. Escape closes the palette. Uppercase letters on
buttons include Shift.

| Keys                        | Action                                                  |
| --------------------------- | ------------------------------------------------------- |
| `j` / `k`                   | Next / previous file                                    |
| Right / Left or `n` / `p`   | Next / previous hunk                                    |
| `]` / `[`                   | Next / previous unreviewed file                         |
| `.` / `,`                   | Next / previous thread in the current filter            |
| `}` / `{`                   | Next / previous changed function                        |
| `'` / `;`                   | Next / previous matching diff line                      |
| `h` / `H`                   | Deterministic / local AI highlights                     |
| `O`                         | Outline of changed types and functions                  |
| `s` / `o`                   | Find a symbol / open Conversation                       |
| `v`                         | Mark the file reviewed and open the next unreviewed one |
| `x` / `e`                   | Collapse the file / show the full file                  |
| `u` / `w` / `i`             | Split or unified / whitespace / GitHub comments         |
| `a` / `l`                   | Cycle diff scope / inline diff mode                     |
| `T` / `I` / `F` / `M` / `G` | Fold tests / imports / formatting / moves / generated   |
| `g u`                       | Open Hunker updates                                     |
| `t`                         | Filter changed files                                    |
| `d` / `c` / `f`             | Description in Conversation / commits / changed files   |
| `/`                         | Open a GitHub URL                                       |
| `g c` / `g p`               | Repository code / pull requests                         |
| `g r`                       | Review requests across repositories                     |
| `⌘ Enter` / `Ctrl Enter`    | Submit a comment                                        |

URLs mirror GitHub's (`/:owner/:repo/pull/:number/files`, `/commit/:sha`,
`/compare/:range`, `/blob/:ref/:path`), so links are safe to share and reload.
In Full diff, the URL and sidebar follow the file under the toolbar. Scrolling
keeps line and comment links until you enter another file. File jumps add
history entries, so Back skips the files you only scrolled through.

Display preferences live in `~/.config/hunker/settings.json`.

## Update and remove

```bash
brew upgrade hunker && brew services restart hunker
```

```bash
brew services stop hunker && brew uninstall hunker
```

## Configuration

| Variable             | Default                          | Purpose                             |
| -------------------- | -------------------------------- | ----------------------------------- |
| `HUNKER_PORT`        | `5173`                           | Port Hunker listens on              |
| `HUNKER_REPOS_ROOT`  | `~/src`                          | Where Hunker looks for local clones |
| `HUNKER_CACHE_ROOT`  | `/tmp/hunker/repositories`       | Where Hunker puts clones it makes   |
| `HUNKER_CONFIG_FILE` | `~/.config/hunker/settings.json` | Settings file                       |

`hunker --help` lists them too. See
[`docs/local-git-backing.md`](docs/local-git-backing.md) for how local clones
back a review.

# Development

## Run locally

Requirements: Bun, Node.js 22+, Rust 1.97+, Git, and GitHub CLI. ast-grep and
FFF are native Rust dependencies.

```bash
bun install
bun run dev
```

Open [http://localhost:5173](http://localhost:5173). Set `HUNKER_PORT` to use a
different port. The browser and API are same-origin; there is no separate Vite
process.

Private GitHub repositories use credentials in this order:

1. `GITHUB_TOKEN`
2. `GH_TOKEN`
3. The active local `gh auth` session
4. Anonymous access for public repositories

The token never enters the browser. Run `gh auth login` if a private repository
is unavailable.

### Use your checkout as your Hunker

On macOS, run your working copy as the Hunker you use every day, in place of the
Homebrew release:

```bash
bun run install:local
```

It builds the release binary and the extension, installs the binary at
`~/.local/bin/hunker`, and runs it as a login agent on port 5173. Run it again
after a change. Load Chrome's unpacked extension from `extension/dist` once;
each run rebuilds it in place, so reload it in `chrome://extensions`. Stop the
Homebrew service first (`brew services stop sharno/tap/hunker`); the script
refuses to start while it runs. `bun run install:local --uninstall` removes the
agent and the binary.

## Project structure

- `elm/src/Main.elm` — `Browser.application`, route transition, and runtime
  effect interpretation boundary
- `elm/src/Hunker/Page/` — Home, Repository, Review, ReviewRequests, and
  Settings state machines
- `elm/src/Hunker/Domain/` — decoded API/domain ADTs
- `elm/src/Hunker/Effect.elm` — testable application-effect ADT
- `elm/src/Hunker/Diff.elm`, `FileTree.elm`, `SemanticMove.elm` — shared pure
  logic
- `elm/styles.css` — Tailwind v4 theme and semantic component layer
- `server/src/` — GitHub, local Git, semantic analysis, search, settings, API,
  and embedded frontend
- `tests/*.elm` — Elm unit and full-program tests
- `tests/browser.spec.ts` — thin browser-only boundary suite

## Commands

```bash
bun run dev               # one Rust process on localhost:5173
bun run build             # optimized embedded production binary
bun run install:local     # run this checkout as your login-agent Hunker
bun run elm:test          # Elm unit and program tests
bun run test              # Elm and Rust suites
bun run test:integration  # thin Playwright transport/history/layout suite
bun run format:check
bun run lint
bun run typecheck
```

## Release builds

Run `nix build` on Apple Silicon or Linux to build `result/bin/hunker`. On Apple
Silicon, `nix build .#intel` cross-compiles the Intel Mac binary.
`nix build .#extension` builds the unpacked Chrome extension. The usual Cargo
and Bun commands still work without Nix.

The flake caches Rust dependencies, the server library, Elm, CSS, and the
extension separately. The executable embeds the assets and version. Linux builds
use static musl binaries and retain the existing archive names for the updater.
When changing Elm dependencies, update the corresponding archive hashes in
`nix/elm-hashes.nix`.

Every push to `main` runs **Build**. It checks the code and prepares four
archives and the extension ZIP. GitHub Actions caches the Nix store by target.
To share build outputs through Cachix, set the repository variable
`CACHIX_CACHE` and secret `CACHIX_AUTH_TOKEN`.

## Releases

1. Bump Hunker's version in `server/Cargo.toml`, `Cargo.lock`,
   `extension/manifest.json`, and `package.json`. Push the commit to `main`.
2. Wait for **Build** to pass, then push a matching `vX.Y.Z` tag on that commit.
   An early tag waits for the build.
3. **Release** verifies the artifacts from that exact commit, publishes them on
   GitHub, and updates the
   [sharno/homebrew-tap](https://github.com/sharno/homebrew-tap) formula.

Run **Release** manually on `main` to verify the downloads and formula without
publishing. If the artifacts have expired, rerun **Build** for the same commit
first. [`docs/chrome-web-store.md`](docs/chrome-web-store.md) holds the store
listing.

Refresh the README screenshots with `bun scripts/readme-screenshots.ts` and the
extension icons with `bun scripts/extension-icons.ts`.
