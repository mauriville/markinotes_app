import { Decoration, EditorView, ViewPlugin, WidgetType } from "@codemirror/view";
import { StateField } from "@codemirror/state";
import { syntaxTree } from "@codemirror/language";

const inlineStyles = {
  StrongEmphasis: "strong",
  Emphasis: "emphasis",
  InlineCode: "code",
  Strikethrough: "strike",
  Highlight: "highlight"
};
const blockKinds = new Set(["Table", "HorizontalRule", "HTMLBlock", "NoteDisplayMath", "NoteCommentBlock",
  "Properties", "Diagram", "CodeCard", "Callout"]);
const inlineKinds = new Set(["Image", "Link", "Autolink", "URL", "WikiLink", "WikiImage", "WikiAttachment", "NoteMath", "NoteInlineHTML"]);
const markers = new Set(["HeaderMark", "EmphasisMark", "CodeMark", "StrikethroughMark", "HighlightMark", "QuoteMark"]);

class RenderedMarkdown extends WidgetType {
  constructor(source, kind, render, loadImages) {
    super();
    this.source = source;
    this.kind = kind;
    this.render = render;
    this.loadImages = loadImages;
  }

  eq(other) { return this.source === other.source && this.kind === other.kind; }

  toDOM(view) {
    const block = blockKinds.has(this.kind);
    const element = document.createElement(block ? "div" : "span");
    element.className = `live-${this.kind.toLowerCase()}`;
    if (this.kind !== "NoteCommentBlock") element.innerHTML = this.render(this.source, block);
    this.loadImages(element, view);
    if (block || this.kind === "Image") {
      element.title = "Click to edit Markdown";
      element.addEventListener("click", (event) => {
        if (event.target.closest("a, input, button, summary")) return;
        let anchor = view.posAtDOM(element);
        const cell = event.target.closest("td, th");
        if (this.kind === "Table" && cell) {
          const row = cell.parentElement.rowIndex;
          const line = view.state.doc.line(view.state.doc.lineAt(anchor).number + row + Number(row > 0));
          const dividers = [...line.text.matchAll(/(?<!\\)\|/g)];
          const index = cell.cellIndex - Number(!line.text.trimStart().startsWith("|"));
          anchor = index < 0 ? line.from : line.from + (dividers[index]?.index ?? 0) + 1;
        }
        if (this.kind === "CodeCard" && this.source.includes("\n")) {
          anchor = Math.min(view.state.doc.length, anchor + this.source.indexOf("\n") + 1);
        }
        view.dispatch({ selection: { anchor } });
        view.focus();
      });
    }
    for (const task of element.querySelectorAll("input[type=checkbox]")) {
      task.disabled = true;
    }
    return element;
  }
}

class TaskCheckbox extends WidgetType {
  constructor(checked) {
    super();
    this.checked = checked;
  }

  eq(other) { return this.checked === other.checked; }

  toDOM(view) {
    const checkbox = document.createElement("input");
    checkbox.type = "checkbox";
    checkbox.checked = this.checked;
    checkbox.className = "live-task";
    checkbox.setAttribute("aria-label", "Toggle task");
    checkbox.addEventListener("change", () => {
      const start = view.posAtDOM(checkbox);
      if (!/^\[[ xX]\]$/.test(view.state.sliceDoc(start, start + 3))) return;
      view.dispatch({ changes: { from: start + 1, to: start + 2, insert: checkbox.checked ? "x" : " " } });
    });
    return checkbox;
  }
}

class CodeLabel extends WidgetType {
  constructor(language, code) {
    super();
    this.language = language;
    this.code = code;
  }

  eq(other) { return this.language === other.language && this.code === other.code; }

  toDOM() {
    const button = document.createElement("button");
    button.type = "button";
    button.className = "live-code-label";
    button.textContent = this.language || "Plain text";
    button.setAttribute("aria-label", `Copy ${this.language || "plain text"} code`);
    button.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(this.code);
        button.textContent = "Copied";
      } catch {
        button.textContent = "Copy unavailable";
      }
    });
    return button;
  }
}

