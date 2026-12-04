import { basicSetup, EditorView } from "codemirror";
import { markdown } from "@codemirror/lang-markdown";
import { keymap, placeholder } from "@codemirror/view";
import { EditorSelection, EditorState, Prec, Text, Transaction } from "@codemirror/state";
import { indentMore, indentLess, copyLineDown, moveLineUp, moveLineDown } from "@codemirror/commands";
import { autocompletion } from "@codemirror/autocomplete";
import { GFM } from "@lezer/markdown";
import { syntaxTree } from "@codemirror/language";
import MarkdownIt from "markdown-it";
import hljs from "highlight.js/lib/core";
import javascript from "highlight.js/lib/languages/javascript";
import typescript from "highlight.js/lib/languages/typescript";
import python from "highlight.js/lib/languages/python";
import bash from "highlight.js/lib/languages/bash";
import swift from "highlight.js/lib/languages/swift";
import json from "highlight.js/lib/languages/json";
import yaml from "highlight.js/lib/languages/yaml";
import { livePreview } from "./live-preview.js";
import { applyBlock, applyTable, formatState, inlineFormats, inlinePair } from "./format-actions.js";
import { diagrams, renderDiagrams } from "./diagrams.js";
import "./style.css";

const preview = document.querySelector("#preview");
const editor = document.querySelector("#editor");
const menu = document.querySelector("#slash");
for (const [name, language] of Object.entries({ javascript, typescript, python, bash, swift, json, yaml })) {
  hljs.registerLanguage(name, language);
}
const renderer = new MarkdownIt({
  html: false,
  linkify: true,
  highlight: (code, language) => hljs.getLanguage(language)
    ? hljs.highlight(code, { language, ignoreIllegals: true }).value : ""
});
const highlightDelimiter = { resolve: "Highlight", mark: "HighlightMark" };
const highlightSyntax = {
  defineNodes: ["Highlight", "HighlightMark"],
  parseInline: [{
    name: "Highlight",
    before: "Emphasis",
    parse(context, code, pos) {
      if (code !== 61 || context.char(pos + 1) !== 61) return -1;
      const before = context.slice(pos - 1, pos);
      const after = context.slice(pos + 2, pos + 3);
      return context.addDelimiter(highlightDelimiter, pos, pos + 2, /\S/.test(after), /\S/.test(before));
    }
  }]
};
renderer.inline.ruler.before("emphasis", "highlight", (state, silent) => {
  const match = /^==(\S(?:[^\n]*?\S)?)==/.exec(state.src.slice(state.pos));
  if (!match || state.pos + match[0].length > state.posMax) return false;
  if (!silent) {
    state.push("mark_open", "mark", 1);
    state.push("text", "", 0).content = match[1];
    state.push("mark_close", "mark", -1);
  }
  state.pos += match[0].length;
  return true;
});
renderer.renderer.rules.image = (tokens, index) => {
  const token = tokens[index];
  const escape = renderer.utils.escapeHtml;
  return `<img data-image-path="${escape(token.attrGet("src"))}" alt="${escape(token.content)}">`;
};
renderer.core.ruler.after("inline", "tasks", ({ tokens }) => {
  for (let i = 2; i < tokens.length; i++) {
    const token = tokens[i];
    const first = token.children?.[0];
    if (tokens[i - 2].type !== "list_item_open" || first?.type !== "text") continue;
    const task = /^\[([ xX])\] /.exec(first.content);
    if (!task) continue;
    first.content = first.content.slice(4);
    const checkbox = new token.constructor("task_checkbox", "input", 0);
    checkbox.meta = { line: token.map[0] + 1, checked: task[1] !== " " };
    token.children.unshift(checkbox);
  }
});
renderer.renderer.rules.task_checkbox = (tokens, index) => {
  const { line, checked } = tokens[index].meta;
  return `<input type="checkbox" aria-label="Toggle task" data-line="${line}" ${checked ? "checked" : ""}> `;
};
renderer.core.ruler.after("inline", "callouts", ({ tokens }) => {
  for (let i = 2; i < tokens.length; i++) {
    const quote = tokens[i - 2];
    const text = tokens[i].children?.[0];
    if (quote.type !== "blockquote_open" || text?.type !== "text") continue;
    const label = /^\[!([A-Z]+)\](?: |$)/i.exec(text.content);
    if (!label) continue;
    quote.attrSet("class", "callout");
    text.content = label[1][0].toUpperCase() + label[1].slice(1).toLowerCase() + " " +
      text.content.slice(label[0].length);
  }
});
renderer.inline.ruler.before("link", "wiki-link", (state, silent) => {
  const match = /^\[\[([^\]\n]+)\]\]/.exec(state.src.slice(state.pos));
  if (!match) return false;
  if (!silent) {
    const [target, label = target] = match[1].split("|", 2);
    state.push("link_open", "a", 1).attrSet("href", `note:${encodeURIComponent(target)}`);
    state.push("text", "", 0).content = label;
    state.push("link_close", "a", -1);
  }
  state.pos += match[0].length;
  return true;
});
let noteToken;
let noteNames = [];
let loading = false;
const post = (message) => window.webkit?.messageHandlers.editor.postMessage(message);

