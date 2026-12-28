import { createHash } from "node:crypto";
import {
  expect,
  test,
  type Locator,
  type Page,
  type Route,
} from "@playwright/test";

// Mock payloads follow the Rust wire contract in server/src/types.rs and the
// Elm decoders in elm/src/Hunker/Domain.
const diffAnchor = (path: string) =>
  "diff-" + createHash("sha256").update(path).digest("hex");
type FileChange = {
  diffAnchor: string;
  path: string;
  status: "modified" | "added" | "deleted";
  additions: number;
  deletions: number;
  patch: string;
  role:
    | "source"
    | "config"
    | "test"
    | "fixture"
    | "snapshot"
    | "lockfile"
    | "generated"
    | "vendored"
    | "docs";
};

type ReviewDocument = {
  title: string;
  descriptionHtml: string | null;
  author: string;
  base: string;
  head: string;
  files: FileChange[];
  revision: { baseOid: string; headOid: string; headRef: string };
  source: { _tag: "GitHub" } | { _tag: "Local"; path: string };
};

type HighlightSpan = {
  line: number;
  startCharacter: number;
  endCharacter: number;
  kind: string;
};

type FoldRegion = {
  id: string;
  kind: string;
  label: string;
  startLine: number;
  endLine: number;
};

// The sticky app bar is `h-16` in elm/styles.css.
const APP_BAR_HEIGHT = "64px";
// Allow one CSS pixel of sub-pixel rounding in layout assertions.
const LAYOUT_TOLERANCE = 1;

const settings = {
  repositoriesRoot: "/Users/example/src",
  cacheRoot: "/tmp/hunker/repositories",
  reviewScope: "file",
  viewMode: "split",
  ignoreWhitespace: true,
  semantic: true,
  collapseTestHunks: true,
  collapseImportHunks: true,
  collapseFormatting: true,
  collapseMoves: true,
  inlineDiffMode: "token",
  highlightModel: null,
  syntaxHighlighting: true,
  diffColors: true,
  collapsedRoles: [
    "test",
    "fixture",
    "snapshot",
    "lockfile",
    "generated",
    "vendored",
  ],
  sidebarCollapsed: false,
  showGitHubReviews: true,
  topBarCollapsed: false,
};

const settingsDocument = {
  settings,
  configPath: "/tmp/hunker/settings.json",
};

const reviewUrl = "https://github.com/example/hunker/pull/42";
const headOid = "2222222222222222222222222222222222222222";
const longLine = `export const description = "${"long review text ".repeat(18)}";`;
const reviewResponse = {
  title: "Improve the greeting",
  descriptionHtml: "<h2>Summary</h2><p>Greet the <strong>reader</strong>.</p>",
  author: "agent",
  base: "main",
  head: "feature/greeting",
  files: [
    {
      path: "src/long.ts",
      diffAnchor: diffAnchor("src/long.ts"),
      status: "modified",
      role: "source",
      additions: 1,
      deletions: 1,
      patch: `@@ -1 +1 @@\n-${longLine}\n+export const description = "short review text";`,
    },
    {
      path: "src/other.ts",
      diffAnchor: diffAnchor("src/other.ts"),
      status: "modified",
      role: "source",
      additions: 1,
      deletions: 1,
      patch:
        "@@ -1 +1 @@\n-export const other = false;\n+export const other = true;",
    },
  ],
  revision: {
    baseOid: "1111111111111111111111111111111111111111",
    headOid,
    headRef: "feature/greeting",
  },
  source: { _tag: "GitHub" },
} satisfies ReviewDocument;

function fulfillJson(route: Route, json: unknown, status = 200) {
  return route.fulfill({ status, contentType: "application/json", json });
}

function deferred() {
  return Promise.withResolvers<void>();
}

async function expectNoHorizontalOverflow(page: Page) {
  await expect
    .poll(() =>
      page.evaluate(
        () => document.documentElement.scrollWidth - window.innerWidth,
      ),
    )
    .toBeLessThanOrEqual(LAYOUT_TOLERANCE);
}

function savedSettings(payload: unknown): unknown {
  return typeof payload === "object" &&
    payload !== null &&
    "settings" in payload
    ? payload.settings
    : settings;
}

test.beforeEach(async ({ page }) => {
  await page.route("**/api/updates*", (route) =>
    fulfillJson(route, { status: "current", current: "1.0.0" }),
  );
  // A live status response for the fixture PR can shift the diff mid-drag.
  await page.route("**/api/pull/status?**", (route) =>
    fulfillJson(route, {
      merge: {
        _tag: "Open",
        readiness: { _tag: "Ready" },
        landing: { _tag: "Merge", methods: ["SQUASH"] },
      },
      access: "Write",
      reviewers: [],
      approval: { _tag: "Allowed" },
      stack: { trunk: "main", pulls: [] },
    }),
  );
  await page.route("**/api/activity?**", (route) =>
    fulfillJson(route, {
      headOid,
      lastReview: null,
      files: [],
      events: [],
      checks: [],
    }),
  );
  await page.route("**/api/reviews/viewed", (route) =>
    fulfillJson(route, { viewed: true }),
  );
  await page.route("**/api/settings", (route) =>
    fulfillJson(
      route,
      route.request().method() === "PUT"
        ? {
            settings: savedSettings(route.request().postDataJSON()),
            configPath: settingsDocument.configPath,
          }
        : settingsDocument,
    ),
  );
});

test("serves Elm on history routes and keeps browser Back and Forward canonical", async ({
  page,
  request,
}) => {
  const response = await request.get("/example/hunker/commits");
  expect(response.status()).toBe(200);
  expect(await response.text()).toContain("Elm.Main.init");

  await page.route("**/api/repositories", (route) =>
    fulfillJson(route, {
      configuredRoot: "/Users/example/src",
      temporaryRoot: "/tmp/hunker/repositories",
      repositories: [
        {
          owner: "example",
          name: "hunker",
          path: "/Users/example/src/hunker",
          source: "configured",
        },
        {
          owner: "effect-ts",
          name: "effect",
          path: "/tmp/hunker/repositories/effect-ts/effect",
          source: "temporary",
        },
      ],
    }),
  );
  await mockRepository(page);

  await page.goto("/");
  await expect(
    page.getByRole("heading", { name: "Repositories", exact: true }),
  ).toBeVisible();
  await expect(page.locator(".app-bar")).toHaveCSS("position", "sticky");
  await page.getByLabel("Filter repositories").fill("effect");
  await expect(page.getByText("example/hunker", { exact: true })).toHaveCount(
    0,
  );
  await page.getByText("effect-ts/effect", { exact: true }).click();
  await expect(page).toHaveURL("/effect-ts/effect/tree/main");
  await page.goBack();
  await expect(page).toHaveURL("/");
  await page.goForward();
  await expect(page).toHaveURL("/effect-ts/effect/tree/main");
});

test("dismisses URL warnings without losing the draft or blocking the next attempt", async ({
  page,
}) => {
  await mockRepository(page);
  await page.goto("/settings");
  const input = page.getByRole("textbox", { name: "GitHub URL" });
  const warning = page.locator(".github-location-error");
  const reject = async (draft: string) => {
    await input.fill(draft);
    await input.press("Enter");
    await expect(warning).toBeVisible();
    await expect(input).toHaveAttribute("aria-invalid", "true");
  };
  await reject("bad URL");
  await input.press("Escape");
  await expect(warning).toHaveCount(0);
  await expect(input).toHaveValue("bad URL");
  await expect(input).toHaveAttribute("aria-invalid", "false");
  await reject("https://github.com/settings");
  await page.getByRole("button", { name: "Dismiss URL error" }).click();
  await expect(warning).toHaveCount(0);
  await reject("https://example.org/user/repo");
  await page.locator(".app-bar").click({ position: { x: 2, y: 2 } });
  await expect(warning).toHaveCount(0);
  await reject("bad again");
  await input.fill("https://github.com/effect-ts/effect");
  await expect(warning).toHaveCount(0);
  await page.getByRole("button", { name: "Open", exact: true }).click();
  await expect(page).toHaveURL("/effect-ts/effect/tree/main");
});

test("renders a nested repository tree and a deep-linked local file without header overflow", async ({
  page,
}) => {
  await mockRepository(page);
  await page.goto("/example/hunker/blob/HEAD/src/nested/greet.ts");

  await expect(page.getByRole("button", { name: /src/ })).toBeVisible();
  await expect(page.getByRole("button", { name: /nested/ })).toBeVisible();
  await expect(page.locator(".repository-file-view")).toContainText(
    "export function greeting() {",
  );
  await expect(
    page.locator(".repository-file-view .syntax-keyword").first(),
  ).toHaveText("export");
  await expect(page.locator(".repository-file-view .source-line")).toHaveCount(
    5,
  );
  await page.getByTitle("Collapse greeting").click();
  await expect(page.locator(".repository-file-view .source-line")).toHaveCount(
    2,
  );
  await expect(page.locator(".source-fold-summary")).toHaveText(" … 3 lines");
  await page.getByTitle("Expand greeting").click();
  await expect(page.locator(".repository-file-view .source-line")).toHaveCount(
    5,
  );
  const layout = await page.locator(".app-bar").evaluate((bar) => ({
    clientWidth: bar.clientWidth,
    scrollWidth: bar.scrollWidth,
  }));
  expect(layout.scrollWidth).toBeLessThanOrEqual(
    layout.clientWidth + LAYOUT_TOLERANCE,
  );

  const sourceLineLayout = await page
    .locator(".source-line")
    .first()
    .evaluate((row) => {
      const number = row.querySelector<HTMLElement>(".line-number");
      const code = row.querySelector<HTMLElement>(".line-code");
      if (!number || !code)
        throw new Error("Expected a source gutter and code cell");
      const rowRect = row.getBoundingClientRect();
      const numberRect = number.getBoundingClientRect();
      const codeRect = code.getBoundingClientRect();
      return {
        display: getComputedStyle(row).display,
        rowHeight: rowRect.height,
        numberTop: numberRect.top,
        numberRight: numberRect.right,
        codeTop: codeRect.top,
        codeLeft: codeRect.left,
      };
    });
  expect(sourceLineLayout.display).toBe("grid");
  expect(
    Math.abs(sourceLineLayout.numberTop - sourceLineLayout.codeTop),
  ).toBeLessThan(1);
  expect(sourceLineLayout.codeLeft).toBeGreaterThanOrEqual(
    sourceLineLayout.numberRight - 1,
  );
  expect(sourceLineLayout.rowHeight).toBeLessThan(32);
});

test("keeps repository commit rows compact and aligned", async ({ page }) => {
  await mockRepository(page);
  await page.goto("/example/hunker/commits/main");

  const rows = page.locator(".repository-commit-row");
  await expect(rows).toHaveCount(2);
  await expect(
    page.getByRole("heading", { name: "Commits on main" }),
  ).toBeVisible();
  const layout = await rows.first().evaluate((row) => {
    const avatar = row.querySelector<HTMLElement>(".commit-avatar");
    const copy = row.querySelector<HTMLElement>(".commit-copy");
    const action = row.querySelector<HTMLElement>(".commit-action");
    if (!avatar || !copy || !action)
      throw new Error("Expected all repository commit cells");
    const rowRect = row.getBoundingClientRect();
    const avatarRect = avatar.getBoundingClientRect();
    const copyRect = copy.getBoundingClientRect();
    const actionRect = action.getBoundingClientRect();
    return {
      height: rowRect.height,
      avatarCenter: avatarRect.top + avatarRect.height / 2,
      copyCenter: copyRect.top + copyRect.height / 2,
      actionCenter: actionRect.top + actionRect.height / 2,
    };
  });
  expect(layout.height).toBeLessThan(72);
  expect(Math.abs(layout.avatarCenter - layout.copyCenter)).toBeLessThan(2);
  expect(Math.abs(layout.actionCenter - layout.copyCenter)).toBeLessThan(2);
});

async function openLongReview(page: Page) {
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);
  await page.goto("/example/hunker/pull/42/files/src/long.ts");
  await expect(
    page.getByRole("heading", { name: "Improve the greeting" }),
  ).toBeVisible();
}

