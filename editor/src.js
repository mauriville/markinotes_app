import { basicSetup, EditorView } from "codemirror";
import { markdown } from "@codemirror/lang-markdown";
import { keymap, placeholder } from "@codemirror/view";
import { Compartment, EditorSelection, EditorState, Prec, Text, Transaction } from "@codemirror/state";
import { indentMore, indentLess, copyLineDown, moveLineUp, moveLineDown } from "@codemirror/commands";
import { autocompletion } from "@codemirror/autocomplete";
import { GFM } from "@lezer/markdown";
import { HighlightStyle, syntaxHighlighting, syntaxTree } from "@codemirror/language";
import { tags } from "@lezer/highlight";
import { yamlFrontmatter } from "@codemirror/lang-yaml";
import { livePreview } from "./live-preview.js";
import { applyBlock, applyTable, formatState, inlineFormats, inlinePair, moveTableCell } from "./format-actions.js";
import { diagrams, renderDiagrams } from "./diagrams.js";
import { headingID } from "./markdown-extras.js";
import { highlightSyntax, noteSyntax } from "./note-syntax.js";
import { renderMarkdown } from "./markdown-renderer.js";
import { codeLanguages } from "./code-languages.js";
import "./style.css";

const colorThemes = new Set(["blue", "purple", "green", "orange", "rose", "graphite"]);
window.setTheme = (name) => {
  document.documentElement.dataset.theme = colorThemes.has(name) ? name : "blue";
};
window.setTheme(window.initialColorTheme);

const preview = document.querySelector("#preview");
const editor = document.querySelector("#editor");
const menu = document.querySelector("#slash");
let noteToken;
let noteNames = [];
let loading = false;
let mode = "livePreview";
const host = () => window.webkit?.messageHandlers?.editor ?? window.chrome?.webview;
const post = (message) => host()?.postMessage(message);
const usesControlClick = () => Boolean(window.chrome?.webview);
const linkModifier = (event) => usesControlClick() ? event.ctrlKey : event.metaKey;

let nextImageId = 0;
function loadImages(element, editorView) {
  renderDiagrams(element, editorView);
  checkWikiLinks(element);
  for (const attachment of element.querySelectorAll("[data-attachment-path]")) {
    const id = String(nextImageId++);
    attachment.dataset.attachmentId = id;
    if (editorView) {
      attachment.addEventListener("load", () => editorView.requestMeasure(), true);
      attachment.addEventListener("loadedmetadata", () => editorView.requestMeasure(), true);
    }
    post({ type: "attachment", token: noteToken, url: attachment.dataset.attachmentPath, id });
  }
  for (const image of element.querySelectorAll("img[data-image-path], img[src]")) {
    const path = image.dataset.imagePath ?? image.getAttribute("src");
    if (/^data:image\//i.test(path) && !image.dataset.imagePath) continue;
    image.removeAttribute("src");
    const id = String(nextImageId++);
    image.dataset.imageId = id;
    const missing = () => {
      const placeholder = document.createElement("span");
      placeholder.className = "attachment-unavailable";
      const label = path.replace(/^note:/, "").split("/").at(-1);
      let name = label;
      try { name = decodeURIComponent(label); } catch { /* Keep the original name. */ }
      placeholder.textContent = image.hasAttribute("src") ? `Cannot display: ${name}` : `Missing: ${name}`;
      image.replaceWith(placeholder);
      editorView?.requestMeasure();
    };
    image.addEventListener("error", missing, { once: true });
    if (editorView) image.addEventListener("load", () => editorView.requestMeasure(), { once: true });
    post({ type: "image", token: noteToken, url: path, id });
  }
  for (const code of element.querySelectorAll("pre > code")) {
    const label = [...code.classList].find((name) => name.startsWith("language-"))?.slice(9) || "Plain text";
    const toolbar = document.createElement("div");
    toolbar.className = "code-toolbar";
    toolbar.textContent = label;
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = "Copy";
    button.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(code.textContent);
        button.textContent = "Copied";
      } catch {
        const range = document.createRange();
        range.selectNodeContents(code);
        const selection = window.getSelection();
        selection.removeAllRanges();
        selection.addRange(range);
        button.textContent = document.execCommand("copy") ? "Copied" : "Selected";
      }
    });
    toolbar.append(button);
    code.before(toolbar);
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