function renderMarkdown(source, block = true) {
  const html = block ? renderer.render(source) : renderer.renderInline(source);
  return html.replaceAll(/&lt;(\/?u)&gt;/g, "<$1>");
}

let nextImageId = 0;
function loadImages(element, editorView) {
  renderDiagrams(element, editorView);
  for (const image of element.querySelectorAll("img[data-image-path]")) {
    const id = String(nextImageId++);
    image.dataset.imageId = id;
    if (editorView) image.addEventListener("load", () => editorView.requestMeasure(), { once: true });
    post({ type: "image", token: noteToken, url: image.dataset.imagePath, id });
  }
}

const blocks = [
  ["Text", "", "0"], ["Heading 1", "# ", "1"], ["Heading 2", "## ", "2"],
  ["Heading 3", "### ", "3"], ["To-do", "- [ ] ", "4"],
  ["Bullet list", "- ", "5"], ["Numbered list", "1. ", "6"],
  ["Quote", "> ", "7"], ["Code block", "```\n\n```", "8"],
  ["Divider", "---\n"], ["Table", "| Column | Column |\n| --- | --- |\n|  |  |"],
  ["Image", "![Description](image-path)"], ["Link to note", "[[Note name]]"],
  ["Callout", "> [!NOTE]\n> "]
];
for (const [label, source] of Object.entries(diagrams)) {
  blocks.push([`Diagram: ${label}`, `\`\`\`mermaid\n${source}\n\`\`\``]);
}

function insertDiagram(view, block, replaceLine = false) {
  const line = view.state.doc.lineAt(view.state.selection.main.head);
  const from = replaceLine ? line.from : line.to;
  const prefix = !replaceLine && line.text ? "\n\n" : "";
  const suffix = line.number < view.state.doc.lines ? "\n" : "";
  const text = prefix + block + suffix;
  // Leave the caret on its own line so the inserted diagram renders immediately.
  view.dispatch({
    changes: { from, to: line.to, insert: text + "\n" },
    selection: { anchor: from + text.length + 1 },
    scrollIntoView: true
  });
  view.focus();
  return true;
}

