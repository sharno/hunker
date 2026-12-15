import { execFileSync } from "node:child_process";
import { expect, test, type Page } from "@playwright/test";

import { buildFixture, checkout, e2ePort, needleLine } from "./e2e/fixture";

// Isolate the public release check from the offline Git fixture.
test.beforeEach(async ({ page }) => {
  await page.route("**/api/updates", (route) => route.abort());
});

test("the updater rejects cross-origin install requests", async ({
  request,
}) => {
  const response = await request.post("/api/updates", {
    headers: { Origin: "https://example.com" },
    data: { version: "100.0.0" },
  });
  expect(response.status()).toBe(400);
});

// Git operations are not mocked: the real Rust server reads a real Git checkout,
// and the Elm decoders read its real responses. Tests run in order because
// pulling and switching branches change the checkout.
test.use({ baseURL: `http://localhost:${e2ePort}` });
test.describe.configure({ mode: "serial" });
test.beforeAll(() => buildFixture());

/** The bottom edge of everything pinned to the top of the viewport. */
function stickyBottom(page: Page): Promise<number> {
  return page.evaluate(() =>
    Math.max(
      0,
      ...[...document.querySelectorAll("body *")]
        .filter((element) =>
          ["sticky", "fixed"].includes(getComputedStyle(element).position),
        )
        .map((element) => element.getBoundingClientRect())
        .filter((rect) => rect.top <= 1 && rect.height < window.innerHeight / 2)
        .map((rect) => rect.bottom),
    ),
  );
}

test("lists the checkout and opens a highlighted file from its collapsed tree", async ({
  page,
}) => {
  await page.goto("/");
  const repository = page.getByRole("link", { name: /acme\/widgets/ });
  await expect(repository).toContainText(checkout);
  await repository.click();
  await expect(page).toHaveURL(/\/acme\/widgets\/tree\/main$/);

  const tree = page.locator(".repository-file-sidebar");
  await expect(tree.getByRole("button", { name: /lib\.rs/ })).toHaveCount(0);
  await tree.locator(".folder-row", { hasText: "src" }).click();
  await tree.getByRole("button", { name: /lib\.rs/ }).click();

  await expect(page).toHaveURL(/\/acme\/widgets\/blob\/main\/src\/lib\.rs$/);
  const file = page.locator(".repository-file-view");
  await expect(file).toContainText("pub fn greeting()");
  await expect(file.locator(".syntax-keyword").first()).toHaveText("pub");
});

test("renders TSX and interpolated expressions at Unicode character offsets", async ({
  page,
}) => {
  await page.goto("/acme/widgets/blob/main/src/label.tsx");
  const file = page.locator(".repository-file-view");
  await expect(file.locator("#L1 .syntax-function")).toHaveText("Label");
  await expect(file.locator("#L1 .syntax-type")).toHaveText("User");
  const line = file.locator("#L2 .line-code");
  await expect(line).toHaveText(
    "  const greeting = `👋 ${user.name.trim()}`; // display name",
  );
  await expect(line.locator(".syntax-comment")).toHaveText("// display name");
  await expect(line.locator(".syntax-property")).toHaveText("name");
  await expect(line.locator(".syntax-function[data-identifier]")).toHaveText(
    "trim",
  );
  await expect(line.locator(".syntax-operator").first()).toHaveCSS(
    "color",
    "rgb(207, 34, 46)",
  );
  await expect(file.locator("#L3 .syntax-tag")).toHaveText(["span", "span"]);
  await expect(file.locator("#L3 .syntax-attribute")).toHaveText("title");
  await expect(file.locator("#L3 .syntax-string")).toHaveText('"Profile"');
});

