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
    for (const input of content.querySelectorAll("input")) {
      input.type = "checkbox";
      input.disabled = true;
    }
    this.replaceChildren(content);
  }
}
customElements.define("hunker-markdown", HunkerMarkdown);
