// Captures the README and Chrome Web Store screenshots from a running Hunker.
// Start one with its own settings so your saved preferences stay out of the
// images, then run this script against it:
//   HUNKER_PORT=5191 HUNKER_CONFIG_FILE=$(mktemp -d)/settings.json bun run start
//   bun scripts/readme-screenshots.ts http://127.0.0.1:5191
import { join } from "node:path";
import { fileURLToPath } from "node:url";

import { type Browser, chromium } from "@playwright/test";

const base = process.argv[2] ?? "http://127.0.0.1:5191";
const output = fileURLToPath(new URL("../docs/screenshots", import.meta.url));
const pull = "/astral-sh/uv/pull/23628/files/crates/uv-distribution/src/source";

interface Shot {
  readonly name: string;
  readonly path: string;
  // An added file is all right-hand side, so it reads better unified.
  readonly layout: "split" | "unified";
  // The element scrolled to the top of the viewport, and how far above it to
  // leave room for the sticky review toolbar.
  readonly focus: { readonly selector: string; readonly index: number };
  readonly offset: number;
}

const shots: readonly Shot[] = [
  {
    name: "review",
    path: `${pull}/mod.rs`,
    layout: "split",
    focus: { selector: ".diff-hunk", index: 1 },
    offset: 120,
  },
  {
    name: "semantic",
    path: `${pull}/local_source.rs`,
    layout: "split",
    focus: { selector: ".diff-panel", index: 0 },
    offset: 300,
  },
  {
    name: "conversation",
    path: `${pull}/local_source.rs`,
    layout: "unified",
    focus: { selector: ".inline-review-threads", index: 0 },
    offset: 420,
  },
];

const formats = [
  {
    prefix: "",
    viewport: { width: 1600, height: 1000 },
    deviceScaleFactor: 2,
  },
  // The Chrome Web Store accepts exactly 1280×800.
  {
    prefix: "store-",
    viewport: { width: 1280, height: 800 },
    deviceScaleFactor: 1,
  },
] as const;

const isSettingsDocument = (
  value: unknown,
): value is { readonly settings: object } =>
  typeof value === "object" &&
  value !== null &&
  "settings" in value &&
  typeof value.settings === "object" &&
  value.settings !== null;

const capture = async (
  browser: Browser,
  format: (typeof formats)[number],
  shot: Shot,
) => {
  const page = await browser.newPage({
    viewport: format.viewport,
    deviceScaleFactor: format.deviceScaleFactor,
  });
  // Shots run in parallel, so each sets its layout on its own page instead
  // of saving it on the server.
  await page.route("**/api/settings", async (route) => {
    const response = await route.fetch();
    const document: unknown = await response.json();
    if (!isSettingsDocument(document))
      throw new Error("Hunker returned an unexpected settings document");
    await route.fulfill({
      response,
      json: {
        ...document,
        settings: { ...document.settings, viewMode: shot.layout },
      },
    });
  });
  await page.goto(`${base}${shot.path}`);
  // The semantic banner arrives with the analysis snapshot, after the diff.
  await page.locator(".semantic-banner").first().waitFor();
  await page
    .locator(shot.focus.selector)
    .nth(shot.focus.index)
    .evaluate((element, offset) => {
      element.scrollIntoView({ block: "start" });
      window.scrollBy(0, -offset);
    }, shot.offset);
  await page.mouse.move(0, 0);
  await page.screenshot({
    path: join(output, `${format.prefix}${shot.name}.png`),
  });
  await page.close();
};

const browser = await chromium.launch();
try {
  await Promise.all(
    formats.flatMap((format) =>
      shots.map((shot) => capture(browser, format, shot)),
    ),
  );
} finally {
  await browser.close();
}