let statusTimer;
let countTimer;
let editingCounts = false;
let countedDocument;
let words = 0;
let characters = 0;
const wordSegmenter = Intl.Segmenter && new Intl.Segmenter(undefined, { granularity: "word" });
const characterSegmenter = Intl.Segmenter && new Intl.Segmenter();
function scheduleStatus(view) {
  if (statusTimer !== undefined) return;
  statusTimer = setTimeout(() => {
    statusTimer = undefined;
    if (noteToken === undefined) return;
    const { doc, selection } = view.state;
    if (!editingCounts && doc !== countedDocument) {
      const text = doc.toString();
      if (wordSegmenter) {
        words = 0;
        characters = 0;
        for (const segment of wordSegmenter.segment(text)) if (segment.isWordLike) words++;
        if (/^[\x00-\x7f]*$/.test(text) && !text.includes("\r\n")) characters = text.length;
        else for (const _ of characterSegmenter.segment(text)) characters++;
      } else {
        words = text.match(/[\p{L}\p{N}]+/gu)?.length ?? 0;
        characters = Array.from(text).length;
      }
      countedDocument = doc;
    }
    const line = doc.lineAt(selection.main.head);
    post({ type: "status", token: noteToken, words: String(words), characters: String(characters),
      line: String(line.number), column: String(selection.main.head - line.from + 1) });
  }, 200);
}