test("renders sanitized PR Markdown and keeps the diff reachable on mobile", async ({
  page,
}) => {
  const descriptionHtml = [
    reviewResponse.descriptionHtml,
    "<markdown-accessiblity-table><table><thead><tr><th>Package</th><th>Change</th><th>Update</th><th>Package file</th></tr></thead><tbody><tr><td>Ready</td><td>v2</td><td>minor</td><td>components/example/values.yaml</td></tr></tbody></table></markdown-accessiblity-table>",
    "<pre><code>" + longLine + "</code></pre>",
    '<button id="raw-html">Raw HTML</button>',
    '<div class="markdown-alert markdown-alert-note"><p class="markdown-alert-title">Note</p><p>Release history truncated.</p></div>',
    '<ul><li class="task-list-item"><input type="checkbox" checked>Ready</li></ul>',
    "<!-- hidden marker -->",
    '<details onclick="bad()"><summary><a href="https://example.com">Versions</a></summary>',
    '<h3>Changes</h3><p><strong>Updated</strong></p><span class="app-bar" style="position:fixed">Safe</span>',
    '<a href="javascript:bad()">Untrusted</a>',
    "<pre><code>&lt;details&gt;literal&lt;/details&gt;</code></pre>",
    // The upstream PR body can be truncated before </details>.
  ].join("\n");
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, { ...reviewResponse, descriptionHtml }),
  );
  await mockReviewAnalysis(page);
  await page.setViewportSize({ width: 360, height: 740 });
  await page.goto("/example/hunker/pull/42/files/src/other.ts");
  const tab = page.getByRole("button", { name: "Conversation", exact: true });
  await tab.click();
  await expect(page).toHaveURL("/example/hunker/pull/42/conversation");
  await expect(tab).toBeFocused();
  await expect(tab).toHaveAttribute("aria-pressed", "true");
  const article = page.getByRole("article", {
    name: "Pull request description",
  });
  await expect(article.getByRole("heading", { name: "Summary" })).toBeVisible();
  await expect(article.locator(".github-markdown > p strong")).toHaveText(
    "reader",
  );
  await expect(article.getByRole("cell", { name: "Ready" })).toBeVisible();
  const table = article.getByRole("table");
  await expect(table).toHaveCSS("overflow-wrap", "normal");
  expect(await table.evaluate((el) => el.scrollWidth > el.clientWidth)).toBe(
    true,
  );
  await expect(article.locator("pre code").first()).toContainText(longLine);
  await expect(article.locator(".markdown-alert-title")).toHaveText("Note");
  await expect(article).not.toContainText("hidden marker");
  await expect(article.getByRole("checkbox")).toBeChecked();
  await expect(article.getByRole("checkbox")).toBeDisabled();
  const details = article.locator("details");
  await expect(details.locator("summary a")).toHaveText("Versions");
  await expect(details.locator("strong")).toBeHidden();
  await details.locator("summary").click({ position: { x: 6, y: 8 } });
  await expect(details.locator("strong")).toBeVisible();
  await expect(details.locator("pre code")).toContainText(
    "<details>literal</details>",
  );
  await expect(
    article.locator('[onclick], .app-bar, [style], a[href^="javascript:"]'),
  ).toHaveCount(0);
  await expect(page.locator("#raw-html")).toHaveCount(0);
  await expectNoHorizontalOverflow(page);
  await page.reload();
  await expect(article).toBeVisible();
  await page.goBack();
  await expect(page).toHaveURL("/example/hunker/pull/42/files/src/other.ts");
  await expect(page.locator(".diff-panel")).toHaveCount(1);
  await expectNoHorizontalOverflow(page);
});

// GitHub sends diagrams as source for its own viewer to draw.
const mermaidSection = (source: string) =>
  '<section class="js-render-needs-enrichment" data-type="mermaid"><div class="js-render-enrichment-target"><div class="render-plaintext-hidden"><pre lang="mermaid" aria-label="Raw mermaid code">' +
  source +
  "</pre></div></div></section>";

test("draws Mermaid diagrams from PR Markdown and keeps broken ones as source", async ({
  page,
}) => {
  const descriptionHtml = [
    mermaidSection("flowchart TD\n  A[Upload] --&gt; B{Clean?}"),
    mermaidSection("not a diagram"),
  ].join("\n");
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, { ...reviewResponse, descriptionHtml }),
  );
  await mockReviewAnalysis(page);
  await page.setViewportSize({ width: 360, height: 740 });
  await page.goto("/example/hunker/pull/42/conversation");
  const diagrams = page
    .getByRole("article", { name: "Pull request description" })
    .locator(".markdown-mermaid");
  await expect(diagrams).toHaveCount(2);
  const image = diagrams.first().locator("img");
  await expect(image).toHaveAttribute("src", /^data:image\/svg\+xml/);
  await expect(image).toHaveJSProperty("complete", true);
  const [natural, shown] = await image.evaluate((el: HTMLImageElement) => [
    el.naturalWidth,
    el.clientWidth,
  ]);
  expect(natural).toBeGreaterThan(0);
  expect(shown).toBeGreaterThan(0);
  await expect(diagrams.last().locator("pre")).toHaveText("not a diagram");
  await expect(diagrams.last().locator("figcaption")).toContainText(
    "Unable to render the diagram",
  );
  await expectNoHorizontalOverflow(page);
});

test("Back restores a cached review while its replacement is in flight", async ({
  page,
}) => {
  await mockReviewAnalysis(page);
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await page.route("**/api/repositories", (route) =>
    fulfillJson(route, {
      configuredRoot: "/src",
      temporaryRoot: "/tmp",
      repositories: [],
    }),
  );
  await page.goto("/example/hunker/pull/42/files/src/long.ts");
  const heading = page.getByRole("heading", { name: "Improve the greeting" });
  await expect(heading).toBeVisible();
  await page.keyboard.press("g");
  await page.keyboard.press("h");
  await expect(page.getByLabel("Filter repositories")).toBeVisible();

  const gate = deferred();
  const requested = deferred();
  await page.route("**/api/diff?**", async (route) => {
    requested.resolve();
    await gate.promise;
    await fulfillJson(route, { ...reviewResponse, title: "Updated greeting" });
  });
  await page.goBack();
  await requested.promise;
  await expect(heading).toBeVisible();
  await expect(page.locator(".diff-panel")).toHaveCount(1);
  await expect(page.locator(".review-loading")).toHaveCount(0);
  gate.resolve();
  await expect(
    page.getByRole("heading", { name: "Updated greeting" }),
  ).toBeVisible();
  await expect(page).toHaveURL("/example/hunker/pull/42/files/src/long.ts");
});

test("shows loading on a cold review visit", async ({ page }) => {
  const reviewGate = deferred();
  await page.route("**/api/diff?**", async (route) => {
    await reviewGate.promise;
    await fulfillJson(route, reviewResponse);
  });
  await mockReviewAnalysis(page);

  await page.goto("/example/hunker/pull/42/files/src/long.ts");
  await expect(page.locator(".review-loading")).toContainText(
    "Loading the latest change",
  );
  await expect(page.locator(".diff-panel")).toHaveCount(0);
  reviewGate.resolve();
  await expect(
    page.getByRole("heading", { name: "Improve the greeting" }),
  ).toBeVisible();
});

test("modifier-click jumps to a definition and Back restores the source line", async ({
  page,
}) => {
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);
  const target = {
    path: "src/other.ts",
    line: 1,
    signature: "export const other = true;",
  };
  await page.route("**/api/definition?**", (route) => {
    const params = new URL(route.request().url()).searchParams;
    expect(params.get("path")).toBe("src/long.ts");
    expect(params.get("headOid")).toBe(headOid);
    expect(params.get("column")).toBe("13");
    return fulfillJson(
      route,
      params.get("side") === "Old"
        ? { _tag: "Candidates", name: "description", targets: [target] }
        : { _tag: "Jump", target },
    );
  });
  await page.goto("/example/hunker/pull/42/files/src/long.ts");
  const token = page.locator(".split-cell.right [data-identifier]").first();
  await token.click();
  await expect(page).toHaveURL(/long\.ts$/);
  await token.hover();
  await page.keyboard.down("ControlOrMeta");
  await expect(token).toHaveCSS("cursor", "pointer");
  await token.click();
  await page.keyboard.up("ControlOrMeta");
  await expect(page).toHaveURL(new RegExp(diffAnchor(target.path) + "R1$"));
  await page.goBack();
  await expect(page).toHaveURL(new RegExp(diffAnchor("src/long.ts") + "R1$"));
  await page
    .locator(".split-cell.left [data-identifier]")
    .first()
    .click({ modifiers: ["Meta"] });
  const choice = page.locator(".definition-choice");
  await expect(choice).toContainText(target.signature);
  await page.setViewportSize({ width: 360, height: 720 });
  await expectNoHorizontalOverflow(page);
  await choice.click();
  await expect(page).toHaveURL(new RegExp(diffAnchor(target.path) + "L1$"));
  await expect(choice).toHaveCount(0);
});

test("keeps syntax on inline changes when diff colors are off", async ({
  page,
}) => {
  await page.setViewportSize({ width: 1680, height: 900 });
  await openLongReview(page);
  const changedToken = page.locator(
    ".split-cell.right .syntax-keyword.inline-change",
  );
  await expect(changedToken).toHaveText("export");
  const additionCell = page.locator(".split-cell.right.addition").first();
  const coloredBackground = await additionCell.evaluate(
    (cell) => getComputedStyle(cell).backgroundColor,
  );
  expect(coloredBackground).not.toBe("rgba(0, 0, 0, 0)");

  await page.getByRole("checkbox", { name: "Diff colors" }).click();
  await expect
    .poll(() =>
      additionCell.evaluate((cell) => getComputedStyle(cell).backgroundColor),
    )
    .toBe("rgba(0, 0, 0, 0)");
  await expect(changedToken).toHaveCSS("background-color", "rgba(0, 0, 0, 0)");
  await expect(changedToken).toHaveCSS("box-shadow", "none");
  await expect(changedToken).toHaveClass(/syntax-keyword/);
});

test("hides and restores the top bar with focus and without touching file panels", async ({
  page,
}) => {
  await openLongReview(page);
  const toolbar = page.locator(".compact-review-toolbar");
  await page
    .locator(".diff-panel")
    .first()
    .evaluate((panel) => {
      document.documentElement.dataset.filePanelMutations = "0";
      new MutationObserver((mutations) => {
        const current = Number(
          document.documentElement.dataset.filePanelMutations ?? "0",
        );
        document.documentElement.dataset.filePanelMutations = String(
          current + mutations.length,
        );
      }).observe(panel, {
        attributes: true,
        characterData: true,
        childList: true,
        subtree: true,
      });
    });

  await page.getByRole("button", { name: "Hide top bar" }).click();
  await expect(page.locator(".app-bar")).toHaveCount(0);
  await expect(
    page.getByRole("button", { name: "Show top bar" }),
  ).toBeFocused();
  await expect(toolbar).toHaveCSS("top", "0px");
  expect(
    await page.evaluate(() =>
      Number(document.documentElement.dataset.filePanelMutations ?? "0"),
    ),
  ).toBe(0);

  await page.getByRole("button", { name: "Show top bar" }).click();
  await expect(page.locator(".app-bar")).toBeVisible();
  await expect(
    page.getByRole("button", { name: "Hide top bar" }),
  ).toBeFocused();
  await expect(toolbar).toHaveCSS("top", APP_BAR_HEIGHT);
});

test("sizes diff rows like GitHub: 20px per line and 28px hunk headers", async ({
  page,
}) => {
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);
  await page.goto("/example/hunker/pull/42/files/src/other.ts");
  await expect(page.locator(".split-row").first()).toBeVisible();
  const heights = await page.evaluate(() => ({
    rows: [...document.querySelectorAll(".split-row")].map(
      (row) => row.getBoundingClientRect().height,
    ),
    hunks: [...document.querySelectorAll(".hunk-header")].map(
      (header) => header.getBoundingClientRect().height,
    ),
  }));
  expect(new Set(heights.rows)).toEqual(new Set([20]));
  expect(new Set(heights.hunks)).toEqual(new Set([28]));
});

test("keeps a hunk header with many signal badges on one 28px line", async ({
  page,
}) => {
  await page.setViewportSize({ width: 900, height: 700 });
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  const added = (construct: string, count: number) => ({
    _tag: "Added",
    construct,
    count,
  });
  const signals = [
    { _tag: "SignatureChanged" },
    { _tag: "VisibilityChanged", from: "Public", to: "Private" },
    added("Unsafe", 1),
    added("Unwrap", 2),
  ];
  const disabled = { _tag: "Disabled" };
  await page.route("**/api/analysis?**", (route) =>
    fulfillJson(route, {
      files: reviewResponse.files.map(({ path }) => ({
        path,
        semantic: disabled,
        syntax: disabled,
        wordDiff: disabled,
        dependencies: disabled,
        hunks: {
          _tag: "Complete",
          value: [
            {
              oldStart: 1,
              newStart: 1,
              kind: { _tag: "Code" },
              functions: [
                {
                  label: "aVeryLongFunctionNameThatWouldWrapTheHeader",
                  side: "New",
                  line: 1,
                  signals,
                },
              ],
            },
          ],
        },
      })),
      navigation: { edits: [], symbols: [], references: {}, groups: [] },
      moves: [],
    }),
  );
  await mockReviewSupport(page);
  await page.goto("/example/hunker/pull/42/files/src/other.ts");
  const header = page.locator(".hunk-header").first();
  // Safety facts come first; the rest fold into one badge that names them.
  await expect(header.locator(".signal")).toHaveText([
    "unsafe +1",
    "unwrap +2",
    "+2",
  ]);
  await expect(header.locator(".signal-attention")).toHaveCount(2);
  await expect(header.locator(".signal-more")).toHaveAttribute(
    "title",
    /signature[\s\S]*public → private/,
  );
  const layout = await page.evaluate(() => ({
    hunks: [...document.querySelectorAll(".hunk-header")].map(
      (element) => element.getBoundingClientRect().height,
    ),
    badges: [...document.querySelectorAll(".signal")].map(
      (element) => element.getBoundingClientRect().height,
    ),
    overflow: document.documentElement.scrollWidth - window.innerWidth,
  }));
  expect(new Set(layout.hunks)).toEqual(new Set([28]));
  expect(Math.max(...layout.badges)).toBeLessThanOrEqual(20);
  expect(layout.overflow).toBeLessThanOrEqual(0);
});

