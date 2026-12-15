// Elm cannot size sticky scroll regions from their visible top without
// routing every scroll event through its update loop, so this measures them
// in the browser and exposes the result as a CSS variable.
let viewportScrollRegionFrame;
const sizeViewportScrollRegions = () => {
  viewportScrollRegionFrame = undefined;
  document
    .querySelectorAll("[data-viewport-scroll-region]")
    .forEach((region) => {
      const visibleTop = Math.max(0, region.getBoundingClientRect().top);
      region.style.setProperty(
        "--viewport-scroll-region-top",
        `${visibleTop}px`,
      );
    });
};
const scheduleViewportScrollRegionSize = () => {
  if (viewportScrollRegionFrame === undefined) {
    viewportScrollRegionFrame = requestAnimationFrame(
      sizeViewportScrollRegions,
    );
  }
};

addEventListener("scroll", scheduleViewportScrollRegionSize, { passive: true });
addEventListener("resize", scheduleViewportScrollRegionSize, { passive: true });
new MutationObserver(scheduleViewportScrollRegionSize).observe(document.body, {
  childList: true,
  subtree: true,
});
scheduleViewportScrollRegionSize();

const jumpMargin = 12;

// Only measure the panels along the search path, even on very large PRs.
// A short final file may never reach the toolbar before the page ends.
function visiblePanel(panels, top) {
  const atEnd =
    scrollY > 0 &&
    scrollY + innerHeight >= document.documentElement.scrollHeight - 1;
  let first = 0;
  let last = panels.length - 1;
  if (atEnd) return panels[last];
  while (first < last) {
    const middle = Math.ceil((first + last) / 2);
    if (panels[middle].getBoundingClientRect().top <= top + jumpMargin) {
      first = middle;
    } else {
      last = middle - 1;
    }
  }
  return panels[first];
}

// Move only the tree's own scrollbar. scrollIntoView can move the diff too.
function revealTreeRow() {
  const tree = document.querySelector(".file-sidebar-tree");
  const row = tree?.querySelector(".file-row.is-active");
  if (!row) return;
  const bounds = tree.getBoundingClientRect();
  const { top, bottom } = row.getBoundingClientRect();
  if (top < bounds.top) tree.scrollTop += top - bounds.top;
  else if (bottom > bounds.bottom) tree.scrollTop += bottom - bounds.bottom;
}

let jumpPosition;
function followScroll() {
  // A jump can land with another file at the top when scrolling is clamped.
  // Resume tracking as soon as the reader moves away from that position.
  if (jumpFrame !== undefined || scrollY === jumpPosition) return;
  jumpPosition = undefined;
  const panels = document.querySelector(".review-diffs.full-diff")?.children;
  const toolbar = document.querySelector(".compact-review-toolbar");
  if (!toolbar || !panels?.length) return;
  const top = toolbar.getBoundingClientRect().bottom;
  const panel = visiblePanel(panels, top);
  if (!panel.matches('.diff-panel[aria-current="false"]')) return;
  const bounds = panel.getBoundingClientRect();
  if (bounds.bottom <= top || bounds.top >= innerHeight) return;
  panel.dispatchEvent(new CustomEvent("hunker-visible-file"));
  requestAnimationFrame(revealTreeRow);
}

addEventListener("scroll", followScroll, { passive: true });

function jumpTarget(id) {
  const anchor = document.getElementById(id);
  // Unified context lines put the old-side anchor in the gutter.
  if (anchor?.matches(".line-number")) return anchor.parentElement;
  if (anchor?.matches(".diff-panel"))
    return anchor.querySelector(".diff-file-header");
  return anchor;
}

// Measure the bars that will stick after the jump, even when the page
// header still separates them. The mobile app bar scrolls out of view.
function stickyHeight(anchor) {
  const bars = Array.from(
    document.querySelectorAll(".app-bar, .compact-review-toolbar"),
  )
    .filter((bar) => getComputedStyle(bar).position === "sticky")
    .reduce((total, bar) => total + bar.getBoundingClientRect().height, 0);
  // Only jumps inside a file need room for its (possibly wrapped) header.
  // A jump to the panel itself already includes the header.
  const header = anchor.parentElement
    ?.closest(".diff-panel")
    ?.querySelector(".diff-file-header");
  return bars + (header?.getBoundingClientRect().height ?? 0);
}