test("modifier-click resolves local and imported names at a pinned revision", async ({
  page,
}) => {
  const oid = execFileSync("git", ["rev-parse", "HEAD~1"], {
    cwd: checkout,
    encoding: "utf8",
  }).trim();
  await page.goto(`/acme/widgets/blob/${oid}/src/lib.rs`);
  const file = page.locator(".repository-file-view");
  await expect(file).toContainText("pub fn find");
  await expect(file).not.toContainText("greeting");
  await file
    .locator("#L8 [data-identifier]")
    .filter({ hasText: "widgets" })
    .click({ modifiers: ["ControlOrMeta"] });
  await expect(page).toHaveURL(new RegExp(`/blob/${oid}/src/lib.rs#L7$`));
  await page.goBack();
  await expect(page).toHaveURL(/lib\.rs#L8$/);
  await file
    .locator("#L12 [data-identifier]")
    .filter({ hasText: "LINE_75" })
    .click({ modifiers: ["ControlOrMeta"] });
  await expect(page).toHaveURL(new RegExp(`/blob/${oid}/src/long.rs#L75$`));
  await expect(page.locator(".source-line.is-target")).toContainText(
    "const LINE_75",
  );
  await page.goBack();
  await expect(page).toHaveURL(/lib\.rs#L12$/);
});

test("opens a content search hit at its line below the sticky bars", async ({
  page,
}) => {
  await page.goto("/acme/widgets/tree/main?q=needle");
  const hit = page.locator(".repository-search-match", {
    hasText: "src/long.rs",
  });
  await expect(hit.locator("mark").first()).toHaveText(/needle/i);
  await page.addStyleTag({
    content: "[data-jump]::after { animation-play-state: paused !important; }",
  });
  await hit.click();

  await expect(page).toHaveURL(
    new RegExp(`/blob/main/src/long\\.rs\\?q=needle#L${needleLine}$`),
  );
  const target = page.locator(".source-line.is-target");
  await expect(target).toHaveAttribute("data-jump", "");
  await expect(target).toContainText("NEEDLE_LINE");
  await expect(target).toBeInViewport();
  const top = await target.evaluate((line) => line.getBoundingClientRect().top);
  expect(top).toBeGreaterThanOrEqual((await stickyBottom(page)) - 1);
});

test("preserves GitHub blob ranges through line clicks and Back", async ({
  page,
}) => {
  await page.goto("/acme/widgets/blob/main/src/long.rs#L50-L52");
  const selected = page.locator(".source-line.is-target");
  await expect(selected).toHaveCount(3);
  await expect(selected.first()).toBeInViewport();
  await selected.last().getByRole("link").click();
  await expect(selected).toHaveCount(1);
  await expect(page).toHaveURL(/#L52$/);
  await page.goBack();
  await expect(selected).toHaveCount(3);
});

test("fetches origin in the background and fast-forwards with Pull", async ({
  page,
}) => {
  await page.goto("/acme/widgets");
  // Opening reads local Git alone; the follow-up fetch finds origin's commit.
  const pull = page.getByRole("button", { name: "Pull 1 ↓" });
  await expect(pull).toBeEnabled();
  await pull.click();

  await expect(page.locator(".source-control-feedback")).toHaveText(
    "Pulled 1 commit.",
  );
  await expect(page.locator(".repository-file-sidebar")).toContainText(
    "CHANGELOG.md",
  );
  await expect(page.getByRole("button", { name: "Up to date" })).toBeDisabled();
});

test("switches to a local branch and reads its tree", async ({ page }) => {
  await page.goto("/acme/widgets");
  await page
    .getByLabel("Checked-out repository branch")
    .selectOption("feature/tabs");

  await expect(page.locator(".source-control-feedback")).toHaveText(
    "Switched to feature/tabs.",
  );
  await expect(page).toHaveURL(/\/acme\/widgets\/tree\/feature%2Ftabs$/);
  const tree = page.locator(".repository-file-sidebar");
  await tree.locator(".folder-row", { hasText: "src" }).click();
  await expect(tree).toContainText("tabs.rs");
  await expect(tree).not.toContainText("CHANGELOG.md");
});

test("lists the checked-out branch's commits newest first", async ({
  page,
}) => {
  await page.goto("/acme/widgets");
  await page.getByRole("button", { name: "Commits", exact: true }).click();

  await expect(page.locator(".repository-commit-row strong")).toHaveText([
    "Add tabs",
    "Add a greeting",
    "Add widgets",
  ]);
});

test("keeps the repository page and its controls inside a phone viewport", async ({
  page,
}) => {
  await page.setViewportSize({ width: 375, height: 812 });
  await page.goto("/acme/widgets/tree/feature%2Ftabs?q=needle");
  await expect(page.locator(".repository-search-match").first()).toBeVisible();

  await expect
    .poll(() =>
      page.evaluate(
        () => document.documentElement.scrollWidth - window.innerWidth,
      ),
    )
    .toBeLessThanOrEqual(1);
  await expect(page.locator(".source-control-pull")).toBeInViewport();
});
