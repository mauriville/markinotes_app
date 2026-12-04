import DOMPurify from "dompurify";
import katex from "katex";
import footnote from "markdown-it-footnote";
import { parseDocument } from "yaml";
import { inlineMath, noteComment, noteTag } from "./note-syntax.js";

const calloutIcons = {
  note: "✎", abstract: "☷", info: "ⓘ", todo: "☐", tip: "✦", success: "✓",
  question: "?", warning: "⚠", failure: "×", danger: "!", bug: "⚑", example: "≡", quote: "❝"
};
const aliases = {
  summary: "abstract", tldr: "abstract", hint: "tip", important: "tip",
  check: "success", done: "success", help: "question", faq: "question",
  caution: "warning", attention: "warning", fail: "failure", missing: "failure",
  error: "danger", cite: "quote"
};
const calloutPattern = /^\[!([\w-]+)\]([+-])?[ \t]*(.*)$/i;

export function mathMarkup(source, displayMode, escape) {
  try {
    // WebKit renders MathML natively; no fonts, network requests, or inline CSS needed.
    return katex.renderToString(source, { displayMode, output: "mathml", maxExpand: 500, maxSize: 20 });
  } catch {
    return `<code class="math-error" title="Invalid formula">${escape(source)}</code>`;
  }
}

export function renderProperties(source, escape) {
  try {
    const data = parseDocument(source, { strict: true });
    if (data.errors.length) return null;
    const properties = data.toJS({ maxAliasCount: 20 });
    if (!properties || typeof properties !== "object" || Array.isArray(properties)) return null;
    const rows = Object.entries(properties).map(([key, value]) => {
      const text = Array.isArray(value) ? value.join(", ")
        : value && typeof value === "object" ? JSON.stringify(value) : String(value ?? "");
      return `<dt>${escape(key)}</dt><dd>${escape(text)}</dd>`;
    });
    return `<details class="properties"><summary>Properties</summary><dl>${rows.join("")}</dl></details>`;
  } catch {
    return null;
  }
}

export function headingID(text) {
  return text.trim().toLowerCase().replace(/[^\p{L}\p{N}\s_-]/gu, "").replace(/\s+/g, "-");
}

export function sanitizeMarkdown(html) {
  return DOMPurify.sanitize(html, {
    FORBID_TAGS: ["style", "form", "iframe", "object", "embed", "svg", "textarea", "select", "template"],
    FORBID_ATTR: ["style", "srcset", "name", "download", "target", "autofocus"],
    // Sanitization still checks every URI; note: is our vault navigation scheme.
    ADD_URI_SAFE_ATTR: ["data-image-path"],
    ALLOWED_URI_REGEXP: /^(?:(?:https?|mailto|note):|[^a-z]|[a-z][a-z0-9+.-]*(?:[^a-z0-9+.:-]|$))/i
  });
}