test("wraps long split diff lines and keeps the sidebar header aligned", async ({
  page,
}) => {
  await openLongReview(page);
  const lineLayout = await page
    .locator(".split-row")
    .first()
    .evaluate((row) => {
      const left = row.querySelector<HTMLElement>(".split-cell.left");
      const right = row.querySelector<HTMLElement>(".split-cell.right");
      const code = left?.querySelector<HTMLElement>(".line-code");
      if (!left || !right || !code)
        throw new Error("Expected a split diff row");
      return {
        leftHeight: left.getBoundingClientRect().height,
        rightHeight: right.getBoundingClientRect().height,
        codeClientWidth: code.clientWidth,
        codeScrollWidth: code.scrollWidth,
        overflowWrap: getComputedStyle(code).overflowWrap,
        whiteSpace: getComputedStyle(code).whiteSpace,
      };
    });
  // A wrapped line is taller than one 20px row.
  expect(lineLayout.leftHeight).toBeGreaterThan(20);
  expect(lineLayout.leftHeight).toBe(lineLayout.rightHeight);
  expect(lineLayout.codeScrollWidth).toBeLessThanOrEqual(
    lineLayout.codeClientWidth + LAYOUT_TOLERANCE,
  );
  expect(lineLayout.overflowWrap).toBe("anywhere");
  expect(lineLayout.whiteSpace).toBe("break-spaces");

  const sidebarHeaderLayout = await page
    .locator(".file-sidebar")
    .evaluate((sidebar) => {
      const count = sidebar.querySelector<HTMLElement>(".count-badge");
      const toggle = sidebar.querySelector<HTMLElement>(".sidebar-toggle");
      if (!count || !toggle)
        throw new Error("Expected sidebar count and collapse control");
      return {
        countRight: count.getBoundingClientRect().right,
        toggleLeft: toggle.getBoundingClientRect().left,
      };
    });
  expect(sidebarHeaderLayout.countRight).toBeLessThanOrEqual(
    sidebarHeaderLayout.toggleLeft,
  );
});

async function verticalGap(above: Locator, below: Locator) {
  const bottom = await above.evaluate(
    (el) => el.getBoundingClientRect().bottom,
  );
  const top = await below.evaluate((el) => el.getBoundingClientRect().top);
  return top - bottom;
}

async function mockFullDiff(page: Page, lastFile: "short" | "tall") {
  const lines = Array.from(
    { length: 80 },
    (_, i) => `+export const value${i} = ${i};`,
  );
  const files = reviewResponse.files.map((file) =>
    lastFile === "short" && file.path === "src/other.ts"
      ? file
      : {
          ...file,
          additions: lines.length,
          deletions: 0,
          patch: `@@ -0,0 +1,${lines.length} @@\n${lines.join("\n")}`,
        },
  );
  await page.route("**/api/settings", (route) =>
    fulfillJson(route, {
      ...settingsDocument,
      settings: { ...settings, reviewScope: "full" },
    }),
  );
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, { ...reviewResponse, files }),
  );
  await mockReviewAnalysis(page);
}

for (const { kind, fragment, selector } of [
  {
    kind: "line",
    fragment: diffAnchor("src/long.ts") + "R40",
    selector: ".split-cell.is-target",
  },
  { kind: "comment", fragment: "discussion_r91", selector: "#discussion_r91" },
]) {
  test(`keeps a ${kind} link until scrolling to the short final file`, async ({
    page,
  }) => {
    await page.setViewportSize({ width: 1280, height: 600 });
    await mockFullDiff(page, "short");
    const base = "/example/hunker/pull/42/files/src/";
    const linked = base + "long.ts#" + fragment;
    await page.route("**/api/reviews?**", (route) =>
      fulfillJson(route, {
        comments: [
          {
            ...reviewComment(91, "Check line 40"),
            anchor: { _tag: "Current", line: 40, side: "RIGHT" },
          },
        ],
      }),
    );
    await page.goto(linked);
    const target = page.locator(selector);
    await expect(target).toBeInViewport();
    await page.evaluate(() => window.scrollBy(0, 500));
    await expect(target).not.toBeInViewport();
    await expect(page).toHaveURL(linked);
    await page.evaluate(() =>
      window.scrollTo(0, document.documentElement.scrollHeight),
    );
    await expect(page).toHaveURL(base + "other.ts");
    await expect(page.locator(".diff-panel").last()).toBeInViewport();
    await page.evaluate(() => window.scrollTo(0, 0));
    await expect(page).toHaveURL(base + "long.ts");
  });
}

for (const width of [1280, 900, 390]) {
  test(`pins only the current file header below the review toolbar at ${width}px`, async ({
    page,
  }) => {
    await page.setViewportSize({ width, height: 600 });
    await mockFullDiff(page, "tall");
    await page.goto("/example/hunker/pull/42/files/src/long.ts");
    const panels = page.locator(".diff-panel");
    await expect(panels).toHaveCount(2);
    const toolbar = page.locator(".compact-review-toolbar");
    const scrollIntoFile = async (panel: Locator) => {
      await panel.evaluate((el) =>
        window.scrollBy(0, el.getBoundingClientRect().top + 200),
      );
      const header = panel.locator(".diff-file-header");
      await expect
        .poll(async () => Math.abs(await verticalGap(toolbar, header)))
        .toBeLessThanOrEqual(LAYOUT_TOLERANCE);
    };
    const historySize = () => page.evaluate(() => history.length);
    const initialSize = await historySize();
    await scrollIntoFile(panels.first());
    await scrollIntoFile(panels.last());
    await expect(page).toHaveURL("/example/hunker/pull/42/files/src/other.ts");
    await expect(page.locator(".file-row.is-active")).toContainText("other.ts");
    expect(await historySize()).toBe(initialSize);
    await expect(
      panels.first().locator(".diff-file-header"),
    ).not.toBeInViewport();

    await page.keyboard.press("k");
    await expect(page).toHaveURL("/example/hunker/pull/42/files/src/long.ts");
    await page.goBack();
    await expect(page).toHaveURL("/example/hunker/pull/42/files/src/other.ts");
    await expect(panels.last().locator(".diff-file-header")).toBeInViewport();
  });
}

test("scrolls a selected full-diff file below the sticky toolbar without refetching across history", async ({
  page,
}) => {
  await page.setViewportSize({ width: 1680, height: 900 });
  const reviewRequests: string[] = [];
  await page.route("**/api/diff?**", async (route) => {
    reviewRequests.push(route.request().url());
    await fulfillJson(route, reviewResponse);
  });
  await mockReviewAnalysis(page);
  await page.goto("/example/hunker/pull/42/files/src/long.ts");
  await expect(
    page.getByRole("heading", { name: "Improve the greeting" }),
  ).toBeVisible();

  const toolbar = page.locator(".compact-review-toolbar");
  await page.getByLabel("Diff scope").selectOption("full");
  await expect(page.locator(".review-diffs.full-diff .diff-panel")).toHaveCount(
    2,
  );
  const toolbarHeight = await toolbar.evaluate(
    (element) => element.getBoundingClientRect().height,
  );
  await page.evaluate(() => {
    document.body.style.minHeight = "3000px";
    window.scrollTo(0, 1200);
  });
  await expect
    .poll(() => page.evaluate(() => window.scrollY))
    .toBeGreaterThan(0);
  await expect(toolbar).toHaveCSS("height", `${toolbarHeight}px`);
  await expect(toolbar).not.toHaveClass(/is-compact|is-expanded/);

  await pauseJumpHighlights(page);
  await page
    .locator(".file-sidebar")
    .getByRole("button", { name: /other\.ts/ })
    .click();
  await expect(page).toHaveURL("/example/hunker/pull/42/files/src/other.ts");
  await expect(page.locator(".diff-file-header[data-jump]")).toHaveCSS(
    "position",
    "sticky",
  );
  await expect
    .poll(async () => {
      // File anchors escape every non-alphanumeric character as -<hex>-.
      const target = await page
        .locator("#file-src-2f-other-2e-ts")
        .boundingBox();
      const stickyToolbar = await toolbar.boundingBox();
      if (!target || !stickyToolbar) return Number.POSITIVE_INFINITY;
      // The panel lands just below the sticky toolbar, after its 12px margin.
      return Math.abs(target.y - (stickyToolbar.y + stickyToolbar.height + 12));
    })
    .toBeLessThan(20);
  await page.goBack();
  await expect(page).toHaveURL("/example/hunker/pull/42/files/src/long.ts");
  await page.goForward();
  await expect(page).toHaveURL("/example/hunker/pull/42/files/src/other.ts");
  expect(reviewRequests).toHaveLength(1);
});

for (const width of [1040, 1101, 1180, 1321, 1440]) {
  test(`keeps the diff options and shortcuts on screen at ${width}px`, async ({
    page,
  }) => {
    await page.route("**/api/diff?**", (route) =>
      fulfillJson(route, reviewResponse),
    );
    await mockReviewAnalysis(page);
    await page.setViewportSize({ width, height: 720 });
    await page.goto("/example/hunker/pull/42/files/src/long.ts");
    await expect(page.locator(".diff-switches")).toBeVisible();
    await expectNoHorizontalOverflow(page);
    const overflows = await page
      .locator(".app-bar, .compact-review-toolbar, .diff-switches")
      .evaluateAll((elements) =>
        elements.map((element) => element.scrollWidth - element.clientWidth),
      );
    expect(Math.max(...overflows)).toBeLessThanOrEqual(LAYOUT_TOLERANCE);
  });
}

test("keeps review controls reachable and metadata inside narrow viewports", async ({
  page,
}) => {
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, {
      ...reviewResponse,
      base: "1111111111111111111111111111111111111111",
    }),
  );
  await mockReviewAnalysis(page);

  await page.setViewportSize({ width: 1101, height: 720 });
  await page.goto("/example/hunker/pull/42/files/src/long.ts");
  const options = page.getByRole("button", {
    name: "Diff options",
    exact: true,
  });
  await expect(options).toBeHidden();
  await expect(page.getByLabel("Diff layout")).toBeVisible();
  await expect(
    page.getByRole("checkbox", { name: "Collapse test hunks" }),
  ).toBeVisible();
  await expectNoHorizontalOverflow(page);
  await page.setViewportSize({ width: 820, height: 720 });
  await expect(options).toBeVisible();
  await options.click();
  await expect(
    page.getByText("Syntax highlighting", { exact: true }),
  ).toBeVisible();
  await expect(
    page.getByText("Collapse test hunks", { exact: true }),
  ).toBeVisible();
  await expect(
    page.getByRole("checkbox", { name: "Diff colors" }),
  ).toBeVisible();
  await page.getByRole("button", { name: "Close diff options" }).click({
    position: { x: 4, y: 4 },
  });
  await expect(page.locator(".diff-options")).toBeHidden();

  await page.setViewportSize({ width: 390, height: 720 });
  await options.click();
  await expect(page.locator(".diff-options")).toBeVisible();
  await expectNoHorizontalOverflow(page);
});

test("shows approval progress and success through real Fetch transport", async ({
  page,
}) => {
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);

  const reviewGate = deferred();
  await page.route("**/api/reviews/submit", async (route) => {
    await reviewGate.promise;
    await fulfillJson(route, { event: "APPROVE" });
  });

  await page.goto("/example/hunker/pull/42/files/src/long.ts");
  const submitted = page.waitForRequest("**/api/reviews/submit");
  await page.getByRole("button", { name: "Approve", exact: true }).click();

  await expect(
    page.getByRole("button", { name: "Approving…", exact: true }),
  ).toBeDisabled();
  await expect(
    page.getByRole("button", { name: "Comment", exact: true }),
  ).toBeDisabled();
  await expect(page.getByRole("status")).toHaveText(
    "Submitting review to GitHub…",
  );
  expect((await submitted).postDataJSON()).toEqual({
    url: reviewUrl,
    commitId: headOid,
    body: "",
    event: "APPROVE",
  });

  reviewGate.resolve();
  await expect(page.getByRole("status")).toHaveText(
    "Review approved on GitHub.",
  );
  await expect(
    page.getByRole("button", { name: "Approve", exact: true }),
  ).toBeEnabled();
});

