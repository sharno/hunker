# Hunker agent guidance

## Product goals

- Minimize clicks for common review actions. Keep diff options visible and
  directly usable in the toolbar whenever space permits. Use a compact menu only
  on narrow screens. Offer keyboard shortcuts alongside the controls.
- Match GitHub's design and navigation while keeping frequent actions within
  easy reach. Test both desktop access and narrow layouts.

## Architecture

- The browser application is Elm 0.19.2 under `elm/src`; Rust/Axum owns the
  local API and serves the compiled Elm and Tailwind assets from the same
  process. Do not introduce a second frontend runtime or development server.
- Keep exactly one routed application state. Boot states own their pending
  `Route`; ready page constructors own their typed location. Do not cache the
  route beside the page model. Browser Back, Forward, cold loads, and pasted
  GitHub URLs must enter the same exhaustive route transition.
- Keep Elm domain state independent of `Browser.Navigation.Key` and `Cmd`.
  Updates return `Hunker.Effect.Effect`; the browser runtime and
  `elm-program-test` interpret that same ADT.
- Model async resources as
  `NotAsked | Loading identity | Failure identity error | Success identity value`.
  Put request identity inside the ADT and ignore responses that no longer match
  the active route.
- Every user-triggered async action must expose its in-flight state immediately,
  disable duplicate or draft-mutating controls until the matching response, and
  render persistent success or typed error feedback. A transport request with no
  visible state transition is a UI bug.
- Each draft owns its in-flight state (a reply draft per thread, one inline
  composer per file, one review summary). A sending draft refuses edits and
  resubmission, and a transition that cannot start returns `Nothing` instead of
  silently replacing the request in flight.
- A refresh keeps the ready review on screen until the replacement arrives; a
  failed operation on a known checkout keeps its snapshot and reports the failed
  operation. Background polls settle silently.
- Decode external JSON directly into domain types in `Hunker.Domain.*`. Do not
  pass `Decode.Value`, unchecked flags, or parallel sentinel fields beyond the
  boundary.
- Organize stateful screens under `Hunker.Page.*`, transport in `Hunker.Api`,
  domain ADTs/decoders in `Hunker.Domain.*`, and shared pure rendering logic in
  focused modules such as `Hunker.Diff`, `Hunker.FileTree`, and
  `Hunker.SemanticMove`.
- Prefer ADTs and exhaustive pattern matching. If two fields can disagree,
  replace them with one type that makes the invalid combination unrepresentable.
- A ready review owns one opaque ordered file index. Do not keep parallel file
  lists, prepared-patch dictionaries, or sentinel copies in the page model.
- Review analysis owns the prepared `FileIndex` it decorates. Disabled,
  in-flight, failed, and complete analysis states each carry the corresponding
  index so a snapshot and its word ranges cannot update independently.
- Carry repository and immutable OID together in one opaque revision identity
  for Elm file and search requests. Do not pass positional repository/OID string
  pairs through feature state. Repository, OID, and branch identities are the
  opaque types in `Hunker.Domain.Git`; `Hunker.Api` takes them and builds
  queries with `Url.Builder`.
- Route locations are tagged unions: each repository tab and each review subject
  carries only the fields it can use. Only `PullRequest` subjects have commit
  views, and only a pull-request review owns `Collaboration`.
- A ready review also owns one immutable `Hunker.Review.Session.Id`. Full-file,
  collaboration, and analysis requests must carry that identity through their
  opaque feature modules so a response started on one PR cannot mutate another.
- Main exclusively owns settings and serializes/coalesces persistence. Pages
  return `Hunker.Domain.Settings.Change` values from `update`; `Settings.apply`
  is the only interpreter. Pages never issue `/api/settings` requests or keep a
  settings copy: the Settings page holds pending changes and applies them over
  the live settings at view and submit time.
- Settings switches are closed types (`Whitespace`, `Feature`, `Visibility`) in
  Elm; the boolean wire format is decoded once in `Hunker.Domain.Settings`.
  Selects and toggles render from the `Select`/`Toggle` tables there, so a view
  never parses an option string with a fallback.
