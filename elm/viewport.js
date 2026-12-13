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

// Elm schedules the destination's render before dispatching the scroll.
// Only the latest jump in a frame should paint, even on a repeated anchor.
let jumpFrame;
// Keep the id only. A navigation can detach a large review before animationend.
let lastJumpId;
export function highlightJump(id) {
  cancelAnimationFrame(jumpFrame);
  jumpFrame = requestAnimationFrame(() => {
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