test("opens review requests from the app bar and keeps long PRs readable on mobile", async ({
  page,
}) => {
  const title = "Fix " + "a".repeat(90);
  const team = "example/" + "c".repeat(75);
  const pull = {
    repository: { nameWithOwner: "example/" + "b".repeat(80) },
    number: 42,
    isDraft: true,
    title,
    author: null,
    updatedAt: 1793197825000,
    additions: 12,
    deletions: 3,
    round: { _tag: "Commits", count: 2 },
    ci: "SUCCESS",
    unresolved: 3,
    moreThreads: false,
    viewed: 1,
    total: 4,
    moreFiles: false,
  };
  await page.route("**/api/review-requests", (route) =>
    fulfillJson(route, {
      total: 3,
      pullRequests: [
        {
          ...pull,
          reviewers: [
            { _tag: "Team", slug: team },
            { _tag: "Team", slug: "example/ui" },
          ],
        },
        {
          ...pull,
          number: 40,
          title: "Direct request",
          reviewers: [{ _tag: "You" }],
        },
        {
          ...pull,
          number: 41,
          title: "Another request",
          reviewers: [
            { _tag: "You" },
            { _tag: "Team", slug: "example/ui-kit" },
          ],
        },
      ],
    }),
  );
  await page.goto("/settings");
  await page.getByRole("link", { name: "Review requests" }).click();
  await expect(page).toHaveURL("/pulls/reviews");
  const row = page.getByRole("link", { name: title });
  await expect(row).toBeVisible();
  await expect(row).toContainText("Draft");
  await page.reload();
  await page.setViewportSize({ width: 360, height: 740 });
  await expect(row).toBeVisible();
  await expect(
    page.getByRole("link", { name: "Review requests" }),
  ).toBeVisible();
  await expect(page.getByRole("button", { name: "Refresh" })).toBeVisible();
  const other = page.getByRole("link", { name: "Another request" });
  await expect(other).toBeVisible();
  const ui = page.getByRole("button", { name: "@example/ui", exact: true });
  await ui.click();
  await expect(page).toHaveURL("/pulls/reviews");
  await expect(row).toBeVisible();
  await expect(other).toHaveCount(0);
  await expect(ui).toHaveAttribute("aria-pressed", "true");
  await ui.click();
  await expect(other).toBeVisible();
  const secondTeam = page.getByRole("button", {
    name: "@example/ui-kit",
    exact: true,
  });
  await secondTeam.click();
  await expect(row).toHaveCount(0);
  await expect(secondTeam).toBeFocused();
  await secondTeam.press("Enter");
  await expect(row).toBeVisible();
  await expect(secondTeam).toBeFocused();
  await page.getByRole("button", { name: "@" + team }).click();
  await expectNoHorizontalOverflow(page);
  await page.getByRole("button", { name: "Clear @" + team }).click();
  await expect(page.getByLabel("Filter review requests")).toBeFocused();
  await expect(other).toBeVisible();
  expect(
    await row.evaluate((element) => element.scrollWidth - element.clientWidth),
  ).toBeLessThanOrEqual(LAYOUT_TOLERANCE);
  await page.goBack();
  await expect(page).toHaveURL("/settings");
});

test("shows a clear empty state for a repository with no open pull requests", async ({
  page,
}) => {
  await mockRepository(page);
  await page.route("**/api/repository/pulls?**", (route) =>
    fulfillJson(route, {
      state: "open",
      page: 1,
      pullRequests: [],
      hasMore: false,
    }),
  );
  await page.setViewportSize({ width: 390, height: 720 });
  await page.goto("/example/hunker/pulls");
  await expect(
    page.getByRole("heading", { name: "No open pull requests" }),
  ).toBeVisible();
  await expect(
    page.getByRole("button", { name: "Code", exact: true }),
  ).toBeVisible();
  await expect(
    page.getByRole("button", { name: "Pull requests", exact: true }),
  ).toBeVisible();
  await expect(page.getByRole("link", { name: "Settings" })).toBeVisible();
  const mobileLayout = await page.evaluate(() => {
    const appBar = document.querySelector<HTMLElement>(".app-bar");
    const tabs = document.querySelector<HTMLElement>(".repository-tabs");
    const pull = document.querySelector<HTMLElement>(".source-control-pull");
    if (!appBar || !tabs || !pull)
      throw new Error("Expected mobile repository controls");
    return {
      appBarHeight: appBar.getBoundingClientRect().height,
      tabsTop: tabs.getBoundingClientRect().top,
      pullWhiteSpace: getComputedStyle(pull).whiteSpace,
    };
  });
  // The app bar stays one row, and the tabs sit right below it.
  expect(mobileLayout.appBarHeight).toBeLessThanOrEqual(64);
  expect(mobileLayout.tabsTop).toBeLessThanOrEqual(
    mobileLayout.appBarHeight + LAYOUT_TOLERANCE,
  );
  expect(mobileLayout.pullWhiteSpace).toBe("nowrap");
  await expectNoHorizontalOverflow(page);
});

test("keeps settings usable without horizontal overflow on mobile", async ({
  page,
}) => {
  await page.setViewportSize({ width: 390, height: 720 });
  await page.goto("/settings");

  await expect(
    page.getByRole("heading", { name: "Hunker settings" }),
  ).toBeVisible();
  await expect(page.getByLabel("Repositories root")).toBeVisible();
  await expect(
    page.getByRole("checkbox", { name: /Collapse test hunks/ }),
  ).toBeChecked();
  await expect(
    page.getByRole("button", { name: "Save settings" }),
  ).toBeVisible();
  const sectionWidths = await page
    .locator(".settings-section")
    .evaluateAll((sections) =>
      sections.map((section) => ({
        client: section.clientWidth,
        scroll: section.scrollWidth,
      })),
    );
  expect(
    sectionWidths.filter(
      (width) => width.scroll > width.client + LAYOUT_TOLERANCE,
    ),
  ).toEqual([]);
  await expectNoHorizontalOverflow(page);
});

test("does not poll mutable revision state for an immutable commit", async ({
  page,
}) => {
  const sha = "2222222222222222222222222222222222222222";
  const requestedPaths: string[] = [];
  page.on("request", (request) =>
    requestedPaths.push(new URL(request.url()).pathname),
  );
  const requests = (path: string) =>
    requestedPaths.filter((requested) => requested === path).length;
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);
  await page.route("**/api/revision?**", (route) =>
    fulfillJson(
      route,
      {
        code: "bad_request",
        message: "Immutable commits do not have a latest revision.",
        retryable: false,
      },
      400,
    ),
  );

  await page.goto(`/example/hunker/commit/${sha}`);
  await expect(
    page.getByRole("heading", { name: "Improve the greeting" }),
  ).toBeVisible();
  await expect(page).toHaveURL(
    `/example/hunker/commit/${sha}?file=src%2Flong.ts`,
  );
  // Analysis starts together with any revision check, so once it has been
  // requested a revision request would already be visible too.
  await expect.poll(() => requests("/api/analysis")).toBe(1);
  expect(requests("/api/revision")).toBe(0);
  await expect(page.locator(".revision-notice")).toHaveCount(0);
});

test("folds a large review in one request with only test folding enabled", async ({
  page,
}) => {
  const lines = [
    "+#[cfg(test)]",
    "+mod tests {",
    ...Array.from({ length: 100 }, (_, i) => `+    fn check_${i}() {}`),
    "+}",
  ];
  const files = Array.from(
    { length: 100 },
    (_, i): FileChange => ({
      path: `src/module_${i}.rs`,
      diffAnchor: diffAnchor(`src/module_${i}.rs`),
      status: "added",
      role: "source",
      additions: lines.length,
      deletions: 0,
      patch: `@@ -0,0 +1,${lines.length} @@\n${lines.join("\n")}`,
    }),
  );
  await page.route("**/api/settings", (route) =>
    fulfillJson(route, {
      ...settingsDocument,
      settings: {
        ...settings,
        semantic: false,
        collapseImportHunks: false,
        collapseFormatting: false,
        collapseMoves: false,
        syntaxHighlighting: false,
        inlineDiffMode: "off",
      },
    }),
  );
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, { ...reviewResponse, files } satisfies ReviewDocument),
  );
  const disabled = { _tag: "Disabled" };
  await page.route("**/api/analysis?**", (route) =>
    fulfillJson(route, {
      files: files.map(({ path }) => ({
        path,
        semantic: disabled,
        syntax: disabled,
        wordDiff: disabled,
        dependencies: disabled,
        hunks: {
          _tag: "Complete",
          value: [
            {
              oldStart: 0,
              newStart: 1,
              kind: { _tag: "Tests" },
              functions: [],
            },
          ],
        },
      })),
      navigation: { edits: [], symbols: [], references: {}, groups: [] },
      moves: [],
    }),
  );
  await mockReviewSupport(page);
  await page.goto("/example/hunker/pull/42/files/src/module_0.rs");
  await expect(page.locator(".hunk-note")).toHaveText("tests");
  await expect(page.locator(".hunk-header")).toHaveAttribute(
    "aria-expanded",
    "false",
  );
  const analyses = (await page.requests())
    .map((request) => new URL(request.url()))
    .filter((url) => url.pathname === "/api/analysis");
  expect(analyses.map((url) => Object.fromEntries(url.searchParams))).toEqual([
    expect.objectContaining({
      semantic: "disabled",
      testHunks: "enabled",
      syntax: "disabled",
      inlineDiff: "off",
    }),
  ]);
});

test("keeps the review file list sticky with its own scrollbar", async ({
  page,
}) => {
  const files = Array.from({ length: 80 }, (_, index) => ({
    path: `src/feature-${String(index).padStart(2, "0")}/file.ts`,
    diffAnchor: diffAnchor(
      `src/feature-${String(index).padStart(2, "0")}/file.ts`,
    ),
    status: "modified" as const,
    role: "source" as const,
    additions: 1,
    deletions: 1,
    patch: `@@ -1 +1 @@\n-export const value = ${index};\n+export const value = ${index + 1};`,
  }));
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, { ...reviewResponse, files } satisfies ReviewDocument),
  );
  await mockReviewAnalysis(page);
  await page.setViewportSize({ width: 1280, height: 600 });
  await page.goto("/example/hunker/pull/42/files/src/feature-00/file.ts");
  await expect(page.locator(".file-sidebar-tree")).toBeVisible();
  await page.locator(".review-diffs").evaluate((diffs) => {
    diffs.style.minHeight = "3000px";
  });
  await expect
    .poll(async () =>
      page.locator(".file-sidebar").evaluate((sidebar) => {
        const bounds = sidebar.getBoundingClientRect();
        return Math.ceil(bounds.bottom - window.innerHeight);
      }),
    )
    .toBeLessThanOrEqual(0);
  await page.evaluate(() => window.scrollTo(0, 700));
  await expect
    .poll(async () => page.evaluate(() => window.scrollY))
    .toBeGreaterThan(600);

  const layout = await page.evaluate(() => {
    const sidebar = document.querySelector<HTMLElement>(".file-sidebar");
    const tree = document.querySelector<HTMLElement>(".file-sidebar-tree");
    const toolbar = document.querySelector<HTMLElement>(
      ".compact-review-toolbar",
    );
    if (!sidebar || !tree || !toolbar)
      throw new Error("Expected review sidebar and toolbar");
    const sidebarRect = sidebar.getBoundingClientRect();
    const toolbarRect = toolbar.getBoundingClientRect();
    const windowScrollBefore = window.scrollY;
    tree.scrollTop = tree.scrollHeight;
    return {
      sidebarTop: sidebarRect.top,
      sidebarBottom: sidebarRect.bottom,
      toolbarBottom: toolbarRect.bottom,
      viewportHeight: window.innerHeight,
      overflowY: getComputedStyle(tree).overflowY,
      treeScrollTop: tree.scrollTop,
      treeScrollHeight: tree.scrollHeight,
      treeClientHeight: tree.clientHeight,
      windowScrollBefore,
      windowScrollAfter: window.scrollY,
    };
  });

  expect(Math.abs(layout.sidebarTop - layout.toolbarBottom)).toBeLessThan(2);
  expect(layout.sidebarBottom).toBeLessThanOrEqual(
    layout.viewportHeight + LAYOUT_TOLERANCE,
  );
  expect(layout.overflowY).toBe("auto");
  expect(layout.treeScrollHeight).toBeGreaterThan(layout.treeClientHeight);
  expect(layout.treeScrollTop).toBeGreaterThan(0);
  expect(layout.windowScrollAfter).toBe(layout.windowScrollBefore);
});

