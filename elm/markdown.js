// Elm owns the source. The element owns its rendered children, including
// native disclosure state, until that source actually changes.
const markdownOptions = {
  RETURN_DOM_FRAGMENT: true,
  ALLOW_DATA_ATTR: false,
  ALLOW_ARIA_ATTR: false,
  ALLOWED_TAGS: [
    "a",
    "abbr",
    "address",
    "b",
    "bdi",
    "bdo",
    "blockquote",
    "br",
    "cite",
    "code",
    "dd",
    "del",
    "details",
    "div",
    "dl",
    "dt",
    "em",
    "figcaption",
    "figure",
    "h1",
    "h2",
    "h3",
    "h4",
    "h5",
    "h6",
    "hr",
    "i",
    "img",
    "input",
    "ins",
    "kbd",
    "li",
    "mark",
    "ol",
    "p",
    "path",
    "picture",
    "pre",
    "q",
    "rp",
    "rt",
    "ruby",
    "s",
    "samp",
    "section",
    "small",
    "span",
    "strike",
    "strong",
    "sub",
    "summary",
    "sup",
    "svg",
    "table",
    "tbody",
    "td",
    "th",
    "thead",
    "time",
    "tr",
    "tt",
    "u",
    "ul",
    "var",
    "wbr",
  ],
  ALLOWED_ATTR: [
    "align",
    "alt",
    "checked",
    "class",
    "colspan",
    "d",
    "dir",
    "height",
    "href",
    "id",
    // GitHub marks diagram sources with `pre lang="mermaid"`.
    "lang",
    "open",
    "rowspan",
    "src",
    "start",
    "title",
    "viewbox",
    "width",
  ],
};

// Only GitHub's presentation classes survive. Never let a comment borrow
// Hunker's controls, IDs or layout, even if the upstream renderer changes.
const presentation =
  /^(markdown-alert(-note|-tip|-warning|-important|-caution|-title)?|task-list-item|user-mention|issue-link|contains-task-list|footnotes)$/;

// Mermaid is several megabytes, so load it once, on the first diagram.
let mermaidLoad;
const loadMermaid = () =>
  (mermaidLoad ??= new Promise((resolve, reject) => {
    const script = document.createElement("script");
    script.src = "/assets/mermaid.js";
    script.onload = () => {
      globalThis.mermaid.initialize({
        startOnLoad: false,
        securityLevel: "strict",
        suppressErrorRendering: true,
        theme: "neutral",
        // An <img> SVG draws no HTML labels from foreignObject reliably.
        htmlLabels: false,
      });
      resolve(globalThis.mermaid);
    };
    script.onerror = () => {
      mermaidLoad = undefined;
      reject(new Error("Could not load the diagram renderer."));
    };
    document.head.append(script);
  }));

let diagrams = 0;

// Mermaid sizes its SVG to its container (`width="100%"`), which an <img>
// does not have. Give the image its drawing size so CSS can shrink it to fit.
const withIntrinsicSize = (svg) => {
  const root = new DOMParser().parseFromString(
    svg,
    "image/svg+xml",
  ).documentElement;
  const [, , width, height] = (root.getAttribute("viewBox") ?? "")
    .trim()
    .split(/[\s,]+/)
    .map(Number);
  if (!(width > 0 && height > 0)) return svg;
  root.setAttribute("width", String(width));
  root.setAttribute("height", String(height));
  root.style.removeProperty("max-width");
  return new XMLSerializer().serializeToString(root);
};

// GitHub's HTML carries the diagram source and expects its own viewer to draw
// it. Show the source until Mermaid draws it, and keep it with a note if that
// fails. The SVG goes in an <img>, where none of its markup can run or style
// the page, so it needs no second sanitizer.
const renderMermaid = (pre) => {
  const source = pre.textContent;
  const figure = document.createElement("figure");
  figure.className = "markdown-mermaid";
  const raw = document.createElement("pre");
  raw.textContent = source;
  figure.append(raw);
  (pre.closest("section") ?? pre).replaceWith(figure);
  loadMermaid()
    .then((mermaid) => mermaid.render("hunker-mermaid-" + ++diagrams, source))
    .then(({ svg }) => {
      const image = document.createElement("img");
      image.alt = source;
      image.src =
        "data:image/svg+xml;charset=utf-8," +
        encodeURIComponent(withIntrinsicSize(svg));
      figure.replaceChildren(image);
    })
    .catch((error) => {
      const note = document.createElement("figcaption");
      note.textContent =
        "Unable to render the diagram: " + (error?.message ?? String(error));
      figure.append(note);
    });
};

class HunkerMarkdown extends HTMLElement {
  set markdown(html) {
    const content = DOMPurify.sanitize(html, markdownOptions);
    for (const element of content.querySelectorAll("[id]")) {
      if (!element.id.startsWith("user-content-"))
        element.removeAttribute("id");
    }
    for (const element of content.querySelectorAll("[class]")) {
      const classes = Array.from(element.classList);
      element.removeAttribute("class");
      element.classList.add(
        ...classes.filter((name) => presentation.test(name)),
      );
      const language = classes
        .find((name) => name.startsWith("highlight-source-"))
        ?.slice("highlight-source-".length);
      if (!language || !hljs.getLanguage(language)) continue;
      const pre = element.querySelector(":scope > pre");
      if (pre) {
        const code = document.createElement("code");
        code.textContent = pre.textContent;
        code.className = "language-" + language;
        hljs.highlightElement(code);
        pre.replaceChildren(code);
      }
    }
    for (const pre of content.querySelectorAll('pre[lang="mermaid"]')) {
      renderMermaid(pre);
    }
    for (const input of content.querySelectorAll("input")) {
      input.type = "checkbox";
      input.disabled = true;
    }
    this.replaceChildren(content);
  }
}
customElements.define("hunker-markdown", HunkerMarkdown);