- Keep settings persistence in the opaque `Hunker.Settings.Sync` state machine.
  Revision, sent settings, latest desired settings, config path, and save error
  belong to one ADT; do not reintroduce parallel synchronization fields in
  `Main`.
- Decode non-2xx JSON bodies into `Hunker.ApiError` inside `Hunker.Effect` and
  preserve that typed error through page state. Do not replace a server message
  with a status-only string or flatten errors before rendering.
- A repository page owns exactly one active `RepositoryView`. Route changes and
  clone completion reconstruct that view with named request identities so late
  file, search, commit, or pull responses cannot populate a different tab.
- Each `RepositoryView` constructor owns its route-specific location together
  with its state. Derive the canonical `RepositoryLocation` from that ADT; do
  not store a parallel page location or tab discriminator.
- Keep repository file/search, pull-list, and source-control transitions in
  `Hunker.Repository.*`; the page coordinates effects and routing instead of
  rebuilding those state machines as one flat record.
- Model local repository availability independently from the active repository
  view. Only `LocalMissing` owns clone state and only `LocalReady` owns an
  immutable OID-keyed file/source-control snapshot; GitHub-backed pull-request
  lists remain usable in every local availability state. Do not represent a
  failed lookup as a cloneable missing repository.

## Elm UI and tests

- Format every Elm source and test with `elm-format`.
- Test state-machine and view branches through `avh4/elm-program-test`, mapping
  the real `Hunker.Effect.Effect` into simulated effects. Do not create a second
  test-only update function. Request bodies are `Effect.Body` values and
  responses go through `Effect.responseToMessage`, so tests exercise the same
  payloads and error decoding as the browser.
- To test late responses after revisiting a URL, use
  `ProgramTest.simulateHttpResponseAdvanced`. Pending requests to the same
  method and URL are numbered newest first, starting at 1.
- Elm evaluates eagerly: never use `Debug.todo` as a `withDefault` fallback,
  even in tests. Fail the test with `Expect.fail` instead.
- Keep Playwright deliberately thin: history/deep-route fallback, real Fetch
  transport, CSS/layout/sticky behavior, and browser-specific interactions. Pure
  route, diff, tree, and state behavior belongs in Elm tests.
- Keep Playwright on its dedicated `HUNKER_TEST_PORT`; never stop, replace, or
  reuse the developer's terminal-managed server. Reusing it can also exercise
  stale embedded Elm/CSS after a rebuild and produce misleading failures.
- `tests/server.spec.ts` drives the real server (`HUNKER_E2E_PORT`) over a
  fixture checkout with a local bare `origin` built by `tests/e2e/fixture.ts`,
  so catalog, tree, search, fetch, pull, and branch flows run end to end without
  the network. Grow that fixture rather than mocking the server there.
- URLs encode location (repository, tab, PR, commit, file, line range or
  comment), never display preferences. Save review preferences through
  `/api/settings`.
- A canonical URL change does not move the browser viewport. When a location
  selects an already-rendered full-diff file or semantic target, issue an
  explicit scroll effect after the route transition and account for sticky
  navigation. Cover the final panel position with a real-browser test.
- Repository trees start collapsed; review trees start expanded. Selecting a
  nested file reveals its ancestors. Marking a review file reviewed also
  collapses it and selects the next unreviewed file.
- Keyboard shortcuts come from the one binding table in `Hunker.Keyboard`; the
  dispatcher and the `?` dialog both read it. Keys act only outside text fields
  and without Cmd, Ctrl, or Alt. Main owns the `g` chord and the dialog; pages
  run a command through the same messages their controls send, so a shortcut
  never has its own transition. Right/Left and `n`/`p` step from a hunk cursor
  that counts only while its file is selected; it never follows scrolling.
- Comment fields submit on Cmd/Ctrl+Enter through `Keyboard.onSubmitShortcut`.
- Always match GitHub's design. For UI changes, compare the corresponding GitHub
  view in the browser and match its layout, spacing, typography, and control
  states. Share styles across surfaces that show the same content.
- Use GitHub's Primer tokens (light chrome, 6px boxes, `#d1d9e0` borders, green
  primary buttons). Icons are Octicons through `Hunker.View.Icon`, drawn as CSS
  masks so large trees add no SVG nodes; do not use text glyphs as icons. The
  review tree merges single-child folders (`FileTree.compact`), and repository
  views switch through the underline tabs under the app bar.