// Chunks using content-visibility can change size after the first placement.
// Read and write within one frame, and cancel the entire chain on a new jump.
// A reader who moved the page between frames always wins.
function alignJump(id, remaining, placed) {
  jumpFrame = undefined;
  const anchor = document.getElementById(id);
  if (!anchor) return;
  if (placed !== undefined && scrollY !== placed) {
    followScroll();
    return;
  }
  const top = stickyHeight(anchor) + jumpMargin;
  const line = anchor.getBoundingClientRect();
  // A symbol can start several lines into a hunk. Keep its badges in view
  // whenever the header and the requested line fit together.
  const header = anchor
    .closest(".diff-hunk")
    ?.querySelector(".hunk-header:has(.signal)");
  const heading = header?.getBoundingClientRect();
  const includeHeader =
    heading && line.bottom - heading.top <= window.innerHeight - top - 48;
  const delta = (includeHeader ? heading.top : line.top) - top;
  if (Math.abs(delta) >= 1)
    window.scrollBy({ top: delta, behavior: "instant" });
  const position = scrollY;
  jumpPosition = position;
  if (remaining > 0 && (includeHeader || position !== placed)) {
    jumpFrame = requestAnimationFrame(() =>
      alignJump(id, remaining - 1, position),
    );
  }
}

// Elm schedules the destination's render before dispatching the scroll.
// Only the latest jump in a frame should paint, even on a repeated anchor.
let jumpFrame;
// Keep the id only. A navigation can detach a large review before animationend.
let lastJumpId;
export function highlightJump(id) {
  cancelAnimationFrame(jumpFrame);
  jumpFrame = requestAnimationFrame(() => {
    jumpFrame = requestAnimationFrame(() => alignJump(id, 5));
    revealTreeRow();
    const target = jumpTarget(id);
    const previous = lastJumpId && jumpTarget(lastJumpId);
    if (target === previous && target?.hasAttribute("data-jump")) {
      // The pseudo-element's animation belongs to the target's subtree.
      const highlight = target
        .getAnimations({ subtree: true })
        .find((animation) => animation.animationName === "jump-highlight");
      if (highlight) highlight.currentTime = 0;
      return;
    }
    previous?.removeAttribute("data-jump");
    lastJumpId = id;
    target?.setAttribute("data-jump", "");
  });
}

document.addEventListener("animationend", (event) => {
  if (event.animationName === "jump-highlight") {
    event.target.removeAttribute("data-jump");
  }
});

// Elm owns the commands. Cancel the browser's competing address bar / print
// shortcuts synchronously, even when the document body has focus.
document.documentElement.toggleAttribute(
  "data-mac",
  /Mac/.test(navigator.platform),
);
document.addEventListener("keydown", (event) => {
  if (event.altKey || event.isComposing || event.metaKey === event.ctrlKey)
    return;
  if (event.key.toLowerCase() === (event.shiftKey ? "p" : "k")) {
    event.preventDefault();
  }
});

// Native modal focus isolation and scroll the active descendant into view
// without moving focus away from the search field.
customElements.define(
  "hunker-modal",
  class extends HTMLElement {
    connectedCallback() {
      this.previous = document.activeElement;
      const dialog = this.querySelector("dialog");
      dialog.addEventListener("cancel", (event) => event.preventDefault());
      dialog.showModal();
      this.selection = new MutationObserver(() => {
        dialog
          .querySelector('[role="option"][aria-selected="true"]')
          ?.scrollIntoView({ block: "nearest" });
      });
      this.selection.observe(dialog, {
        subtree: true,
        attributes: true,
        attributeFilter: ["aria-selected"],
        childList: true,
      });
    }
    disconnectedCallback() {
      this.selection.disconnect();
      this.querySelector("dialog").close();
      this.previous?.focus({ preventScroll: true });
    }
  },
);

// A drag can cross many Elm chunks. Preview it locally and send only the
// completed gesture to Elm, which resolves the endpoints in the actual patch.
function samePatch(first, last) {
  return (
    last &&
    first.closest(".diff-panel") === last.closest(".diff-panel") &&
    first.dataset.reviewHunk === last.dataset.reviewHunk &&
    (!first.closest(".split-cell") ||
      first.dataset.reviewLine[0] === last.dataset.reviewLine[0])
  );
}

function selectLines(first, last) {
  const panel = first.closest(".diff-panel");
  panel.dispatchEvent(
    new CustomEvent(first === last ? "hunker-select" : "hunker-range", {
      detail: {
        first: first.dataset.reviewLine,
        last: last.dataset.reviewLine,
      },
    }),
  );
}

function plainPointer(event) {
  return (
    event.button === 0 && !event.altKey && !event.ctrlKey && !event.metaKey
  );
}