test("keeps every deferred diff line available to native browser Find", async ({
  page,
}) => {
  const lines = Array.from({ length: 480 }, (_, index) =>
    index === 479
      ? 'export const browserFindNeedle = "last deferred line";'
      : `export const generatedLine${index} = ${index};`,
  );
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, {
      ...reviewResponse,
      files: [
        {
          path: "src/generated.ts",
          diffAnchor: diffAnchor("src/generated.ts"),
          status: "added",
          role: "source",
          additions: lines.length,
          deletions: 0,
          patch: `@@ -0,0 +1,${lines.length} @@\n${lines.map((line) => `+${line}`).join("\n")}`,
        },
      ],
    } satisfies ReviewDocument),
  );
  await mockReviewAnalysis(page);

  await page.goto("/example/hunker/pull/42/files/src/generated.ts");
  await expect(page.locator(".diff-line-chunk")).toHaveCount(3);
  await expect(page.locator(".diff-line-chunk").last()).toHaveCSS(
    "content-visibility",
    "auto",
  );
  const found = await page.evaluate(() => {
    const find = Reflect.get(window, "find");
    return (
      typeof find === "function" &&
      Reflect.apply(find, window, ["browserFindNeedle"]) === true
    );
  });
  expect(found).toBe(true);
});

function reviewComment(id: number, body: string) {
  return {
    id,
    rootId: id,
    reviewId: null,
    path: "src/long.ts",
    diffHunk: null,
    bodyText: body,
    bodyHtml: body,
    author: "reviewer",
    avatarUrl: null,
    htmlUrl: `${reviewUrl}#discussion_r${id}`,
    createdAt: Date.parse("2026-08-07T12:00:00Z"),
    anchor: { _tag: "Current", line: 1, side: "RIGHT" },
    resolved: false,
    viewerDidAuthor: false,
  };
}

test("follows GitHub ranges, linked replies and history through folded files", async ({
  page,
}) => {
  const path = "src/test.ts";
  const anchor = diffAnchor(path);
  const lines = Array.from({ length: 320 }, (_, n) => "check(" + n + ");");
  const file: FileChange = {
    path,
    diffAnchor: anchor,
    role: "test",
    status: "added",
    additions: lines.length,
    deletions: 0,
    patch: "@@ -0,0 +1,320 @@\n+" + lines.join("\n+"),
  };
  await mockReviewSupport(page);
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, {
      ...reviewResponse,
      files: [...reviewResponse.files, file],
    }),
  );
  const disabled = { _tag: "Disabled" };
  await page.route("**/api/analysis?**", (route) =>
    fulfillJson(route, {
      files: [
        {
          path,
          semantic: disabled,
          syntax: disabled,
          wordDiff: disabled,
          dependencies: disabled,
          hunks: {
            _tag: "Complete",
            value: [
              {
                oldStart: 0,
                newStart: 1,
                kind: { _tag: "Tests" },
                functions: [
                  { label: "check", side: "New", line: 54, signals: [] },
                ],
              },
            ],
          },
        },
      ],
      navigation: { edits: [], symbols: [], references: {}, groups: [] },
      moves: [],
    }),
  );
  const gate = deferred();
  const root = {
    ...reviewComment(91, "Resolved"),
    path,
    resolved: true,
    anchor: { _tag: "Current", side: "RIGHT", line: 240 },
  };
  await page.route("**/api/reviews?**", async (route) => {
    await gate.promise;
    await fulfillJson(route, {
      comments: [root, { ...root, id: 4902107544, bodyHtml: "A deep reply" }],
    });
  });
  await page.goto("/example/hunker/pull/42#discussion_r4902107544");
  await expect(page.locator(".diff-panel")).toHaveCount(1);
  await pauseJumpHighlights(page);
  gate.resolve();
  const reply = page.locator("#discussion_r4902107544");
  await expect(reply).toBeInViewport();
  await expect(reply).toHaveText(/A deep reply/);
  await expect(reply).toHaveClass(/is-linked/);
  await expect(reply).toHaveAttribute("data-jump", "");
  await expect(reply.getByRole("link")).toHaveAttribute(
    "href",
    "#discussion_r4902107544",
  );
  await expect(page.locator(".hunk-header")).toContainText("check");
  const fileHeader = page.locator(".diff-file-header");
  await expect
    .poll(() => verticalGap(fileHeader, reply))
    .toBeGreaterThanOrEqual(0);
  const input = page.getByLabel("GitHub URL");
  await input.fill(reviewUrl + "/changes#" + anchor + "R180-R182");
  await input.press("Enter");
  const target = page.locator(".split-cell.is-target");
  await expect(target).toHaveCount(3);
  await expect(target.first()).toBeInViewport();
  await expect(target.first()).toContainText("check(179)");
  await expect(target.first()).toHaveAttribute("data-jump", "");
  await target.last().getByRole("link").click();
  await expect(target).toHaveCount(1);
  await expect(page).toHaveURL(new RegExp(anchor + "R182$"));
  await page.goBack();
  await expect(target).toHaveCount(3);
  await page.goBack();
  await expect(reply).toBeInViewport();
  await page
    .getByLabel("Jump to changed function in " + path)
    .selectOption({ index: 1 });
  await expect(page).toHaveURL(new RegExp(anchor + "R54$"));
  await expect(target).toBeInViewport();
  await expect(target).toContainText("check(53)");
  await expect(target).toHaveAttribute("data-jump", "");
  await page.reload();
  await expect(target).toBeInViewport();
});

test("links both ends of a moved function and compares the edits", async ({
  page,
}) => {
  const fromPath = "src/long.ts";
  const toPath = "src/other.ts";
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewSupport(page);
  await page.route("**/api/analysis?**", (route) =>
    fulfillJson(route, {
      files: [],
      navigation: { edits: [], symbols: [], references: {}, groups: [] },
      moves: [
        {
          fromPath,
          toPath,
          fromLine: 1,
          toLine: 1,
          fromLineCount: 1,
          toLineCount: 1,
          preview: "function greet()",
          kind: "function",
          label: "greet",
          match: "changed",
          patch: "@@ -1 +1 @@\n-return 1;\n+return 2;\n",
        },
      ],
    }),
  );
  await page.goto(
    "/example/hunker/pull/42/files#" + diffAnchor(fromPath) + "L1",
  );
  await expect(page.locator(".left.is-target")).toContainText("description");
  await page.getByText("Compare edits").click();
  await expect(page.locator(".comparison-line.deletion")).toContainText(
    "return 1;",
  );
  await expect(page.locator(".comparison-line.addition")).toContainText(
    "return 2;",
  );
  await page.getByText("Moved to " + toPath + ":1").click();
  await expect(page.locator(".right.is-target")).toContainText("other = true");
  await expect(page).toHaveURL(new RegExp(diffAnchor(toPath) + "R1$"));
  await page.getByText("Moved from " + fromPath + ":1").click();
  await expect(page.locator(".left.is-target")).toContainText("description");
});

test("opens unchanged lines outside the patch on the correct unified side", async ({
  page,
}) => {
  await mockReviewAnalysis(page);
  await page.route("**/api/settings", (route) =>
    fulfillJson(route, {
      ...settingsDocument,
      settings: { ...settings, viewMode: "unified" },
    }),
  );
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  const content = Array.from({ length: 180 }, (_, i) => "line " + (i + 1)).join(
    "\n",
  );
  const plain = sourcePresentation("TypeScript", []);
  await page.route("**/api/file?**", (route) =>
    fulfillJson(route, {
      oldText: content,
      newText: content,
      presentation: { old: plain, new: plain },
    }),
  );
  await page.goto(
    "/example/hunker/commit/abcdef#" + diffAnchor("src/other.ts") + "L110-L111",
  );
  const linked = page.locator(".unified-line.is-target");
  await expect(linked).toHaveCount(2);
  await expect(linked.first()).toContainText("line 110");
  await expect(linked.locator(".comment-trigger")).toHaveCount(0);
  await expect(linked.first()).toBeInViewport();
});

test("keeps highlighted code and the compact reply field inside a review thread", async ({
  page,
}) => {
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);
  const body = [
    "<p>Consider <code>listing</code>.</p>",
    '<div class="highlight highlight-source-rust"><pre>',
    `let listing = "${"x".repeat(160)}";`,
    "</pre></div>",
  ].join("");
  await page.route("**/api/reviews?**", (route) =>
    fulfillJson(route, {
      comments: [
        {
          ...reviewComment(91, body),
          avatarUrl:
            "data:image/svg+xml,<svg xmlns='http://www.w3.org/2000/svg'/>",
        },
        {
          ...reviewComment(92, "<p>Thanks, <strong>updated</strong>.</p>"),
          rootId: 91,
          author: "agent",
        },
      ],
    }),
  );
  await page.goto("/example/hunker/pull/42/files/src/long.ts");
  const thread = page.locator(".github-review-thread");
  const block = thread.locator("pre");
  await expect(thread.locator(".review-thread-header img")).toHaveCSS(
    "width",
    "24px",
  );
  await expect(thread.locator(".github-review-reply p strong")).toHaveText(
    "updated",
  );
  await expect(block.locator(".hljs-keyword")).toHaveText("let");
  await expect(block).toHaveCSS("padding", "16px");
  await expect(block.locator("code")).toHaveCSS(
    "background-color",
    "rgba(0, 0, 0, 0)",
  );
  await expect(block.locator("code")).toHaveCSS(
    "font-size",
    await thread
      .locator("p code")
      .evaluate((e) => getComputedStyle(e).fontSize),
  );
  await page.setViewportSize({ width: 360, height: 740 });
  await expectNoHorizontalOverflow(page);
  expect(await block.evaluate((el) => el.scrollWidth > el.clientWidth)).toBe(
    true,
  );

  const field = thread.getByRole("textbox", { name: "Write a reply" });
  const reply = thread.getByRole("button", { name: "Reply", exact: true });
  await expect(field).toHaveCSS("height", "32px");
  await expect(reply).toBeHidden();
  await field.fill("A draft");
  await field.press("Tab");
  await expect(reply).toBeFocused();
  const toggle = thread.getByRole("button", { name: /reviewer/ });
  await toggle.click();
  await expect(field).toBeHidden();
  // The toggle's hit area covers the author's name, so click where it shows.
  const author = await thread
    .locator(".review-comment-meta strong")
    .boundingBox();
  if (author === null) throw new Error("The thread author is not rendered");
  await page.mouse.click(
    author.x + author.width / 2,
    author.y + author.height / 2,
  );
  await expect(field).toHaveValue("A draft");
  await expect(reply).toBeVisible();
  await thread.locator(".review-thread-header a").click();
  await expect(page).toHaveURL(/#discussion_r91$/);
  await expect(field).toBeVisible();
  const resolve = thread.getByRole("button", { name: "Resolve conversation" });
  expect(
    await resolve.evaluate((button) => {
      const box = button.getBoundingClientRect();
      return (
        document.elementFromPoint(
          box.x + box.width / 2,
          box.y + box.height / 2,
        ) === button
      );
    }),
  ).toBe(true);
});

const rangeFile = "src/long.ts";
const rangeUrl = "/example/hunker/pull/42/files/" + rangeFile;

async function commentRangeFixture(page: Page, viewMode: "split" | "unified") {
  await mockReviewAnalysis(page);
  await page.route("**/api/settings", (route) =>
    fulfillJson(route, {
      ...settingsDocument,
      settings: { ...settings, viewMode },
    }),
  );
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, {
      ...reviewResponse,
      files: [
        {
          path: rangeFile,
          diffAnchor: diffAnchor(rangeFile),
          role: "source",
          status: "modified",
          additions: 4,
          deletions: 4,
          patch:
            "@@ -1,4 +1,4 @@\n context\n-old1\n-old2\n-old3\n+new1\n+new2\n+new3\n@@ -12 +12 @@\n-tail\n+end",
        },
      ],
    }),
  );
  await page.goto(rangeUrl);
  await expect(page.locator(".diff-hunk")).toHaveCount(2);
}