- Diff rows follow GitHub's metrics and colors: 12px monospace on a 20px line,
  no row padding or borders, 28px hunk headers. Badges in a row must fit inside
  20px; only wrapped code makes a row taller. A browser test pins the heights.
- A review orders files by `FileRole.Group` (code, config, tests, docs,
  generated and lockfiles); the sidebar groups and the panel order come from one
  list. Folder collapse keys are scoped by group.
- A file panel's default visibility comes from its role through
  `Settings.roleVisibility` and reaches the lazy panel as one `Visibility`
  argument. `DiffView` stores only user overrides (`Automatic | Forced`, and a
  hunk-id dictionary), so an untouched file keeps the shared empty state.
  Selecting a file opens it. Nothing is marked reviewed automatically, and
  review progress counts collapsed-by-role files apart from the rest.
- Only hunks tagged as tests, imports, formatting or exact moves start
  collapsed. Keep files and hunks with unresolved discussions expanded by
  default, and honor explicit reviewer overrides. Code notes carry navigation
  targets and stay expanded. Both sides key hunks by their header starts through
  `Hunker.Diff.hunkId`.
- Use a shrinkable `minmax(0, 1fr)` code track, `min-width: 0`,
  `white-space: break-spaces`, and `overflow-wrap: anywhere` for diff code.
  Verify split columns with a real-browser layout test.
- Pin all review submissions to the reviewed head and reject stale submissions.
  GitHub activity and viewed-file progress are viewer-specific. Keep them out of
  immutable diff snapshots. Semantic reference and repeated-edit hints must
  never hide a change.
- Bind GitHub inline comments to the loaded head OID, path, side, and a real
  patch line. Full-file synthetic context is not a valid GitHub anchor.
- `Hunker.Review.Landing` owns a pull request's merge status and the one landing
  action in flight. Landing takes a confirming click, and every action that
  lands is pinned to the session's head OID. Status checks are numbered: a
  landing response carries the newest status and retires older checks.
- `Effect.ScrollIntoView` stops aligning once the page is no longer where it
  left it, so a newer jump or the reader's own scroll wins. Two jumps in flight
  must never pull the page back and forth.
- `Hunker.Review.ReviewerRequests` owns the reviewer picker and the one request
  change in flight. Searches are numbered and sent after a typing pause; a
  change answers with the pull status, which `Landing.replaceStatus` shows.
  Requests take users and `org/team` slugs only; app reviewers are listed
  without actions.
- Render GitHub Markdown with sanitization enabled. Resolved threads are tagged
  and collapsed by default. Clicking anywhere on a thread header toggles it,
  through the one toggle button's stretched hit area; the header's links and
  resolve button sit above it. Mermaid diagrams (`pre lang="mermaid"`) load
  `/assets/mermaid.js` on first use and render as `<img>` SVG data URLs.
- The app-bar GitHub link opens the current screen's tab only, never the
  selected file, line range or comment.
- The Conversation timeline lists events newest first, below the description, as
  GitHub's new pull request view does. Reverse GitHub's timeline order rather
  than sorting by date.
- The Conversation tab shows each review's inline threads under the review that
  opened them (matched by `reviewId`, through `Collaboration.reviewThreads`),
  with the same reply and resolve controls as the diff. A review that only
  replied to threads opened elsewhere is hidden.
- Cross-file move annotations use one stable identity with distinct source and
  destination anchors; color and navigation derive from that identity.
- Tailwind v4 is CSS-first in `elm/styles.css`. Keep semantic class names for
  stable state selectors, and validate the stylesheet through the Rust build.
- Prepare immutable hunks when a diff loads and index inline ranges by side and
  line before rendering. Never parse patches or linearly scan all word-diff rows
  inside a per-line view function.
- Index syntax highlights and fold coverage by line while decoding the typed
  source presentation. Per-line rendering must not scan a file-wide annotation
  list.
- Preserve native browser Find on large diffs. Use bounded DOM chunks with
  `content-visibility: auto` to defer layout and paint while keeping every line
  searchable; do not window diff text out of the DOM.