function consumeClick(event) {
  event.preventDefault();
  event.stopImmediatePropagation();
}

document.addEventListener(
  "click",
  (event) => {
    const end = event.target.closest("[data-review-line]");
    if (!end || !plainPointer(event)) return;
    const panel = end.closest(".diff-panel");
    const start = panel.dataset.rangeStart;
    if (event.shiftKey && start) {
      const first = panel.querySelector(
        '[data-review-line="' + CSS.escape(start) + '"]',
      );
      consumeClick(event);
      if (first && samePatch(first, end)) selectLines(first, end);
    } else if (!event.target.closest("button")) {
      // Keep the gutter still for the next Shift-click. Modified link clicks
      // and the native keyboard action on the + button continue to work.
      consumeClick(event);
      selectLines(end, end);
    }
  },
  true,
);

document.addEventListener("pointerdown", (down) => {
  const first = down.target.closest("[data-review-line]");
  if (!first || !plainPointer(down) || !down.isPrimary || down.shiftKey) return;
  const pointer = down.pointerId;
  const controller = new AbortController();
  const options = { signal: controller.signal };
  const cell = first.parentElement;
  const selector = cell.matches(".unified-line")
    ? ".unified-line"
    : cell.matches(".left")
      ? ".split-cell.left"
      : ".split-cell.right";
  const scope = first.closest(".split-lines, .unified-lines");
  let preview = [];
  let last = first;
  let dragged = false;

  function clear() {
    for (const row of preview) row.removeAttribute("data-range-preview");
    preview = [];
  }

  function endpoint(event) {
    const hovered = document.elementFromPoint(event.clientX, event.clientY);
    const row = hovered?.closest(selector);
    const gutter =
      hovered?.closest("[data-review-line]") ??
      row?.querySelector(":scope > [data-review-line]");
    return samePatch(first, gutter) ? gutter : null;
  }

  function move(event) {
    if (event.pointerId !== pointer) return;
    const next = endpoint(event);
    if (last === next) return;
    last = next;
    dragged = true;
    clear();
    if (!last) return;
    const other = last.parentElement;
    const backwards =
      cell.compareDocumentPosition(other) & Node.DOCUMENT_POSITION_PRECEDING;
    const range = document.createRange();
    range.setStartBefore(backwards ? other : cell);
    range.setEndAfter(backwards ? cell : other);
    preview = Array.from(scope.children)
      .filter((chunk) => range.intersectsNode(chunk))
      .flatMap((chunk) => Array.from(chunk.querySelectorAll(selector)))
      .filter((row) => range.intersectsNode(row));
    for (const row of preview) row.setAttribute("data-range-preview", "");
  }

  function cancel() {
    controller.abort();
    clear();
    if (down.target.hasPointerCapture(pointer))
      down.target.releasePointerCapture(pointer);
  }

  down.target.setPointerCapture(pointer);
  window.addEventListener("pointermove", move, options);
  window.addEventListener("pointercancel", cancel, options);
  window.addEventListener("blur", cancel, options);
  window.addEventListener(
    "keydown",
    (event) => {
      if (event.key === "Escape") cancel();
    },
    options,
  );
  window.addEventListener(
    "pointerup",
    (event) => {
      if (event.pointerId !== pointer) return;
      cancel();
      if (!dragged) return;
      // A captured drag also synthesizes a click on the starting button.
      // Swallow that click before the normal single-line handler can replace
      // the newly opened range. Never swallow a later keyboard or mouse click.
      const stop = new AbortController();
      window.addEventListener(
        "click",
        (click) => {
          if (click.detail !== 0) consumeClick(click);
          stop.abort();
        },
        { capture: true, signal: stop.signal },
      );
      window.addEventListener("pointerdown", () => stop.abort(), {
        once: true,
        signal: stop.signal,
      });
      const end = endpoint(event);
      if (end && first !== end) selectLines(first, end);
    },
    options,
  );
});

// CSS has no modifier-key selector. Only change the cursor and underline
// here. Elm owns clicks, lookup state and browser history.
function showDefinitionModifier(event) {
  document.documentElement.classList.toggle(
    "definition-modifier",
    event.metaKey || event.ctrlKey,
  );
}
addEventListener("keydown", showDefinitionModifier);
addEventListener("keyup", showDefinitionModifier);
addEventListener("pointerover", showDefinitionModifier);
addEventListener("blur", () =>
  document.documentElement.classList.remove("definition-modifier"),
);