test("Shift-click selects a range and posts one pinned comment below its last line", async ({
  page,
}) => {
  await commentRangeFixture(page, "split");
  const github = page.getByRole("link", { name: "Open in GitHub" });
  const githubChanges = reviewUrl + "/changes";
  await expect(github).toHaveAttribute("href", githubChanges);
  const gutter = (number: number) =>
    page.locator('[data-review-line="R' + number + '"]');
  await gutter(2).locator("a").click();
  await expect(page).toHaveURL(rangeUrl + "#" + diffAnchor(rangeFile) + "R2");
  await expect(page.locator(".inline-comment-composer")).toHaveCount(0);
  await gutter(4)
    .locator("a")
    .click({ modifiers: ["Shift"] });
  await expect(page).toHaveURL(
    rangeUrl + "#" + diffAnchor(rangeFile) + "R2-R4",
  );
  await expect(github).toHaveAttribute("href", githubChanges);
  await expect(page.locator(".right.is-target")).toHaveCount(3);
  const composer = page
    .locator(".split-cell.right")
    .filter({ has: gutter(4) })
    .locator(".inline-comment-composer");
  await expect(composer).toContainText("Comment on lines +2 to +4");
  const body = composer.getByRole("textbox");
  await expect(body).toBeFocused();
  await body.fill("These belong together.");
  await page.route("**/api/reviews/comment", (route) =>
    fulfillJson(route, {
      comment: {
        ...reviewComment(92, "These belong together."),
        anchor: {
          _tag: "CurrentRange",
          startLine: 2,
          startSide: "RIGHT",
          line: 4,
          side: "RIGHT",
        },
      },
    }),
  );
  const posted = page.waitForRequest("**/api/reviews/comment");
  await body.press("Control+Enter");
  expect((await posted).postDataJSON()).toEqual({
    pullUrl: reviewUrl,
    commitId: headOid,
    path: rangeFile,
    startLine: 2,
    startSide: "RIGHT",
    line: 4,
    side: "RIGHT",
    body: "These belong together.",
  });
  await expect(composer).toHaveCount(0);
  await expect(page.locator(".github-review-thread")).toContainText(
    "Comment on lines +2 to +4",
  );
});

test("dragging up from the plus button selects deleted lines and keeps the range on failure", async ({
  page,
}) => {
  await commentRangeFixture(page, "split");
  const trigger = (number: number) =>
    page.locator('[data-review-line="L' + number + '"] button');
  await trigger(4).hover();
  await page.mouse.down();
  await trigger(2).hover();
  await expect(page.locator(".left[data-range-preview]")).toHaveCount(3);
  await page.mouse.up();
  await expect(page).toHaveURL(
    rangeUrl + "#" + diffAnchor(rangeFile) + "L2-L4",
  );
  const composer = page.locator(".left .inline-comment-composer");
  await expect(composer).toContainText("Comment on lines −2 to −4");
  await page.route("**/api/reviews/comment", (route) =>
    fulfillJson(route, { code: "conflict", message: "Head changed." }, 409),
  );
  await composer.getByRole("textbox").fill("Keep the validation.");
  const posted = page.waitForRequest("**/api/reviews/comment");
  await composer.getByRole("button", { name: "Add comment" }).click();
  expect((await posted).postDataJSON()).toMatchObject({
    startLine: 2,
    startSide: "LEFT",
    line: 4,
    side: "LEFT",
  });
  await expect(composer.getByRole("alert")).toHaveText("Head changed.");
  await expect(composer.getByRole("textbox")).toHaveValue(
    "Keep the validation.",
  );
  await composer.getByRole("button", { name: "Cancel" }).click();
  await expect(composer).toHaveCount(0);
});

test("unified gutter drag follows patch order and rejects gaps", async ({
  page,
}) => {
  await commentRangeFixture(page, "unified");
  const link = (point: string) =>
    page.locator('[data-review-line="' + point + '"] a');
  await link("R2").hover();
  await page.mouse.down();
  await link("R12").hover();
  await page.mouse.up();
  await expect(page.locator(".inline-comment-composer")).toHaveCount(0);
  await link("L3").hover();
  await page.mouse.down();
  await link("R3").hover();
  await page.mouse.up();
  await expect(page).toHaveURL(
    rangeUrl + "#" + diffAnchor(rangeFile) + "L3-R3",
  );
  await expect(page.locator(".unified-line.is-target")).toHaveCount(4);
  await expect(page.locator(".inline-comment-composer")).toContainText(
    "Comment on lines −3 to +3",
  );
  await page.setViewportSize({ width: 390, height: 720 });
  await expectNoHorizontalOverflow(page);
});

test("full-file context stays linkable without allowing comments across patch gaps", async ({
  page,
}) => {
  await commentRangeFixture(page, "unified");
  const content = Array.from({ length: 15 }, (_, i) => "line " + (i + 1)).join(
    "\n",
  );
  const plain = sourcePresentation("TypeScript", []);
  await page.route("**/api/file?**", (route) =>
    fulfillJson(route, {
      oldText: content,
      newText: content,
      presentation: { old: plain, new: plain },
    }),
  );
  await page.getByRole("button", { name: "Full file", exact: true }).click();
  const full = page.locator(".full-file-diff");
  const synthetic = full
    .locator(".unified-line")
    .filter({ has: page.locator('a[href$="R8"]') });
  await expect(synthetic).toBeVisible();
  await expect(synthetic.locator(".comment-trigger")).toHaveCount(0);
  await full.locator('[data-review-line="R2"] a').click();
  await full
    .locator('[data-review-line="R12"] a')
    .click({ modifiers: ["Shift"] });
  await expect(page.locator(".inline-comment-composer")).toHaveCount(0);
  await full
    .locator('[data-review-line="R4"] a')
    .click({ modifiers: ["Shift"] });
  await expect(full.locator(".inline-comment-composer")).toContainText(
    "Comment on lines +2 to +4",
  );
  await page.reload();
  await expect(page.locator(".unified-line.is-target")).toHaveCount(3);
  await expect(page.locator(".inline-comment-composer")).toHaveCount(0);
  await page.locator('[data-review-line="R4"] .comment-trigger').click();
  await expect(page.locator(".inline-comment-composer")).toContainText(
    "Comment on lines +2 to +4",
  );
});

test("posts an inline line comment through the real browser Fetch transport", async ({
  page,
}) => {
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);
  await page.route("**/api/reviews/comment", (route) =>
    fulfillJson(route, {
      comment: reviewComment(91, "Please keep this concise."),
    }),
  );

  await page.goto("/example/hunker/pull/42/files/src/long.ts");
  await page.locator(".split-cell.right .comment-trigger").first().click();
  await page
    .getByPlaceholder("Leave a review comment on GitHub…")
    .fill("Please keep this concise.");
  const posted = page.waitForRequest("**/api/reviews/comment");
  await page.getByRole("button", { name: "Add comment", exact: true }).click();

  expect((await posted).postDataJSON()).toEqual({
    pullUrl: reviewUrl,
    commitId: headOid,
    path: "src/long.ts",
    line: 1,
    side: "RIGHT",
    body: "Please keep this concise.",
  });
  await expect(page.locator(".github-review-thread")).toContainText(
    "Please keep this concise.",
  );
});

// Pause the real CSS animation so assertions can seek through it without
// racing the one-second lifetime on a loaded browser.
async function pauseJumpHighlights(page: Page) {
  await page.addStyleTag({
    content: "[data-jump]::after { animation-play-state: paused !important; }",
  });
}

test("highlights the latest hunk without changing the diff and fades after a second", async ({
  page,
}) => {
  await openLongReview(page);
  await pauseJumpHighlights(page);
  const addition = page.locator(".split-cell.addition").first();
  const color = await addition.evaluate(
    (el) => getComputedStyle(el).backgroundColor,
  );
  await page.keyboard.press("ArrowRight");
  const jump = page.locator(".diff-hunk[data-jump]");
  await expect(jump).toHaveCount(1);
  const highlight = await jump.evaluate((el) => {
    const animation = el
      .getAnimations({ subtree: true })
      .find(
        (a) =>
          a instanceof CSSAnimation && a.animationName === "jump-highlight",
      );
    if (!animation) throw new Error("Missing jump animation");
    const style = getComputedStyle(el, "::after");
    const initial = style.opacity;
    animation.currentTime = 700;
    return {
      duration: animation.effect?.getTiming().duration,
      initial,
      faded: Number(style.opacity),
      edge: style.borderLeftWidth,
      pointer: style.pointerEvents,
    };
  });
  expect(highlight).toMatchObject({
    duration: 1000,
    initial: "1",
    edge: "3px",
    pointer: "none",
  });
  expect(highlight.faded).toBeGreaterThan(0);
  expect(highlight.faded).toBeLessThan(1);
  await expect(addition).toHaveCSS("background-color", color);
  await jump.evaluate((el) =>
    el.getAnimations({ subtree: true }).forEach((a) => a.finish()),
  );
  await expect(page.locator("[data-jump]")).toHaveCount(0);
});

test("finds and runs commands, keeps focus in the palette and shows the matching keys", async ({
  page,
}) => {
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);
  await page.setViewportSize({ width: 1440, height: 850 });
  await page.goto("/example/hunker/pull/42/files/src/long.ts");
  const tab = page.getByRole("button", { name: "Conversation", exact: true });
  await expect(tab.locator("kbd")).toHaveAttribute("data-keys", "o");
  const search = page.getByRole("combobox", { name: "Search commands" });
  const trigger = page.getByRole("button", { name: "Command palette" });
  await trigger.click();
  await expect(search).toBeFocused();
  await search.press("ArrowUp");
  await expect(
    page
      .getByRole("listbox", { name: "Commands" })
      .getByRole("option", { selected: true }),
  ).toBeInViewport();
  await search.fill("zxyzzzz");
  await expect(page.getByText("No matching commands")).toBeVisible();
  await search.press("Escape");
  await expect(trigger).toBeFocused();
  await page.keyboard.press("Control+Shift+p");
  await expect(search).toBeFocused();
  await search.fill("> nxthnk");
  await expect(page.getByRole("option", { name: "Next hunk" })).toHaveCount(1);
  await search.fill("description");
  await search.press("Enter");
  await expect(page).toHaveURL("/example/hunker/pull/42/conversation");
  await expect(search).toBeHidden();
  await page.setViewportSize({ width: 360, height: 720 });
  await page.keyboard.press("Control+k");
  await expect(search).toBeFocused();
  await expectNoHorizontalOverflow(page);
  await search.fill("changed files");
  await page.getByRole("option", { name: "Show the changed files" }).click();
  await expect(page.locator(".diff-panel").first()).toBeVisible();
});

test("keeps update progress visible through restart and leaves reload to the reviewer", async ({
  page,
}) => {
  const install = deferred();
  await page.route("**/api/updates", async (route) => {
    if (route.request().method() === "POST") {
      expect(route.request().postDataJSON()).toEqual({ version: "1.1.0" });
      await install.promise;
      await fulfillJson(route, { status: "restarting", latest: "1.1.0" });
      return;
    }
    await fulfillJson(route, {
      status: "available",
      current: "1.0.0",
      latest: "1.1.0",
      method: "binary",
    });
  });
  await page.route("**/api/about", (route) =>
    fulfillJson(route, { application: "hunker", version: "1.1.0" }),
  );
  await page.goto("/settings");
  const draft = page.getByLabel("GitHub URL");
  await draft.fill("unfinished");
  await page.getByRole("button", { name: /Hunker updates.*available/ }).click();
  const dialog = page.getByRole("dialog", { name: "Hunker updates" });
  await dialog.getByRole("button", { name: "Update to v1.1.0" }).click();
  await expect(dialog.getByRole("status")).toContainText("Installing");
  await expect(dialog.getByText("Update to v1.1.0")).toHaveCount(0);
  install.resolve();
  await expect(
    dialog.getByRole("link", { name: "Reload Hunker" }),
  ).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(draft).toHaveValue("unfinished");
  await page.setViewportSize({ width: 360, height: 740 });
  await page.getByRole("button", { name: /Hunker updates.*Reload/ }).click();
  await expectNoHorizontalOverflow(page);
});