- Size sticky viewport scroll regions from their actual visible top rather than
  a static toolbar offset. Dynamic headers make the available height change as
  the page scrolls; update a CSS variable without routing scroll events through
  Elm state.
- A route to another screen (page, tab, or diff) starts at the top of the page;
  selecting a file within one screen keeps the viewport. `Route.sameScreen`
  decides, and Main issues the reset.
- Repository file locations carry an optional line (GitHub's `#L42`). Search
  hits open at their line, and the page scrolls to it once it renders.
- Show instants with `Hunker.View.Time`. Its `<hunker-time>` element
  (`elm/time.js`) formats in the viewer's zone and refreshes itself, so Elm
  holds no clock and views keep their lazy identity.
- Show review-wide progress inside the sticky review toolbar so finishing it
  never shifts the diff; failures stay as an alert below it.
- `Browser.application` replaces its mount node. Browser-owned observers that
  must survive Elm initialization attach to a stable ancestor such as
  `document.body`, not the detached node passed to `Elm.Main.init`.
- Key and lazy-render full-diff file panels by path. Each panel receives only
  stable file-scoped analysis, UI, and collaboration values; never pass a
  review-wide model through every panel, because an unrelated draft or collapse
  transition would reconcile the entire diff. Per-file state is sparse and its
  accessor returns one shared empty value for untouched files, so `Html.Lazy`
  sees the same reference.
- Recursion over lines must be a fold or tail call; 10k-line files exceed the
  JavaScript stack otherwise.
- Do not pass the complete settings record into a lazy file panel. Translate
  only rendering-relevant preferences into small closed ADTs, and put purely
  visual switches on an ancestor CSS class, so unrelated global settings retain
  every panel's lazy identity.
- Index semantic moves once by path, endpoint, and covered line while accepting
  an analysis snapshot. Per-line rendering must never scan review-wide move
  results.
- Derive syntax spans and AST fold regions from the Rust revision's retained
  Tree-sitter forest. Elm renders the typed character ranges and owns only the
  collapsed fold identities; do not parse source syntax in the browser.
- Compose syntax highlighting and inline word changes as independent overlays on
  one segmented source line. Enabling one must never discard the other.
- Exercise a 100+ file, 10k+ changed-line fixture before shipping review data
  pipeline changes. One route must issue one analysis request and apply one
  model update for one immutable snapshot.
- Put feature rendering in generic view modules that receive decoded data and
  typed callbacks. View modules must not import a page model or message type;
  pages remain the owners of transitions, routes, and effects.
- Never silently remove review controls at narrower breakpoints. Keep one DOM
  instance of the controls and move it into a dismissible compact menu so every
  setting remains reachable and has one state owner.
- Never hide the only route switcher at a narrow breakpoint. Repository tabs and
  global Settings must remain reachable on mobile, and their open states must be
  included in horizontal-overflow browser tests.
- When conditional rendering replaces the focused control, explicitly focus its
  replacement after the render (for example, hide-top-bar to show-top-bar).
  Cover both directions with a real-browser focus assertion.
- Render review-wide asynchronous progress and failures once near the review
  toolbar. File panels render only meaningful file-specific results; never
  repeat one global loading state or unsupported-language notice per file.
- Exercise narrow layouts with unbreakable commit OIDs and with transient menus
  open. Assert document `scrollWidth` stays within the viewport; checking only
  the closed steady state misses popup and focus-control overflow.

## Rust server

- Keep the backend in `server/`, using typed Serde request/response structs and
  `AppError` at boundaries. Do not recover types with ad hoc JSON probing.
- Decode repository slugs, branch names, clone destinations, search modes,
  analysis options, and pull-request numbers into closed enums or newtypes at
  the HTTP/URL boundary. Do not reinterpret their strings inside services.
  GitHub URLs decode into `GitHubTarget` or `PullTarget` in the extractor, so
  collaboration handlers never check for a pull request at runtime; user text is
  `NonEmptyText`, review submissions are `ReviewSubmission`.
- `AppError` carries only an `ErrorCode`; the HTTP status and retry hint derive
  from it. Unknown `/api/*` paths answer a typed 404, and only requests
  addressed to localhost are served.
- Run Git through `command::Git`, which decodes Git's documented exit codes
  (exit 1 means "no answer") instead of matching English stderr. Stream
  `cat-file --batch` input and output concurrently.
- Opening a repository reads local Git only (`RemoteNotChecked`); the browser
  then fetches `origin` in the background through `POST /api/repository/fetch`.
  Never put a network round trip in front of the file tree.
- Return named Serde response structs and tagged enums from every Axum handler;
  never use `serde_json::Value` or `json!` as an application API contract.
- Keep `Hunker.Generated.ContractFixtures` generated by Rust domain values via
  `bun run contracts:write`. Elm decoder tests must consume those fixtures, and
  `contracts:check` must run before tests so Rust/Elm wire-format drift fails
  locally and in CI. Add a fixture to the `FIXTURES` table in
  `server/src/contracts.rs` for every new response type or variant.
- Group Axum transport handlers by feature under `server/src/api`. Keep local
  object reads and checkout mutations in separate `local` modules; mutation
  commands surface Git refusal as conflicts and never participate in review
  rendering.
- `server/build.rs` compiles optimized Elm and Tailwind into `OUT_DIR`;
  `server/src/frontend.rs` embeds them. `bun install` is a prerequisite for a
  Cargo build. The Nix release build has no `node_modules`: every npm file
  `frontend.rs` embeds must also be fetched in `nix/frontend.nix` and linked in
  `nix/server.nix`. Run `nix build .#default` before tagging.
- Read Git diffs, commits, and files from immutable OIDs. Worktree branch
  mutations are explicit repository actions; never switch a checkout merely to
  render a review.
- Review revisions use the merge base as `baseOid` (from GitHub's compare
  `merge_base_commit`), so local two-dot diffs and file pairs match GitHub's
  three-dot diff.
- Key analysis snapshots by repository, base OID, head OID, and options. Load
  local blobs with one `git cat-file --batch` process and reuse the resulting
  file pairs for word diff, AST analysis, and whole-review move detection. Do
  not introduce per-file analysis endpoint fan-out.
- Revision snapshots cache only immutable material. Whether a local clone backs
  a revision is resolved per request (`Local::materialize`), so a clone made
  after the first load is used immediately.
- Blob sides are `Contents::Text | NotText`. A binary or non-UTF-8 file is
  skipped by analysis with a reason and never fails the whole review.
- Every `FileChange` carries a closed `FileRole`, decided once in
  `revision::load`: `.gitattributes` linguist attributes first (evaluated by
  `git check-attr`, at the head tree locally or on the fetched root file for
  GitHub backing), then a generated-file header the patch shows, then the
  `RULES` path table in `file_role.rs`. An explicitly unset linguist attribute
  disables the matching rule. Add path conventions to the table, not to code.
- Landing runs through GitHub GraphQL in `github/landing.rs`, whose refusals
  keep GitHub's reason. Rust decides `Landing` from readiness, the merge-queue
  rule, and auto-merge with one pure table; Elm renders it and never re-derives
  mergeability. A stack is open same-repository pull requests chained by branch
  (each base is the previous head), walked per status read.
- Tests, imports, formatting and exact moves each have an independent folding
  switch. Semantic analysis controls function navigation and dependency changes.
  Edited moves keep both hunks open. Test and import regions come from the
  retained Tree-sitter forest (`hunks::Regions`), moved hunks only from exact
  moves, and dependency changes from both file-pair sides through the
  `lockfile.rs` format table. Generated, lockfile, and vendored files take no
  part in move detection.
- Review comments carry a `CommentAnchor` (`Current`, `Outdated`, `File`); only
  `Current` threads render on a diff line.
- Instants are `Timestamp`, parsed from RFC 3339 at the Git or GitHub boundary
  and sent as Unix milliseconds.
- Inline word changes are located in each side's own text: Git's porcelain `~`
  marks only the printed side's newlines. Only a line that also keeps unchanged
  words gets marks.
- Keep revision preparation and option-dependent analysis as separate immutable
  caches. The revision cache owns the Rust-parsed file changes and lazily loaded
  file pairs; all analysis-option snapshots reuse it. Prepare each syntax tree
  once per revision and use the same forest for per-file semantics and moves.
- Keep patch presentation proportional to the diff: return highlights only for
  visible patch lines and reserve full syntax spans and fold regions for the
  explicit full-file response.
- Rust is the sole Git diff parser. `/api/diff` returns a typed review document;
  Elm must never reinterpret raw Git patch boundaries into file changes.
- Fall back from local Git to GitHub only on `Ok(None)`. A local `Err` is a real
  backing failure and must remain visible instead of silently changing sources.
- Parse Git diff boundaries only at line-start `diff --git` headers and infer
  status/rename metadata only before the first hunk. Changed source can itself
  contain diff headers and mode strings.
- Let Git decide whether checkout mutations are safe. Serialize them per
  repository, use `git switch` and fast-forward-only pulls, surface refusal, and
  refresh cached reads only after success.
- Keep independent repository data sources independent. GitHub-backed PR lists
  must not be blocked by a missing local clone.
- Decode structured subprocess output into Rust domain constructors at the
  command boundary and normalize paths before they enter application state.
- Retain one watched FFF picker per repository. Recreating it per query turns
  fuzzy search back into indexing work.
- Repository search reads the tree at the requested OID: `git grep` for content
  and `ls-tree` for names. FFF only ranks names, and its working-copy results
  are restricted to paths in that tree.
- Shallow clones expand refs/history only when a selected branch or immutable
  object requires it.
- Keep local Git responsibilities in feature modules: `catalog` discovers and
  reads repositories, `search` owns literal/regex/FFF indexing, `review_backing`
  owns immutable revision materialization, and `source_control` owns checkout
  inspection. Shared `local.rs` contains state and public result types only.
- Keep GitHub responsibilities split the same way: `transport` owns credentials
  and HTTP errors, `review_source` loads immutable review material, `reviews`
  owns collaboration mutations, and `repository` owns repository queries. Every
  outbound body is a typed `Serialize` payload; never pass a `serde_json::Value`
  through the client.

## Tooling

- Use Bun for JavaScript tool dependencies, Elm tooling, and scripts.
- TypeScript remains only at browser-test/tooling boundaries; keep TypeScript 7,
  strict types, Oxlint type-aware checks, and Oxfmt. Do not add Prettier.
- Do not add lint-disable or suppression comments to hide first-party design or
  type problems.
- Hunker ships as one `hunker` binary with every asset embedded. Runtime
  dependencies stay limited to `git` (and optionally `gh`).
- Finish every change by committing it to main, cutting a release, and running
  `bun run install:local`. Check the changes since the latest release and
  include a short summary for users in the release notes.
- Bump the version in `server/Cargo.toml`, `extension/manifest.json`, and
  `package.json`, update Hunker's entry in `Cargo.lock`, run the checks below,
  and push the release commit and matching `vX.Y.Z` tag. Verify that the GitHub
  release contains all four binaries and the extension ZIP and that the Homebrew
  formula points to the new archives with matching checksums. The release
  workflow's target matrix and the target table in `scripts/homebrew-formula.ts`
  must list the same platforms.
- The Chrome extension (`extension/`) redirects GitHub links with
  `declarativeNetRequest` rules generated from one route table in
  `extension/src/model.ts`. List only GitHub paths `Hunker.Route` parses. Rule
  regexes are RE2 under a 2 KB compiled limit, so avoid counted repetition such
  as `{7,40}`. The background worker owns storage, probing, and rules, and
  installs rules only while `/api/about` identifies Hunker. Navigations started
  from Hunker or github.com are excluded. `tests/extension.spec.ts` loads the
  built extension in Chromium.
- `bun run install:local` (`scripts/install-local.ts`) runs the checkout as the
  developer's own Hunker: a launchd agent (`dev.hunker.local`) serving
  `~/.local/bin/hunker`, with Chrome loading `extension/dist`. It refuses to
  start while the Homebrew service (`sh.brew.hunker`) holds the port.
- Before pushing, run `bun run format:check`, `bun run lint`,
  `bun run typecheck`, `bun run test`, `bun run build`, and
  `bun run test:integration`.
