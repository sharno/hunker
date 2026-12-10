# Chrome Web Store listing

Every release attaches `hunker-extension-vX.Y.Z.zip`, built from `extension/`.
Upload that zip in the
[Chrome Web Store developer dashboard](https://chrome.google.com/webstore/devconsole)
(**Package → Upload new package**), then submit it for review.

## Store listing

- **Name:** Hunker
- **Summary:** Open GitHub pull requests, commits, and comparisons in your local
  Hunker.
- **Category:** Developer Tools
- **Icon:** `extension/icons/icon-128.png`
- **Screenshots (1280×800):** `docs/screenshots/store-*.png`
- **Homepage:** https://github.com/sharno/hunker
- **Description:**

  > Hunker is a fast local pull-request reviewer with syntax-aware, semantic
  > diffs. This extension sends GitHub pull requests, commits, and comparisons
  > to the Hunker running on your machine (`brew install sharno/tap/hunker`).
  >
  > It redirects only while Hunker answers on its local port, so GitHub works as
  > usual when Hunker is stopped. Links you follow inside GitHub or Hunker stay
  > where they are. The popup opens the current GitHub page in Hunker, chooses
  > which pages redirect, and sets the port.

## Privacy practices

- **Single purpose:** open GitHub review pages in the user's locally running
  Hunker.
- **declarativeNetRequest:** redirects matching github.com navigations to
  `http://127.0.0.1:<port>`.
- **storage:** keeps the chosen redirect scope and port.
- **alarms:** re-checks every 30 seconds whether Hunker is running, so redirects
  turn off when it stops.
- **Host permission `https://github.com/*`:** the redirect rules match GitHub
  pages.
- **Host permission `http://127.0.0.1/*`:** reads `/api/about` to confirm the
  local server is Hunker.
- **Remote code:** none.
- **Data collection:** none. The extension sends nothing anywhere except
  requests to the user's own machine.

## After the first approval

Put the store link in `README.md` in place of the Load-unpacked steps.