function setBlock(view, prefix) {
  if (prefix.startsWith("```mermaid\n")) return insertDiagram(view, prefix, true);
  const line = view.state.doc.lineAt(view.state.selection.main.head);
  const body = line.text.replace(/^\s*(?:\/.*|#{1,6} |[-*] (?:\[[ xX]\] )?|\d+\. |> )/, "");
  const fenced = prefix === "```\n\n```";
  const inserted = fenced ? `\`\`\`\n${body}\n\`\`\`` : prefix + body;
  view.dispatch({
    changes: { from: line.from, to: line.to, insert: inserted },
    selection: { anchor: line.from + (fenced ? 4 + body.length : inserted.length) }
  });
  view.focus();
  return true;
}

function wrap(view, before, after = before, toggle = false) {
  view.dispatch(view.state.changeByRange((range) => {
    const pair = toggle && inlinePair(view.state, range, [before, after]);
    if (pair) {
      const start = pair.from + before.length;
      const end = pair.to - after.length;
      const map = (position) => Math.max(start, Math.min(end, position)) - before.length;
      return {
        changes: [{ from: pair.from, to: start }, { from: end, to: pair.to }],
        range: EditorSelection.range(map(range.anchor), map(range.head))
      };
    }
    const text = view.state.sliceDoc(range.from, range.to);
    return {
      changes: { from: range.from, to: range.to, insert: before + text + after },
      range: EditorSelection.range(range.anchor + before.length, range.head + before.length)
    };
  }));
  return true;
}

function fencedBlock(state) {
  let node = syntaxTree(state).resolveInner(state.selection.main.head, 0);
  while (node && node.name !== "FencedCode") node = node.parent;
  return node;
}

function reportFormat(view) {
  post({ type: "format", token: noteToken, ...formatState(view.state, fencedBlock(view.state)) });
}

let matches = [];
let selectedCommand = 0;
let slashSuppressed = false;
function renderMenu(view) {
  const { head } = view.state.selection.main;
  const line = view.state.doc.lineAt(head);
  const query = /^\s*\/([^/]*)$/.exec(line.text.slice(0, head - line.from));
  if (!query) slashSuppressed = false;
  matches = query && !slashSuppressed
    ? blocks.filter(([label]) => label.toLowerCase().includes(query[1].toLowerCase())) : [];
  menu.hidden = !matches.length;
  if (!matches.length) return;
  selectedCommand = Math.min(selectedCommand, matches.length - 1);
  menu.replaceChildren(...matches.map(([label, prefix], index) => {
    const button = document.createElement("button");
    button.textContent = label;
    button.setAttribute("role", "option");
    button.setAttribute("aria-selected", index === selectedCommand);
    button.addEventListener("mousedown", (event) => event.preventDefault());
    button.addEventListener("click", () => setBlock(view, prefix));
    return button;
  }));
  const coords = view.coordsAtPos(head);
  if (coords) {
    menu.style.left = `${Math.max(12, Math.min(coords.left, innerWidth - 225))}px`;
    menu.style.top = `${Math.max(8, Math.min(coords.bottom + 6, innerHeight - menu.offsetHeight - 8))}px`;
  }
  menu.children[selectedCommand]?.scrollIntoView({ block: "nearest" });
}

const bindings = [
  ...blocks.filter(([, , digit]) => digit).map(([, prefix, digit]) => ({
    key: `Mod-Alt-${digit}`, run: (view) => setBlock(view, prefix)
  })),
  ...[["Mod-b", "**"], ["Mod-i", "*"], ["Mod-u", "<u>", "</u>"],
    ["Mod-Shift-s", "~~"], ["Mod-e", "`"], ["Mod-k", "[", "](https://)"]]
    .map(([key, before, after]) => ({ key, run: (view) => wrap(view, before, after, key !== "Mod-k") })),
  { key: "Tab", run: indentMore }, { key: "Shift-Tab", run: indentLess },
  { key: "Mod-d", run: copyLineDown },
  { key: "Mod-Shift-ArrowUp", run: moveLineUp },
  { key: "Mod-Shift-ArrowDown", run: moveLineDown },
  { key: "Mod-Enter", run(view) {
    const line = view.state.doc.lineAt(view.state.selection.main.head);
    const checkbox = /^(\s*[-*+] \[)([ xX])\]/.exec(line.text);
    if (!checkbox) return false;
    const from = line.from + checkbox[1].length;
    view.dispatch({ changes: { from, to: from + 1, insert: checkbox[2] === " " ? "x" : " " } });
    return true;
  }},
  ...[["ArrowDown", 1], ["ArrowUp", -1]].map(([key, step]) => ({ key, run(view) {
    if (!matches.length) return false;
    selectedCommand = (selectedCommand + step + matches.length) % matches.length;
    renderMenu(view);
    return true;
  }})),
  { key: "Enter", run: (view) => matches.length ? setBlock(view, matches[selectedCommand][1]) : false },
  { key: "Escape", run(view) {
    if (!matches.length) return false;
    slashSuppressed = true;
    renderMenu(view);
    return true;
  }}
];

const extensions = [
  basicSetup, markdown({ extensions: [...GFM, highlightSyntax] }), EditorView.lineWrapping,
  livePreview(renderMarkdown, loadImages),
  placeholder("Start writing…"),
  autocompletion({ override: [(context) => {
    const match = context.matchBefore(/\[\[[^[\]\n]*$/);
    if (!match) return null;
    return {
      from: match.from + 2,
      options: noteNames.map((label) => ({ label, apply: `${label}]]`, type: "text" })),
      validFor: /^[^[\]\n]*$/
    };
  }] }),
  EditorView.contentAttributes.of({ "aria-label": "Note text", spellcheck: "true" }),
  EditorView.domEventHandlers({
    mousedown(event, view) {
      if (!event.metaKey) return false;
      const position = view.posAtCoords({ x: event.clientX, y: event.clientY });
      if (position === null) return false;
      const line = view.state.doc.lineAt(position);
      const offset = position - line.from;
      for (const link of line.text.matchAll(/\[\[([^\]\n]+)\]\]/g)) {
        if (link.index <= offset && offset <= link.index + link[0].length) {
          post({ type: "link", url: `note:${encodeURIComponent(link[1].split("|", 1)[0])}` });
          return true;
        }
      }
      return false;
    },
    paste(event) {
      const file = [...(event.clipboardData?.files ?? [])].find(
        ({ type, size }) => /^image\/(png|jpeg|gif|webp)$/.test(type) && size < 15_000_000
      );
      if (!file) return false;
      const token = noteToken;
      const reader = new FileReader();
      reader.addEventListener("load", () => post({
        type: "paste-image", token, mime: file.type, data: reader.result.split(",")[1]
      }));
      reader.readAsDataURL(file);
      return true;
    }
  }),
  Prec.highest(keymap.of(bindings)),
  EditorView.inputHandler.of((view, from, to, text) => {
    if (text !== " " || from !== to || view.state.selection.ranges.length !== 1) return false;
    const line = view.state.doc.lineAt(from);
    if (view.state.sliceDoc(line.from, from) !== "[]") return false;
    view.dispatch({ changes: { from: line.from, to, insert: "- [ ] " },
      selection: { anchor: line.from + 6 } });
    return true;
  }),
  EditorView.updateListener.of((update) => {
    if (update.docChanged && !loading) {
      post({ type: "change", token: noteToken, text: update.state.sliceDoc() });
    }
    if (update.docChanged || update.selectionSet) {
      reportFormat(update.view);
      // Measuring coordinates must run after CodeMirror finishes the update.
      requestAnimationFrame(() => renderMenu(update.view));
    }
  })
];

const view = new EditorView({ parent: editor });
window.applyFormat = (token, action, attachment) => {
  if (token !== noteToken || editor.hidden) return;
  if (attachment) {
    const label = attachment.name.replace(/[\\[\]]/g, "\\$&");
    const link = `${attachment.image ? "!" : ""}[${label}](${attachment.path})`;
    view.dispatch(view.state.replaceSelection(link));
  } else if (Object.hasOwn(inlineFormats, action)) {
    wrap(view, ...inlineFormats[action], true);
  } else if (action.startsWith("diagram:") && Object.hasOwn(diagrams, action.slice(8))) {
    insertDiagram(view, `\`\`\`mermaid\n${diagrams[action.slice(8)]}\n\`\`\``);
  } else if (!applyBlock(view, action, fencedBlock(view.state))) {
    applyTable(view, action);
  }
  view.focus();
};
editor.addEventListener("mousedown", (event) => {
  if (event.button !== 0 || event.target !== editor) return;
  event.preventDefault();
  const anchor = view.posAtCoords({ x: event.clientX, y: event.clientY }, false);
  view.dispatch({ selection: { anchor } });
  view.focus();
});
window.setNoteNames = (names) => { noteNames = names; };
window.loadNote = ({ token, text, focus }) => {
  loading = true;
  noteToken = token;
  matches = [];
  menu.hidden = true;
  view.setState(EditorState.create({
    doc: text, extensions: [extensions, EditorState.lineSeparator.of(text.includes("\r\n") ? "\r\n" : "\n")],
    selection: { anchor: text.search(/[\r\n]/) < 0 ? text.length : text.search(/[\r\n]/) }
  }));
  if (!preview.hidden) showPreview(true);
  else if (focus) view.focus();
  reportFormat(view);
  loading = false;
};

window.updateNote = ({ token, text, expected }) => {
  const normalize = (value) => value.replace(/\r\n?/g, "\n");
  const current = view.state.doc.toString();
  noteToken = token;
  if (current !== normalize(expected) && current !== normalize(text)) {
    post({ type: "external-conflict", token, text: view.state.sliceDoc() });
    return;
  }
  const next = normalize(text);
  if (current !== next) {
    let from = 0;
    while (from < Math.min(current.length, next.length) && current[from] === next[from]) from++;
    let suffix = 0;
    while (suffix < Math.min(current.length, next.length) - from
      && current[current.length - 1 - suffix] === next[next.length - 1 - suffix]) suffix++;
    const changes = view.state.changes({
      from, to: current.length - suffix, insert: Text.of(next.slice(from, next.length - suffix).split("\n"))
    });
    loading = true;
    view.dispatch({
      changes,
      annotations: Transaction.addToHistory.of(false),
      effects: view.scrollSnapshot().map(changes)
    });
    loading = false;
  }
  if (!preview.hidden) showPreview(true);
  reportFormat(view);
};

window.showPreview = function showPreview(visible) {
  editor.hidden = visible;
  preview.hidden = !visible;
  menu.hidden = true;
  if (visible) {
    preview.innerHTML = renderMarkdown(view.state.doc.toString());
    loadImages(preview);
  } else {
    view.requestMeasure();
    view.focus();
  }
};
window.resolveImage = (token, id, source) => {
  if (token === noteToken && /^\d+$/.test(id)) {
    document.querySelector(`img[data-image-id="${id}"]`)?.setAttribute("src", source);
  }
};
window.insertAttachment = (token, path) => {
  if (token === noteToken) view.dispatch(view.state.replaceSelection(`![Image](${path})`));
};
preview.addEventListener("change", (event) => {
  const checkbox = event.target.closest("input[data-line]");
  if (!checkbox) return;
  const line = view.state.doc.line(Number(checkbox.dataset.line));
  const offset = line.text.search(/\[[ xX]\]/);
  if (offset < 0) return;
  const from = line.from + offset + 1;
  view.dispatch({ changes: { from, to: from + 1, insert: checkbox.checked ? "x" : " " } });
});
document.addEventListener("click", (event) => {
  const link = event.target.closest("a");
  if (!link) return;
  event.preventDefault();
  post({ type: "link", url: link.getAttribute("href") });
});
post({ type: "ready" });