export function markdownExtras(renderer) {
  const escape = renderer.utils.escapeHtml;
  renderer.use(footnote);
  renderer.inline.ruler.after("escape", "note_extras", (state, silent) => {
    const source = state.src.slice(state.pos, state.posMax);
    const comment = noteComment.exec(source);
    const math = inlineMath.exec(source);
    const tag = (state.pos === 0 || /\s/.test(state.src[state.pos - 1]))
      && noteTag.exec(source);
    const match = comment || (math && !/\s$/.test(math[1]) && math) || tag;
    if (!match) return false;
    if (!silent && !comment) state.push(math && match === math ? "note_math" : "note_tag", "", 0).content = match[1] ?? match[0];
    state.pos += match[0].length;
    return true;
  });
  renderer.renderer.rules.note_math = (tokens, i) => mathMarkup(tokens[i].content, false, escape);
  renderer.renderer.rules.note_tag = (tokens, i) => `<span class="note-tag">${escape(tokens[i].content)}</span>`;

  renderer.block.ruler.before("fence", "note_blocks", (state, start, end, silent) => {
    const line = (i) => state.src.slice(state.bMarks[i] + state.tShift[i], state.eMarks[i]);
    const opening = line(start);
    const type = start === 0 && opening === "---" ? "note_properties"
      : /^\$\$/.test(opening) ? "note_display_math"
      : /^%%/.test(opening) ? "note_comment" : null;
    if (!type) return false;
    const delimiter = opening.slice(0, type === "note_properties" ? 3 : 2);
    if (type === "note_comment" && noteComment.test(opening) && !opening.endsWith(delimiter)) return false;
    const closingOnFirst = type !== "note_properties" && opening.length > 3 && opening.endsWith(delimiter);
    let last = start;
    if (!closingOnFirst) {
      do { last++; } while (last < end && line(last).trim() !== delimiter);
      if (last === end) return false;
    }
    const content = closingOnFirst ? opening.slice(2, -2)
      : [type === "note_properties" ? "" : opening.slice(2), ...Array.from(
        { length: last - start - 1 }, (_, i) => line(start + i + 1)
      )].join("\n");
    if (type === "note_properties" && !renderProperties(content, escape)) return false;
    if (silent) return true;
    const token = state.push(type, "", 0);
    token.content = content;
    token.map = [start, last + 1];
    state.line = last + 1;
    return true;
  }, { alt: ["paragraph", "blockquote"] });
  renderer.renderer.rules.note_properties = (tokens, i) => renderProperties(tokens[i].content, escape) ?? "";
  renderer.renderer.rules.note_display_math = (tokens, i) =>
    `<div class="display-math" data-source-line="${tokens[i].map[0] + 1}">${mathMarkup(tokens[i].content, true, escape)}</div>`;
  renderer.renderer.rules.note_comment = () => "";

  renderer.core.ruler.after("inline", "note_headings", ({ tokens }) => {
    const seen = new Map();
    for (let i = 0; i < tokens.length; i++) {
      const token = tokens[i];
      if (token.type === "inline" && tokens[i - 1]?.type === "paragraph_open") {
        const last = token.children.at(-1);
        const block = last?.type === "text" && /(?:^|\s)\^([\w-]+)\s*$/.exec(last.content);
        if (block) {
          tokens[i - 1].attrSet("id", `block-${block[1]}`);
          last.content = last.content.slice(0, block.index);
        }
      }
      if (token.type !== "heading_open") continue;
      const id = headingID(tokens[i + 1].children?.map(({ content }) => content).join("") ?? tokens[i + 1].content);
      const count = seen.get(id) ?? 0;
      seen.set(id, count + 1);
      token.attrSet("id", `heading-${id}${count ? `-${count}` : ""}`);
    }
  });
  renderer.core.ruler.after("inline", "note_callouts", ({ tokens }) => {
    const quotes = [];
    for (let i = 0; i < tokens.length; i++) {
      const token = tokens[i];
      if (token.type === "blockquote_open") {
        const paragraph = tokens[i + 2];
        const first = paragraph?.children?.[0];
          const match = first?.type === "text" && calloutPattern.exec(first.content);
        let collapsible = false;
        if (match) {
          const label = match[1].toLowerCase();
          const type = aliases[label] ?? (Object.hasOwn(calloutIcons, label) ? label : "note");
          first.content = "";
          if (paragraph.children[1]?.type === "softbreak") paragraph.children.splice(1, 1);
          collapsible = Boolean(match[2]);
          token.type = "note_callout_open";
          token.meta = { type, title: match[3] || label[0].toUpperCase() + label.slice(1), fold: match[2] };
        }
        quotes.push(match ? (collapsible ? "details" : "aside") : "");
      } else if (token.type === "blockquote_close") {
        const tag = quotes.pop();
        if (tag) {
          token.type = "note_callout_close";
          token.tag = tag;
        }
      }
    }
  });
  renderer.renderer.rules.note_callout_open = (tokens, i) => {
    const { type, title, fold } = tokens[i].meta;
    const tag = fold ? "details" : "aside";
    const header = fold ? "summary" : "div";
    return `<${tag} class="callout callout-${type}" data-source-line="${tokens[i].map[0] + 1}"${fold === "+" ? " open" : ""}>` +
      `<${header} class="callout-title"><span aria-hidden="true">${calloutIcons[type]}</span> ${escape(title)}</${header}>`;
  };
  renderer.renderer.rules.note_callout_close = (tokens, i) => `</${tokens[i].tag}>`;
}