test("drives a review from the keyboard without stealing typed keys", async ({
  page,
}) => {
  await page.setViewportSize({ width: 1680, height: 900 });
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);
  await page.goto("/example/hunker/pull/42/files/src/long.ts");
  await expect(page.locator(".split-row").first()).toBeVisible();

  await page.keyboard.press("j");
  await expect(page).toHaveURL("/example/hunker/pull/42/files/src/other.ts");

  // `/` focuses the URL field without typing itself, and keys typed there
  // stay text.
  const location = page.getByLabel("GitHub URL");
  await page.keyboard.press("/");
  await expect(location).toBeFocused();
  await page.keyboard.type("jk");
  await expect(location).toHaveValue("jk");
  await expect(page).toHaveURL("/example/hunker/pull/42/files/src/other.ts");
  await location.blur();

  await page.keyboard.press("?");
  const help = page.getByRole("dialog", { name: "Keyboard shortcuts" });
  await expect(help).toContainText("Next hunk");
  await expect(help.getByRole("button", { name: "Close" })).toBeFocused();
  await page.keyboard.press("Escape");
  await expect(help).toBeHidden();

  // `n` lands each hunk just below its sticky file header in the full diff.
  await pauseJumpHighlights(page);
  await page.getByLabel("Diff scope").selectOption("full");
  await page.evaluate(() => {
    document.body.style.minHeight = "3000px";
  });
  await page.keyboard.press("k");
  await expect(page).toHaveURL("/example/hunker/pull/42/files/src/long.ts");
  await page.keyboard.press("n");
  await page.keyboard.press("ArrowRight");
  await expect(page).toHaveURL("/example/hunker/pull/42/files/src/other.ts");
  await page.keyboard.press("ArrowLeft");
  await expect(page).toHaveURL("/example/hunker/pull/42/files/src/long.ts");
  await page.keyboard.press("ArrowRight");
  await expect(page).toHaveURL("/example/hunker/pull/42/files/src/other.ts");
  await expect(
    page.locator("#file-src-2f-other-2e-ts .diff-hunk[data-jump]"),
  ).toHaveCount(1);
  await expect(page.locator("[data-jump]")).toHaveCount(1);
  const panel = page.locator("#file-src-2f-other-2e-ts");
  const header = panel.locator(".diff-file-header");
  const toolbar = page.locator(".compact-review-toolbar");
  await expect
    .poll(async () => Math.abs((await verticalGap(toolbar, header)) - 12))
    .toBeLessThanOrEqual(LAYOUT_TOLERANCE);
  expect(
    await verticalGap(header, panel.locator(".diff-hunk")),
  ).toBeGreaterThanOrEqual(0);
});

test("restores file progress, opens a linked conversation and compares the last reviewed revision", async ({
  page,
}) => {
  const lastReview = reviewResponse.revision.baseOid;
  const activity = {
    headOid,
    lastReview,
    files: [
      { path: "src/long.ts", viewerViewedState: "DISMISSED" },
      { path: "src/other.ts", viewerViewedState: "VIEWED" },
    ],
    events: [
      {
        _tag: "Comment",
        author: "agent",
        at: 1786363200000,
        bodyHtml: "<p>See <strong>details</strong></p>",
        url: reviewUrl + "#issuecomment-920",
      },
    ],
    checks: [{ name: "Build", state: "SUCCESS", url: null }],
  };
  await page.route("**/api/activity?**", (route) =>
    fulfillJson(route, activity),
  );
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);
  await page.goto("/example/hunker/pull/42#issuecomment-920");
  await expect(
    page.locator("#issuecomment-920.is-linked strong").last(),
  ).toHaveText("details");
  await page.getByText("Checks (1)").click();
  await expect(page.locator(".pr-check")).toContainText("Build");
  await page.keyboard.press("f");
  await expect(
    page.getByText("Changed since review", { exact: true }),
  ).toBeVisible();
  await expect(page.locator(".review-metric").first()).toContainText("1/2");
  const saved = page.waitForRequest("**/api/reviews/viewed");
  await page.keyboard.press("v");
  expect((await saved).postDataJSON()).toEqual({
    url: reviewUrl,
    headOid,
    path: "src/long.ts",
    action: "View",
  });
  await expect(page.locator(".review-metric").first()).toContainText("2/2");
  const comparison = page.waitForRequest("**/api/diff?**");
  await page
    .getByRole("button", { name: "Changes since your last review" })
    .click();
  expect(new URL((await comparison).url()).searchParams.get("url")).toBe(
    "https://github.com/example/hunker/compare/" + lastReview + "..." + headOid,
  );
  await expect(
    page.getByRole("heading", { name: "Changes since your last review" }),
  ).toBeVisible();
  await expect(
    page.getByRole("heading", { name: "Submit review" }),
  ).toHaveCount(0);
  await page.getByRole("button", { name: "All files", exact: true }).click();
  await expect(page).toHaveURL("/example/hunker/pull/42/files/src/long.ts");
});

test("filters resolved threads and jumps to my reply from the keyboard", async ({
  page,
}) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);
  await page.route("**/api/reviews?**", (route) =>
    fulfillJson(route, {
      comments: [
        reviewComment(90, "Open question"),
        { ...reviewComment(91, "Original question"), resolved: true },
        {
          ...reviewComment(92, "My answer"),
          rootId: 91,
          author: "me",
          viewerDidAuthor: true,
          resolved: true,
        },
        { ...reviewComment(93, "Closed question"), resolved: true },
      ],
    }),
  );
  await page.goto("/example/hunker/pull/42/files/src/other.ts");
  const sidebar = page.locator(".file-sidebar");
  const select = (name: string) =>
    sidebar.getByRole("button", { name, exact: true }).click();
  await select("Threads (1)");
  await select("All");
  await expect(sidebar.locator(".thread-jump")).toHaveCount(3);
  await select("Resolved");
  await expect(sidebar.locator(".thread-jump")).toHaveCount(2);
  await select("Mine");
  await expect(sidebar.locator(".thread-jump")).toContainText(["My answer"]);
  await expect(sidebar.getByRole("button", { name: "Mine" })).toHaveAttribute(
    "aria-pressed",
    "true",
  );
  expect(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth,
    ),
  ).toBe(true);
  await page.keyboard.press(".");
  await expect(page).toHaveURL(
    "/example/hunker/pull/42/files/src/long.ts#discussion_r92",
  );
  await expect(page.locator("#discussion_r92.is-linked")).toBeInViewport();
  await select("Tree");
  await select("Threads (1)");
  await expect(sidebar.locator(".thread-jump")).toContainText(["My answer"]);
  await select("Unresolved");
  await expect(sidebar.locator(".thread-jump")).toHaveCount(0);
  await select("Mine");
  await expect(sidebar.locator(".thread-jump")).toContainText([
    "Open question",
  ]);
});

test("requests a reviewer from the native picker on a phone", async ({
  page,
}) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);
  const status = (requested: string[]) => ({
    merge: {
      _tag: "Open",
      readiness: { _tag: "Ready" },
      landing: { _tag: "Merge", methods: ["SQUASH"] },
    },
    access: "Write",
    reviewers: [
      { name: { _tag: "User", login: "ada" }, state: "Approved" },
      ...requested.map((login) => ({
        name: { _tag: "User", login },
        state: "Requested",
      })),
    ],
    approval: { _tag: "Allowed" },
    stack: { trunk: "main", pulls: [] },
  });
  await page.route("**/api/pull/status?**", (route) =>
    fulfillJson(route, status([])),
  );
  const changes: unknown[] = [];
  await page.route("**/api/pull/reviewers**", (route) => {
    if (route.request().method() === "POST") {
      changes.push(route.request().postDataJSON());
      return fulfillJson(route, status(["linus-with-a-rather-long-login"]));
    }
    return fulfillJson(route, {
      candidates: [
        {
          reviewer: { _tag: "User", login: "linus-with-a-rather-long-login" },
          title: "Linus Torvalds the Second of Many Names",
          source: "Suggested",
        },
        {
          reviewer: { _tag: "Team", slug: "example/platform" },
          title: null,
          source: "YourTeam",
        },
      ],
    });
  });
  await page.goto("/example/hunker/pull/42/files/src/other.ts");
  const toggle = page.getByRole("button", { name: "Request", exact: true });
  await toggle.click();
  const picker = page.locator("#reviewer-picker");
  await expect(picker).toBeVisible();
  // The browser focuses the search field when the popover opens.
  await expect(page.locator("#reviewer-picker-search")).toBeFocused();
  await expect(picker.locator(".reviewer-candidate")).toHaveCount(2);
  const box = await picker.boundingBox();
  expect(box).not.toBeNull();
  expect((box?.x ?? -1) >= 0 && (box?.x ?? 0) + (box?.width ?? 0) <= 390).toBe(
    true,
  );
  expect(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth,
    ),
  ).toBe(true);
  await page.keyboard.press("Enter");
  await expect
    .poll(() => changes)
    .toEqual([
      {
        url: "https://github.com/example/hunker/pull/42",
        change: {
          _tag: "Request",
          reviewer: { _tag: "User", login: "linus-with-a-rather-long-login" },
        },
      },
    ]);
  // A requested reviewer leaves the picker and joins the header.
  await expect(picker.locator(".reviewer-candidate")).toHaveCount(1);
  await expect(
    page.getByRole("button", {
      name: "Withdraw review request from @linus-with-a-rather-long-login",
    }),
  ).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(picker).toBeHidden();
  expect(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= innerWidth,
    ),
  ).toBe(true);
});

test("navigates unresolved conversations, resolves once and reopens in place", async ({
  page,
}) => {
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);
  await page.route("**/api/reviews?**", (route) =>
    fulfillJson(route, { comments: [reviewComment(91, "Open question")] }),
  );
  const gate = deferred();
  let resolved = false;
  await page.route("**/api/reviews/resolution", async (route) => {
    await gate.promise;
    resolved = !resolved;
    await fulfillJson(route, { resolved });
  });
  await page.goto("/example/hunker/pull/42/files/src/other.ts");
  await page.emulateMedia({ reducedMotion: "reduce" });
  await pauseJumpHighlights(page);
  await page.getByRole("button", { name: "Threads (1)", exact: true }).click();
  await expect(page.locator(".nav-jump")).toContainText("Open question");
  await page.keyboard.press(".");
  await expect(page).toHaveURL(
    "/example/hunker/pull/42/files/src/long.ts#discussion_r91",
  );
  const thread = page.locator("#discussion_r91[data-jump]");
  await expect(thread).toBeVisible();
  await thread.evaluate((el) =>
    el.getAnimations({ subtree: true }).forEach((a) => {
      a.currentTime = 900;
    }),
  );
  await expect
    .poll(() =>
      thread.evaluate((el) => getComputedStyle(el, "::after").opacity),
    )
    .toBe("1");
  await page.locator(".nav-jump").click();
  await expect
    .poll(() =>
      thread.evaluate(
        (el) => el.getAnimations({ subtree: true })[0]?.currentTime,
      ),
    )
    .toBe(0);
  const posted = page.waitForRequest("**/api/reviews/resolution");
  await page.getByRole("button", { name: "Resolve conversation" }).click();
  await expect(page.getByRole("button", { name: "Resolving…" })).toBeDisabled();
  expect((await posted).postDataJSON()).toEqual({
    url: reviewUrl,
    rootId: 91,
    action: "Resolve",
  });
  gate.resolve();
  await expect(page.getByText("No unresolved conversations.")).toBeVisible();
  const reopened = page.waitForRequest("**/api/reviews/resolution");
  await page.getByRole("button", { name: "Reopen", exact: true }).click();
  expect((await reopened).postDataJSON()).toMatchObject({
    rootId: 91,
    action: "Reopen",
  });
  await expect(page.locator(".review-thread-body")).toContainText(
    "Open question",
  );
  await expect(page.locator(".nav-jump")).toHaveCount(1);
});

test("jumps to changed symbols, references, edit exceptions and matching lines", async ({
  page,
}) => {
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewSupport(page);
  const first = { path: "src/long.ts", side: "New", line: 1 };
  const second = { path: "src/other.ts", side: "New", line: 1 };
  const call = { location: first, kind: "Call", preview: "load()" };
  const exception = { location: second, kind: "Test", preview: "fetch()" };
  await page.route("**/api/analysis?**", (route) =>
    fulfillJson(route, {
      files: [],
      moves: [],
      navigation: {
        edits: [],
        symbols: [
          {
            location: first,
            kind: "Function",
            label: "load",
            name: "load",
            declaration: {
              header: "function load(input: string)",
              previous: "function load()",
              firstLine: 1,
              lastLine: 3,
            },
            signals: [{ _tag: "Added", construct: "Unsafe", count: 1 }],
          },
          {
            location: second,
            kind: "Function",
            label: "fetch",
            name: "fetch",
            declaration: null,
            signals: [],
          },
        ],
        references: { load: [call, exception] },
        groups: [
          {
            pattern: "read → load",
            matches: [call, call],
            exceptions: [exception],
          },
        ],
      },
    }),
  );
  await page.goto("/example/hunker/pull/42/files/src/other.ts");
  await expect(page.getByRole("button", { name: "Edits (1)" })).toBeVisible();
  await page.keyboard.press("h");
  await expect(page.locator(".review-tab-picker .count-badge")).toHaveText("1");
  const firstHighlight = page
    .locator(".highlight-group .highlight-row")
    .first();
  await expect(firstHighlight).toContainText("unsafe +1");
  await firstHighlight.click();
  await expect(page).toHaveURL(new RegExp(diffAnchor(first.path) + "R1$"));
  await pauseJumpHighlights(page);
  await page.keyboard.press("s");
  const search = page.getByLabel("Find a changed symbol");
  await expect(search).toBeFocused();
  await search.fill("load");
  await expect(page.locator(".nav-symbol")).toHaveCount(1);
  await expect(page.locator(".nav-symbol .signal-attention")).toHaveText(
    "unsafe +1",
  );
  await page.getByRole("button", { name: "References to load" }).click();
  await page.getByRole("button", { name: /Test · fetch/ }).click();
  await expect(page).toHaveURL(new RegExp(diffAnchor(second.path) + "R1$"));
  await page.keyboard.press("{");
  await expect(page).toHaveURL(new RegExp(diffAnchor(first.path) + "R1$"));
  await expect(page.locator(".split-cell[data-jump]")).toContainText(
    "short review text",
  );
  await page.getByRole("button", { name: "Edits (1)" }).click();
  await expect(page.locator(".nav-group .nav-jump").first()).toContainText(
    "fetch",
  );
  await page.getByLabel("Search this change").fill("other = true");
  await page.getByLabel("Search this change").blur();
  await page.keyboard.press("'");
  await expect(page).toHaveURL(new RegExp(diffAnchor(second.path) + "R1$"));
  await expect(page.locator(".split-cell[data-jump]")).toContainText(
    "other = true",
  );
});

