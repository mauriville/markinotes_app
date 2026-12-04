import { Decoration, EditorView, WidgetType } from "@codemirror/view";
import { StateField } from "@codemirror/state";
import { syntaxTree } from "@codemirror/language";

const inlineStyles = {
  StrongEmphasis: "strong",
  Emphasis: "emphasis",
  InlineCode: "code",
  Strikethrough: "strike",
  Highlight: "highlight"
};
const blockKinds = new Set(["Table", "HorizontalRule", "FencedCode", "Blockquote"]);
const inlineKinds = new Set(["Image", "Link", "Autolink", "URL"]);
const markers = new Set(["HeaderMark", "EmphasisMark", "CodeMark", "StrikethroughMark", "HighlightMark"]);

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
    element.innerHTML = this.render(this.source, block);
    this.loadImages(element, view);
    if (block || this.kind === "Image") {
      element.title = "Click to edit Markdown";
      element.addEventListener("click", (event) => {
        if (event.target.closest("a, input, button")) return;
        view.dispatch({ selection: { anchor: view.posAtDOM(element) } });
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

export function livePreview(render, loadImages) {
  function decorations(state) {
    const ranges = [];
    const activeLines = state.selection.ranges.map(({ from, to }) => [
      state.doc.lineAt(from).from, state.doc.lineAt(to).to
    ]);
    const isActive = (from, to) => activeLines.some(([start, end]) => from <= end && to >= start);
    const replace = (from, to, kind, block = false) => {
      const widget = new RenderedMarkdown(state.sliceDoc(from, to), kind, render, loadImages);
      ranges.push(Decoration.replace({ widget, block, inclusive: false }).range(from, to));
    };

    syntaxTree(state).iterate({
      enter(node) {
        const { name, from, to } = node;
        const active = isActive(from, to);
        const line = state.doc.lineAt(from);
        // Leading container markers need to remain editable (for example a table inside a list).
        if (blockKinds.has(name) && !active && from === line.from && to === state.doc.lineAt(to).to) {
          replace(from, to, name, true);
          return false;
        }
        if (/^ATXHeading[1-6]$/.test(name)) {
          ranges.push(Decoration.line({ class: `heading-${name.at(-1)}` }).range(line.from));
        }
        if (inlineStyles[name]) {
          ranges.push(Decoration.mark({ class: inlineStyles[name] }).range(from, to));
        }
        if (!active && name === "TaskMarker") {
          const checked = state.sliceDoc(from + 1, from + 2).toLowerCase() === "x";
          ranges.push(Decoration.replace({ widget: new TaskCheckbox(checked) }).range(from, to));
          return false;
        }
        if (!active && (name === "Link" || name === "Image") && to <= line.to) {
          const source = state.sliceDoc(from, to);
          const wiki = name === "Link" && from > line.from && state.sliceDoc(from - 1, from) === "["
            && state.sliceDoc(to, to + 1) === "]";
          if (wiki) {
            replace(from - 1, to + 1, name);
            return false;
          }
          if (name === "Image" && !node.node.getChild("URL")) return;
          if (name === "Link" && !node.node.getChild("URL")) return;
        }
        if (!active && inlineKinds.has(name) && to <= line.to) {
          replace(from, to, name);
          return false;
        }
        if (!active && markers.has(name)) {
          ranges.push(Decoration.replace({}).range(from, to));
        }
      }
    });
    return Decoration.set(ranges, true);
  }

  return StateField.define({
    create: decorations,
    update(value, transaction) {
      const { startState, state, docChanged } = transaction;
      return docChanged || !state.selection.eq(startState.selection)
        || syntaxTree(startState) !== syntaxTree(state) ? decorations(state) : value;
    },
    provide: (field) => EditorView.decorations.from(field)
  });
}
