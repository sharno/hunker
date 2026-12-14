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
function stickyHeight() {
  return Array.from(
    document.querySelectorAll(".app-bar, .compact-review-toolbar"),
  )
    .filter((bar) => getComputedStyle(bar).position === "sticky")
    .reduce((total, bar) => total + bar.getBoundingClientRect().height, 0);
}

// Chunks using content-visibility can change size after the first placement.
// Read and write within one frame, and cancel the entire chain on a new jump.
// A reader who moved the page between frames always wins.
function alignJump(id, remaining, placed) {
  const anchor = document.getElementById(id);
  if (!anchor || (placed !== undefined && scrollY !== placed)) return;
  const delta = anchor.getBoundingClientRect().top - stickyHeight() - 12;
  if (Math.abs(delta) < 1) return;
  window.scrollBy({ top: delta, behavior: "instant" });
  const position = scrollY;
  if (remaining > 0 && position !== placed) {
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