function scheduleCounts(view) {
  editingCounts = true;
  clearTimeout(countTimer);
  countTimer = setTimeout(() => {
    editingCounts = false;
    scheduleStatus(view);
  }, 800);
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
    ["Mod-Shift-s", "~~"], ["Mod-Shift-e", "`"], ["Mod-k", "[", "](https://)"]]
    .map(([key, before, after]) => ({ key, run: (view) => wrap(view, before, after, key !== "Mod-k") })),
  { key: "Tab", run: (view) => moveTableCell(view, 1) || indentMore(view) },
  { key: "Shift-Tab", run: (view) => moveTableCell(view, -1) || indentLess(view) },
  { key: "Backspace", run(view) {
    const { doc, selection } = view.state;
    if (mode !== "livePreview" || selection.ranges.length !== 1 || !selection.main.empty) return false;
    const line = doc.lineAt(selection.main.head);
    const marker = /^( {0,3}#{1,6})(?:[ \t]+|$)/.exec(line.text);
    if (!marker || selection.main.head !== line.from + marker[0].length) return false;
    let heading = false;
    syntaxTree(view.state).iterate({ from: line.from, to: line.to, enter(node) {
      if (/^ATXHeading[1-6]$/.test(node.name) && doc.lineAt(node.from).from === line.from) heading = true;
    } });
    if (!heading) return false;
    view.dispatch({
      changes: { from: line.from, to: selection.main.head },
      selection: { anchor: line.from },
      userEvent: "delete.backward"
    });
    return true;
  } },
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

let nextAttachmentID = 0;
const attachments = new Map();

function sendDroppedFiles(files, position) {
  const webview = window.chrome?.webview;
  if (!files?.length || !webview?.postMessageWithAdditionalObjects) return false;
  const id = String(nextAttachmentID++);
  try {
    webview.postMessageWithAdditionalObjects({ type: "drop-files", token: noteToken, id }, files);
  } catch {
    return false;
  }
  attachments.set(id, { from: position, to: position });
  return true;
}

function sendPastedImage(files, range) {
  const file = [...(files ?? [])].find(
    ({ type, size }) => /^image\/(png|jpeg|gif|webp)$/.test(type) && size < 15_000_000
  );
  if (!file || !host()) return false;
  const token = noteToken;
  const id = String(nextAttachmentID++);
  attachments.set(id, { from: range.from, to: range.to });
  const reader = new FileReader();
  reader.addEventListener("load", () => {
    if (token === noteToken && attachments.has(id)) {
      post({ type: "paste-image", token, id, mime: file.type, data: reader.result.split(",")[1] });
    }
  });
  reader.addEventListener("error", () => attachments.delete(id));
  reader.readAsDataURL(file);
  return true;
}

const presentation = new Compartment();
const live = livePreview(renderMarkdown, loadImages);
const editorHighlight = HighlightStyle.define([
  { tag: [tags.processingInstruction, tags.meta, tags.comment], color: "var(--muted)" },
  { tag: [tags.keyword, tags.bool, tags.atom], color: "var(--syntax-keyword)" },
  { tag: [tags.string, tags.regexp], color: "var(--syntax-string)" },
  { tag: [tags.number, tags.literal], color: "var(--syntax-number)" },
  { tag: [tags.link, tags.url], color: "var(--accent)" },
  { tag: tags.strong, fontWeight: "700" },
  { tag: tags.emphasis, fontStyle: "italic" },
  { tag: tags.strikethrough, textDecoration: "line-through" }
]);
function noteCompletion(context) {
  const wiki = context.matchBefore(/\[\[[^[\]\n]*$/);
  const tag = !wiki && context.matchBefore(/(?:^|\s)#[\p{L}\p{N}_/-]*$/u);
  if (!wiki && !tag) return null;
  const values = new Set(wiki ? noteNames : []);
  const localAnchor = wiki && /^\[\[#/.test(wiki.text);
  if (!wiki || localAnchor) {
    values.clear();
    syntaxTree(context.state).iterate({ enter(node) {
      if (!wiki && node.name === "NoteTag") {
        const label = context.state.doc.sliceString(node.from, node.to);
        if (node.to !== context.pos) values.add(label.trim());
      } else if (localAnchor && /^(?:ATX|Setext)Heading[1-6]$/.test(node.name)) {
        const heading = context.state.doc.lineAt(node.from).text.replace(/^#{1,6}\s+|\s+#+\s*$/g, "");
        if (heading) values.add(`#${heading}`);
      }
    } });
    if (localAnchor) {
      for (const { 1: id } of context.state.doc.toString().matchAll(/(?:^|[ \t])\^([\w-]+)[ \t]*$/gm)) {
        values.add(`#^${id}`);
      }
    }
  }
  return {
    from: wiki ? wiki.from + 2 : tag.from + Number(/^\s/.test(tag.text)),
    options: [...values].map((label) => ({ label, apply: wiki ? `${label}]]` : label, type: "text" })),
    validFor: wiki ? /^[^[\]\n]*$/ : /^#[\p{L}\p{N}_/-]*$/u
  };
}

const extensions = [
  basicSetup,
  yamlFrontmatter({ content: markdown({ extensions: [...GFM, highlightSyntax, noteSyntax], codeLanguages }) }),
  syntaxHighlighting(editorHighlight),
  EditorView.lineWrapping,
  presentation.of(live),
  placeholder("Start writing…"),
  autocompletion({ override: [noteCompletion] }),
  EditorView.contentAttributes.of({ "aria-label": "Note text", spellcheck: "true" }),
  EditorView.domEventHandlers({
    mousedown(event, view) {
      if (!linkModifier(event)) return false;
      const position = view.posAtCoords({ x: event.clientX, y: event.clientY });
      if (position === null) return false;
      const line = view.state.doc.lineAt(position);
      const offset = position - line.from;
      for (const link of line.text.matchAll(/\[\[([^\]\n]+)\]\]/g)) {
        if (link.index <= offset && offset <= link.index + link[0].length) {
          followLink(`note:${encodeURIComponent(link[1].split("|", 1)[0])}`);
          return true;
        }
      }
      return false;
    },
    drop(event, view) {
      const position = view.posAtCoords({ x: event.clientX, y: event.clientY }, false);
      if (position === null) return false;
      const files = event.dataTransfer?.files;
      if (!sendDroppedFiles(files, position) && !sendPastedImage(files, { from: position, to: position })) return false;
      view.dispatch({ selection: { anchor: position } });
      view.focus();
      return true;
    },
    paste(event, view) {
      const files = [...(event.clipboardData?.files ?? [])];
      if (files.some(({ type }) => !type.startsWith("image/")) && host()) {
        post({ type: "paste-files", token: noteToken });
        return true;
      }
      if (sendPastedImage(files, view.state.selection.main)) return true;
      if (window.chrome?.webview && (files.length || event.clipboardData?.types.length === 0)) {
        post({ type: "paste-files", token: noteToken });
        return true;
      }
      return false;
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
    if (update.docChanged) {
      for (const range of attachments.values()) {
        range.from = update.changes.mapPos(range.from, 1);
        range.to = Math.max(range.from, update.changes.mapPos(range.to, -1));
      }
    }
    if (update.docChanged && !loading) {
      post({ type: "change", token: noteToken, text: update.state.sliceDoc() });
      scheduleCounts(update.view);
    }
    if (update.docChanged || update.selectionSet) {
      reportFormat(update.view);
      scheduleStatus(update.view);
      // Measuring coordinates must run after CodeMirror finishes the update.
      requestAnimationFrame(() => renderMenu(update.view));
    }
  })
];

const view = new EditorView({ parent: editor, extensions });
function attachmentMarkdown(attachment) {
  const label = attachment.name.replace(/[\\[\]]/g, "\\$&");
  const target = attachment.path.startsWith("[[") ? attachment.path : `[${label}](${attachment.path})`;
  return `${attachment.embed ? "!" : ""}${target}`;
}

window.insertFiles = (token, files, position) => {
  if (token !== noteToken || editor.hidden || !files.length) return;
  const anchor = position ? view.posAtCoords(position, false) : null;
  const source = files.map(attachmentMarkdown).join("\n");
  view.dispatch(anchor === null ? view.state.replaceSelection(source) : {
    changes: { from: anchor, insert: source },
    selection: { anchor: anchor + source.length }
  });
  view.focus();
};

window.insertDroppedFiles = (token, id, files) => {
  if (token !== noteToken) return;
  const range = attachments.get(id);
  attachments.delete(id);
  if (!range || !files.length || editor.hidden) return;
  const source = files.map(attachmentMarkdown).join("\n");
  view.dispatch({ changes: { ...range, insert: source }, selection: { anchor: range.from + source.length } });
  view.focus();
};

window.applyFormat = (token, action, attachment) => {
  if (token !== noteToken || editor.hidden) return;
  if (attachment) {
    view.dispatch(view.state.replaceSelection(attachmentMarkdown(attachment)));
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
const pendingLinks = new Map();
const pendingLinkURLs = new Map();

function clearPendingLinks() {
  pendingLinks.clear();
  pendingLinkURLs.clear();
}

function checkWikiLinks(container) {
  for (const link of container.querySelectorAll('a[href^="note:"]')) {
    const url = link.getAttribute("href");
    const pending = pendingLinks.get(url);
    if (pending !== undefined) {
      link.dataset.linkStatusId = pending;
      continue;
    }
    const id = String(nextImageId++);
    pendingLinks.set(url, id);
    pendingLinkURLs.set(id, url);
    link.dataset.linkStatusId = id;
    post({ type: "link-status", token: noteToken, id, url });
  }
}

window.resolveLinkStatus = (token, id, missing) => {
  if (token !== noteToken || !/^\d+$/.test(id)) return;
  const url = pendingLinkURLs.get(id);
  if (url === undefined) return;
  pendingLinks.delete(url);
  pendingLinkURLs.delete(id);
  for (const link of document.querySelectorAll(`[data-link-status-id="${id}"]`)) {
    link.classList.toggle("missing-note", missing);
  }
};

window.setNoteNames = (names) => {  noteNames = names;
  clearPendingLinks();
  checkWikiLinks(editor);
  checkWikiLinks(preview);
};
window.noteSnapshot = (token) => token === noteToken ? view.state.sliceDoc() : null;
window.loadNote = ({ token, text, focus }) => {
  loading = true;
  attachments.clear();
  clearPendingLinks();
  clearTimeout(countTimer);
  editingCounts = false;
  noteToken = token;
  matches = [];
  menu.hidden = true;
  view.setState(EditorState.create({
    doc: text, extensions: [extensions, EditorState.lineSeparator.of(text.includes("\r\n") ? "\r\n" : "\n")],
    selection: { anchor: text.search(/[\r\n]/) < 0 ? text.length : text.search(/[\r\n]/) }
  }));
  view.dispatch({ effects: presentation.reconfigure(mode === "livePreview" ? live : []) });
  view.scrollDOM.scrollTop = 0;
  if (!preview.hidden) {
    renderReading();
    window.scrollTo(0, 0);
  }
  else if (focus) view.focus();
  reportFormat(view);
  scheduleStatus(view);
  loading = false;
};

window.updateNote = ({ token, text, expected }) => {
  const normalize = (value) => value.replace(/\r\n?/g, "\n");
    const current = view.state.doc.toString();
  if (token !== noteToken) {
    attachments.clear();
    clearPendingLinks();
    clearTimeout(countTimer);
    editingCounts = false;
  }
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
  if (!preview.hidden) renderReading();
  reportFormat(view);
  scheduleStatus(view);
};

// The host pauses input while it changes the note from disk; returning focus keeps typing natural.
let pausedFocus = false;
window.pauseForHost = (token) => {
  pausedFocus = editor.contains(document.activeElement) || preview.contains(document.activeElement);
  document.body.inert = true;
  return token === noteToken ? view.state.sliceDoc() : null;
};
window.resumeForHost = () => {
  document.body.inert = false;
  if (!pausedFocus) return;
  pausedFocus = false;
  if (!preview.hidden) preview.focus({ preventScroll: true });
  else view.focus();
};

function renderReading() {  preview.innerHTML = renderMarkdown(view.state.doc.toString());
  loadImages(preview);
}

window.setMode = (next) => {
  if (next === mode) return;
  const sourceBlocks = () => [...preview.querySelectorAll(":scope > [data-source-line]")];
  const fromReading = mode === "reading";
  const line = fromReading
    ? Number(sourceBlocks().find((block) => block.getBoundingClientRect().bottom > 0)?.dataset.sourceLine ?? 1)
    : view.state.doc.lineAt(view.lineBlockAtHeight(view.scrollDOM.scrollTop).from).number;
  mode = next;
  document.body.dataset.mode = mode;
  editor.hidden = mode === "reading";
  preview.hidden = mode !== "reading";
  menu.hidden = true;
  matches = [];
  const effects = [presentation.reconfigure(mode === "livePreview" ? live : [])];
  if (mode !== "reading") {
    const number = Number.isInteger(line) ? Math.min(view.state.doc.lines, Math.max(1, line)) : 1;
    effects.push(EditorView.scrollIntoView(view.state.doc.line(number).from, { y: "start", yMargin: 0 }));
  }
  view.dispatch({ effects });
  if (mode === "reading") {
    renderReading();
    preview.focus({ preventScroll: true });
    const target = sourceBlocks().findLast((block) => Number(block.dataset.sourceLine) <= line);
    if (line > 1 && target) target.scrollIntoView({ block: "start" });
    else window.scrollTo(0, 0);
  } else {
    view.focus();
  }
};
window.resolveImage = (token, id, source) => {
  if (token === noteToken && /^\d+$/.test(id)) {
    const image = document.querySelector(`img[data-image-id="${id}"]`);
    if (!image) return;
    if (source) image.setAttribute("src", source);
    else image.dispatchEvent(new Event("error"));
  }
};
window.resolveAttachment = (token, id, details) => {
  if (token !== noteToken || !/^\d+$/.test(id)) return;
  const card = document.querySelector(`[data-attachment-id="${id}"]`);
  if (!card) return;
  if (!details) {
    card.textContent = `Missing: ${card.textContent}`;
    card.classList.add("attachment-unavailable");
  } else {
    const meta = document.createElement("span");
    meta.className = "attachment-meta";
    const open = document.createElement("a");
    open.href = card.dataset.attachmentPath;
    open.textContent = details.name;
    open.title = usesControlClick()
      ? "Open attachment (Ctrl-click to reveal in Explorer)"
      : "Open attachment (⌘-click to reveal in Finder)";
    meta.append(open, ` · ${details.size}`);
    const reveal = document.createElement("a");
    reveal.href = open.href;
    reveal.dataset.revealAttachment = "true";
    reveal.textContent = usesControlClick() ? "Reveal in Explorer" : "Reveal in Finder";
    meta.append(reveal);
    card.replaceChildren(meta);
    if (details.source && /^(?:audio|video)\//.test(details.mime)) {
      const media = document.createElement(details.mime.startsWith("audio/") ? "audio" : "video");
      media.controls = true;
      media.preload = "metadata";
      media.src = details.source;
      media.addEventListener("error", () => {
        const message = document.createElement("span");
        message.textContent = "Cannot play this attachment.";
        media.replaceWith(message);
        view.requestMeasure();
      }, { once: true });
      card.append(media);
    } else if (details.source && details.mime === "application/pdf") {
      const preview = document.createElement("img");
      preview.className = "attachment-pdf-page";
      preview.alt = `First page of ${details.name}`;
      preview.src = details.source;
      meta.insertBefore(document.createTextNode(` · Page 1 of ${details.pages}`), reveal);
      card.append(preview);
    }
  }
  view.requestMeasure();
};
window.insertAttachment = (token, id, path) => {
  if (token !== noteToken) return;
  const range = attachments.get(id);
  attachments.delete(id);
  if (range && path) {
    const source = path.startsWith("[[") ? `!${path}` : `![Image](${path})`;
    view.dispatch({ changes: { ...range, insert: source } });
    if (mode === "reading") renderReading();
  }
};
preview.addEventListener("change", (event) => {
  const checkbox = event.target.closest("input[data-line]");
  if (!checkbox) return;
  const number = Number(checkbox.dataset.line);
  if (!Number.isInteger(number) || number < 1 || number > view.state.doc.lines) return;
  const line = view.state.doc.line(number);
  const marker = /^(?:[ \t]*>[ \t]?)*[ \t]*(?:[-*+]|\d+[.)])[ \t]+\[([ xX])\]/.exec(line.text);
  if (!marker) return;
  const from = line.from + marker[0].length - 2;
  view.dispatch({ changes: { from, to: from + 1, insert: checkbox.checked ? "x" : " " } });
});

window.revealAnchor = (fragment) => {
  const block = fragment.startsWith("^");
  const id = block ? `block-${fragment.slice(1)}` : `heading-${headingID(fragment)}`;
  if (mode === "reading") {
    document.getElementById(id)?.scrollIntoView({ block: "start" });
    return;
  }
  if (block) {
    for (let i = 1; i <= view.state.doc.lines; i++) {
      const line = view.state.doc.line(i);
      if (line.text.trimEnd().endsWith(` ${fragment}`)) {
        view.dispatch({ selection: { anchor: line.from }, scrollIntoView: true });
        return;
      }
    }
  } else {
    let anchor;
    syntaxTree(view.state).iterate({ enter(node) {
      if (anchor !== undefined) return false;
      if (!/^(?:ATX|Setext)Heading[1-6]$/.test(node.name)) return;
      const line = view.state.doc.lineAt(node.from);
      if (headingID(line.text.replace(/^#{1,6}\s+|\s+#+\s*$/g, "")) === id.slice(8)) {
        anchor = line.from;
      }
    } });
    if (anchor !== undefined) view.dispatch({ selection: { anchor }, scrollIntoView: true });
  }
};

function followLink(href, reveal = false) {
  if (href.startsWith("#")) {
    const target = document.getElementById(href.slice(1));
    if (target) target.scrollIntoView({ block: "start" });
    else window.revealAnchor(href.slice(1));
  } else if (href.startsWith("note:%23")) {
    try { window.revealAnchor(decodeURIComponent(href.slice(8))); } catch { /* Invalid link. */ }
  } else {
    post({ type: "link", url: href, reveal: String(reveal) });
  }
}

document.addEventListener("click", (event) => {
  const link = event.target.closest("a");
  if (!link) return;
  event.preventDefault();
  const href = link.getAttribute("href");
  if (href) followLink(href, linkModifier(event) || link.dataset.revealAttachment === "true");
});
post({ type: "ready" });
