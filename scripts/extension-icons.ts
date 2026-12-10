// Renders extension/icons/icon.svg into the PNG sizes Chrome and the Chrome
// Web Store ask for. Run after editing the SVG: bun scripts/extension-icons.ts
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

import { chromium } from "@playwright/test";

const directory = fileURLToPath(new URL("../extension/icons", import.meta.url));
const svg = readFileSync(join(directory, "icon.svg"), "utf8");
const sizes = [16, 32, 48, 128] as const;

const browser = await chromium.launch();
try {
  await Promise.all(
    sizes.map(async (size) => {
      const page = await browser.newPage({
        viewport: { width: size, height: size },
      });
      await page.setContent(
        `<style>html,body{margin:0;background:transparent}svg{display:block;width:${size}px;height:${size}px}</style>${svg}`,
      );
      await page.screenshot({
        path: join(directory, `icon-${size}.png`),
        omitBackground: true,
      });
      await page.close();
    }),
  );
} finally {
  await browser.close();
}