test("keeps long commit messages and hashes inside rows with or without avatars", async ({
  page,
}) => {
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);
  const subject = "Keep the subject visible " + "x".repeat(95);
  const body = "Details " + "y".repeat(180);
  await page.route("**/api/commits?**", (route) =>
    fulfillJson(route, {
      commits: [
        null,
        "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg'/%3E",
      ].map((avatarUrl, i) => ({
        sha: String(i + 1).repeat(40),
        message: subject + "\n\n" + body,
        avatarUrl,
        author: "reviewer",
        authoredAt: 1,
        htmlUrl: "https://github.com/example/hunker",
      })),
    }),
  );
  await page.goto("/example/hunker/pull/42/commits");
  const rows = page.locator(".pr-commit-row");
  await expect(rows).toHaveCount(2);
  await expect(rows.first().locator(".pr-commit-subject")).toHaveText(subject);
  await expect(rows.first().locator("pre")).toBeHidden();
  await rows.first().locator("summary").click();
  await expect(rows.first().locator("pre")).toHaveText(body);
  const checkRows = async (width: number) => {
    await page.setViewportSize({ width, height: 720 });
    await expectNoHorizontalOverflow(page);
    await expect(rows.locator(".pr-commit-sha:visible")).toHaveCount(2);
    const overflow = await rows.evaluateAll((elements) =>
      elements.map((el) => el.scrollWidth - el.clientWidth),
    );
    expect(Math.max(...overflow)).toBeLessThanOrEqual(LAYOUT_TOLERANCE);
  };
  await checkRows(1280);
  await checkRows(360);
  await rows.first().locator(".pr-commit-sha").click();
  await expect(page).toHaveURL(/\/commits\/1{40}/);
});

test("outline shows signatures, lazily expands one body and jumps into the same diff", async ({
  page,
}) => {
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewSupport(page);
  const path = "src/long.ts";
  let requests = 0;
  const plain = sourcePresentation("TypeScript", []);
  await page.route("**/api/file?**", (route) => {
    requests++;
    return fulfillJson(route, {
      oldText: "",
      newText: "function load() {\n  return 42;\n}\nconst hidden = true;",
      presentation: { old: plain, new: plain },
    });
  });
  await page.route("**/api/analysis?**", (route) =>
    fulfillJson(route, {
      files: [],
      moves: [],
      navigation: {
        edits: [],
        references: {},
        groups: [],
        symbols: [
          {
            name: "load",
            label: "load",
            kind: "Function",
            location: { path, side: "New", line: 1 },
            signals: [],
            declaration: {
              header: "function load()",
              previous: "function load(arg)",
              firstLine: 1,
              lastLine: 3,
            },
          },
        ],
      },
    }),
  );
  await page.setViewportSize({ width: 360, height: 720 });
  await page.goto("/example/hunker/pull/42/outline");
  await expect(page.locator(".decl-before")).toContainText("load(arg)");
  await expect(page.locator(".decl-after")).toContainText("load()");
  await expect(page.locator(".diff-panel")).toHaveCount(0);
  expect(requests).toBe(0);
  const expand = page.getByRole("button", { name: "Expand load" });
  await expand.click();
  await expect(page.locator(".outline-code")).toContainText("return 42;");
  await expect(page.locator(".outline-code")).not.toContainText("hidden");
  await expectNoHorizontalOverflow(page);
  await page.getByRole("button", { name: "Collapse all" }).click();
  await expand.click();
  await expect(page.locator(".outline-code")).toBeVisible();
  expect(requests).toBe(1);
  await page.getByRole("button", { name: "View diff for load" }).click();
  await expect(page).toHaveURL(new RegExp(diffAnchor(path) + "R1$"));
  await page.goBack();
  await expect(page.locator(".outline-code")).toBeVisible();
  await page.keyboard.press("h");
  await expect(page).toHaveURL(/\/highlights$/);
  await page.keyboard.press("Shift+KeyO");
  await expect(page).toHaveURL(/\/outline$/);
});

test("local highlights start on model selection on a standalone commit and keep their code targets", async ({
  page,
}) => {
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);
  const submitted = deferred();
  const complete = deferred();
  const path = "src/other.ts";
  await page.route("**/api/highlights?**", async (route) => {
    const request = route.request();
    expect(request.method()).toBe("POST");
    expect(request.postDataJSON()).toEqual({ model: "qwen3.5:4b" });
    expect(new URL(request.url()).searchParams.get("headOid")).toBe(headOid);
    submitted.resolve();
    await complete.promise;
    await fulfillJson(route, {
      eligible: 12,
      sampled: 3,
      items: [
        {
          label: "check",
          location: { path, side: "New", line: 1 },
          change: "return true;",
          summary: "Missing input now returns true.",
        },
      ],
    });
  });
  await page.goto("/example/hunker/commit/" + headOid);
  await expect(page.locator(".diff-panel")).toBeVisible();
  await page.keyboard.press("h");
  await page.getByRole("button", { name: "AI", exact: true }).click();
  await expect(page).toHaveURL(/\?view=highlights\/ai$/);
  const selector = page.getByLabel("Local AI highlights");
  await expect(selector).toHaveValue("off");
  await expect(page.locator(".highlight-generate")).toHaveCount(0);
  await selector.selectOption("qwen3.5:4b");
  await submitted.promise;
  await expect(selector).toBeDisabled();
  await expect(page.locator(".highlight-generate")).toBeDisabled();
  complete.resolve();
  await expect(page.locator(".highlight-ai")).toContainText("3 of 12");
  await page.setViewportSize({ width: 360, height: 720 });
  await expectNoHorizontalOverflow(page);
  await page.getByRole("button", { name: /Missing input now/ }).click();
  await expect(page).toHaveURL(new RegExp(diffAnchor(path) + "R1$"));
  await page.goBack();
  await expect(page.locator(".highlight-summary")).toHaveText(
    "Missing input now returns true.",
  );
  await selector.selectOption("off");
  await expect(page.locator(".highlight-summary")).toHaveCount(0);
});

test("submits an inline comment with Ctrl+Enter", async ({ page }) => {
  await page.route("**/api/diff?**", (route) =>
    fulfillJson(route, reviewResponse),
  );
  await mockReviewAnalysis(page);
  await page.route("**/api/reviews/comment", (route) =>
    fulfillJson(route, {
      comment: reviewComment(92, "Shorter, please."),
    }),
  );
  await page.goto("/example/hunker/pull/42/files/src/long.ts");
  await page.locator(".split-cell.right .comment-trigger").first().click();
  const composer = page.getByPlaceholder("Leave a review comment on GitHub…");
  await composer.fill("Shorter, please.");
  const posted = page.waitForRequest("**/api/reviews/comment");
  await composer.press("Control+Enter");
  expect((await posted).postDataJSON()).toMatchObject({
    body: "Shorter, please.",
  });
  await expect(page.locator(".github-review-thread")).toContainText(
    "Shorter, please.",
  );
});

async function mockRepository(page: Page) {
  await page.route("**/api/repository/files?**", (route) =>
    fulfillJson(route, {
      files: [
        { path: "src/nested/greet.ts", size: 33 },
        { path: "README.md", size: 10 },
      ],
    }),
  );
  await page.route("**/api/repository/file?**", (route) =>
    fulfillJson(route, {
      path: "src/nested/greet.ts",
      content:
        'export function greeting() {\n  const value = "hello";\n  return value;\n}\n',
      truncated: false,
      presentation: sourcePresentation(
        "TypeScript",
        [
          { line: 1, startCharacter: 0, endCharacter: 6, kind: "keyword" },
          { line: 1, startCharacter: 7, endCharacter: 15, kind: "keyword" },
          { line: 1, startCharacter: 16, endCharacter: 24, kind: "function" },
          { line: 2, startCharacter: 2, endCharacter: 7, kind: "keyword" },
          { line: 2, startCharacter: 16, endCharacter: 23, kind: "string" },
          { line: 3, startCharacter: 2, endCharacter: 8, kind: "keyword" },
        ],
        [
          {
            id: "function:1:4:greeting",
            kind: "function",
            label: "greeting",
            startLine: 1,
            endLine: 4,
          },
        ],
      ),
    }),
  );
  await page.route("**/api/repository/commits?**", (route) =>
    fulfillJson(route, {
      ref: headOid,
      history: "complete",
      commits: [
        {
          sha: "1111111111111111111111111111111111111111",
          parents: [],
          authorName: "Mohamed Elsharnouby",
          authorEmail: "mohamed@example.com",
          authoredAt: Date.parse("2026-08-07T12:00:00-04:00"),
          subject: "Keep repository commit rows compact",
        },
        {
          sha: "2222222222222222222222222222222222222222",
          parents: ["1111111111111111111111111111111111111111"],
          authorName: "Hunker Agent",
          authorEmail: "agent@example.com",
          authoredAt: Date.parse("2026-08-07T11:00:00-04:00"),
          subject: "Add repository commit view",
        },
      ],
    }),
  );
  await page.route("**/api/repository/source-control?**", (route) =>
    fulfillJson(route, {
      status: {
        path: "/Users/example/src/hunker",
        checkout: {
          _tag: "TrackingBranch",
          name: "main",
          oid: headOid,
          upstream: "origin/main",
          ahead: 0,
          behind: 0,
        },
        branches: [{ name: "main", presence: "both" }],
        changes: { staged: 0, unstaged: 0, untracked: 0 },
        remote: { _tag: "Current", checkedAt: 1 },
      },
    }),
  );
}

async function mockReviewAnalysis(page: Page) {
  await page.route("**/api/analysis?**", fulfillReviewAnalysis);
  await mockReviewSupport(page);
}

function fulfillReviewAnalysis(route: Route) {
  const file = (path: string) => ({
    path,
    semantic: {
      _tag: "Skipped",
      reason: "Fixture uses patch fallback.",
    },
    syntax: {
      _tag: "Complete",
      value: {
        old: sourcePresentation("TypeScript", [
          {
            line: 1,
            startCharacter: 13,
            endCharacter: path === "src/long.ts" ? 24 : 18,
            kind: "variable",
          },
        ]),
        new: sourcePresentation("TypeScript", [
          {
            line: 1,
            startCharacter: 0,
            endCharacter: 6,
            kind: "keyword",
          },
          {
            line: 1,
            startCharacter: 13,
            endCharacter: path === "src/long.ts" ? 24 : 18,
            kind: "variable",
          },
        ]),
      },
    },
    wordDiff: {
      _tag: "Complete",
      value:
        path === "src/long.ts"
          ? { old: [], new: [{ line: 1, ranges: [{ start: 0, end: 6 }] }] }
          : { old: [], new: [] },
    },
    hunks: { _tag: "Complete", value: [] },
    dependencies: {
      _tag: "Skipped",
      reason: "This file is not a lockfile Hunker can read.",
    },
  });
  return fulfillJson(route, {
    files: [file("src/long.ts"), file("src/other.ts")],
    navigation: { edits: [], symbols: [], references: {}, groups: [] },
    moves: [],
  });
}

async function mockReviewSupport(page: Page) {
  await page.route("**/api/reviews?**", (route) =>
    fulfillJson(route, { comments: [] }),
  );
  await page.route("**/api/commits?**", (route) =>
    fulfillJson(route, { commits: [] }),
  );
  await page.route("**/api/revision?**", (route) =>
    fulfillJson(route, { source: "github" }),
  );
}

function sourcePresentation(
  language: string,
  highlights: HighlightSpan[],
  folds: FoldRegion[] = [],
) {
  return {
    _tag: "Complete",
    value: { language, highlights, folds },
  };
}