export function livePreview(render, loadImages) {
  const widget = (state, from, to, kind, block) => Decoration.replace({
    widget: new RenderedMarkdown(state.doc.sliceString(from, to), kind, render, loadImages),
    block, inclusive: block
  }).range(from, to);
  const active = (state, from, to) => state.selection.ranges.some((range) => range.from <= to && range.to >= from);
  const activeLine = (state, from, to) => active(state, state.doc.lineAt(from).from, state.doc.lineAt(to).to);
  const frontmatter = (state, previous) => {
    if (state.doc.line(1).text !== "---") return null;
    const prefix = state.doc.sliceString(0, Math.min(state.doc.length, 32768));
    const match = /^---\n[\s\S]*?\n---(?=\n|$)/.exec(prefix);
    if (!match) return null;
    const source = match[0];
    if (source === previous?.source) return previous;
    return { source, length: render(source, true).includes('class="properties"') ? source.length : 0 };
  };
  function blockCandidates(state, properties) {
    const candidates = [];
    if (properties) candidates.push({ from: 0, to: properties, kind: "Properties" });
    syntaxTree(state).iterate({
      enter(node) {
        const { name, from, to } = node;
        if (to <= properties) return false;
        if (!blockKinds.has(name) && name !== "FencedCode" && name !== "Blockquote") return;
        const line = state.doc.lineAt(from);
        const kind = name === "FencedCode"
          ? (/^\s*(?:`{3,}|~{3,})mermaid\s*$/i.test(line.text) ? "Diagram" : "CodeCard")
          : name === "Blockquote" && /^>\s*\[![\w-]+\]/.test(line.text) ? "Callout" : name;
        if (kind === "NoteDisplayMath" || kind === "NoteCommentBlock") {
          const source = state.doc.sliceString(from, to).trim();
          if (source.length < 4 || !source.endsWith(source.slice(0, 2))) return false;
        }
        if (blockKinds.has(kind) && from === line.from && to === state.doc.lineAt(to).to) {
          candidates.push({ from, to, kind });
          return false;
        }
      }
    });
    return candidates;
  }

  function blockDecorations(state, candidates) {
    const ranges = candidates.filter(({ from, to }) => !activeLine(state, from, to))
      .map(({ from, to, kind }) => widget(state, from, to, kind, true));
    return Decoration.set(ranges, true);
  }

  function inline(view) {
    const { state } = view;
    const ranges = [];
    const seen = new Set();
    const listIndent = new Map();
    const preserveSpacing = new Set();
    for (const viewport of view.visibleRanges) syntaxTree(state).iterate({
      ...viewport,
      enter(node) {
        const { name, from, to } = node;
        const key = `${name}:${from}:${to}`;
        if (seen.has(key)) return;
        seen.add(key);
        const line = state.doc.lineAt(from);
        const selected = active(state, from, to);
        if (/^(?:ATX|Setext)Heading[1-6]$/.test(name)) {
          ranges.push(Decoration.line({ class: `heading-${name.at(-1)}` }).range(line.from));
        }
        if (name === "FencedCode" || name === "Blockquote" || name === "ListItem") {
          const last = Math.min(state.doc.lineAt(to).number, state.doc.lineAt(viewport.to).number);
          const first = Math.max(line.number, state.doc.lineAt(viewport.from).number);
          const css = name === "FencedCode" ? "live-code-line" : "live-quote-line";
          const callout = name === "Blockquote" && /^>\s*\[!([\w-]+)\][+-]?\s*/.exec(line.text);
          const marker = name === "ListItem"
            && /^([ \t]*(?:[-+*]|\d+[.)])[ \t]+(?:\[[ xX]\][ \t]+)?)/.exec(line.text);
          for (let i = first; i <= last; i++) {
            const current = state.doc.line(i);
            if (name === "FencedCode") preserveSpacing.add(current.from);
            if (marker) {
              listIndent.set(current.from, marker[1].length);
            } else if (name !== "ListItem") {
              const calloutClass = callout
                ? ` callout-edit${i === line.number ? " callout-edit-title" : ""}` : "";
              ranges.push(Decoration.line({ class: css + calloutClass }).range(current.from));
            }
          }
        }
        if (name === "FencedCode" && line.number >= state.doc.lineAt(viewport.from).number) {
          const language = /^(?:\s*`{3,}|\s*~{3,})\s*(\S*)/.exec(line.text)?.[1] ?? "";
          const body = node.node.getChild("CodeText");
          if (body && language.toLowerCase() !== "mermaid") {
            const label = new CodeLabel(language, state.doc.sliceString(body.from, body.to));
            ranges.push(Decoration.widget({ widget: label, side: 1 }).range(line.to));
          }
        }
        if (name === "NoteTag") {
          ranges.push(Decoration.mark({ class: "note-tag" }).range(from, to));
        } else if (name === "FootnoteReference") {
          ranges.push(Decoration.mark({ class: "live-footnote" }).range(from, to));
        } else if (inlineStyles[name]) {
          ranges.push(Decoration.mark({ class: inlineStyles[name] }).range(from, to));
        }
        if (!selected && name === "TaskMarker") {
          const checked = state.sliceDoc(from + 1, from + 2).toLowerCase() === "x";
          ranges.push(Decoration.replace({ widget: new TaskCheckbox(checked) }).range(from, to));
          return false;
        }
        if (!selected && name === "ListMark" && /^[-+*]$/.test(state.doc.sliceString(from, to))) {
          const task = /^ +\[[ xX]\]/.test(state.doc.sliceString(to, line.to));
          ranges.push(task && !activeLine(state, from, to)
            ? Decoration.replace({}).range(from, to)
            : Decoration.mark({ class: "live-bullet" }).range(from, to));
        }
        if (!selected && (name === "Link" || name === "Image") && to <= line.to) {
          if (name === "Image" && !node.node.getChild("URL")) return;
          if (name === "Link" && !node.node.getChild("URL")) return;
        }
        if (!selected && inlineKinds.has(name) && to <= line.to) {
          ranges.push(widget(state, from, to, name, false));
          return false;
        }
        const parent = node.node.parent;
        if (!selected && name === "FootnoteReference") {
          ranges.push(Decoration.replace({}).range(from, from + 2), Decoration.replace({}).range(to - 1, to));
        }
        const structural = name === "HeaderMark" || name === "QuoteMark";
        if ((!selected && name === "NoteComment" && to <= line.to)
          || (markers.has(name) && parent?.name !== "FencedCode"
            && !(structural ? selected : active(state, parent?.from ?? from, parent?.to ?? to)))) {
          const end = structural && state.doc.sliceString(to, to + 1) === " " ? to + 1 : to;
          ranges.push(Decoration.replace({}).range(from, end));
        }
      }
    });
    const blankLines = new Set();
    for (const viewport of view.visibleRanges) {
      const last = state.doc.lineAt(viewport.to).number;
      for (let i = state.doc.lineAt(viewport.from).number; i <= last; i++) {
        const line = state.doc.line(i);
        if (!line.length && !preserveSpacing.has(line.from) && !active(state, line.from, line.to)) {
          blankLines.add(line.from);
        }
      }
    }
    for (const position of blankLines) ranges.push(Decoration.line({ class: "live-gap" }).range(position));
    for (const [position, indent] of listIndent) {
      ranges.push(Decoration.line({
        class: "live-list-line",
        attributes: { style: `--list-indent: ${indent}ch` }
      }).range(position));
    }
    return Decoration.set(ranges, true);
  }

  const blockField = StateField.define({
    create(state) {
      const properties = frontmatter(state);
      const candidates = blockCandidates(state, properties?.length ?? 0);
      return { properties, candidates, decorations: blockDecorations(state, candidates) };
    },
    update(value, transaction) {
      const { startState, state, docChanged } = transaction;
      const changed = docChanged || syntaxTree(startState) !== syntaxTree(state);
      const properties = docChanged ? frontmatter(state, value.properties) : value.properties;
      const candidates = changed ? blockCandidates(state, properties?.length ?? 0) : value.candidates;
      return changed || !state.selection.eq(startState.selection)
        ? { properties, candidates, decorations: blockDecorations(state, candidates) } : value;
    },
    provide: (field) => EditorView.decorations.from(field, (value) => value.decorations)
  });
  const viewportPlugin = ViewPlugin.fromClass(class {
    constructor(view) { this.decorations = inline(view); }
    update(update) {
      if (update.docChanged || update.viewportChanged || update.selectionSet
        || syntaxTree(update.startState) !== syntaxTree(update.state)) this.decorations = inline(update.view);
    }
  }, { decorations: (plugin) => plugin.decorations });
  return [blockField, viewportPlugin];
}
