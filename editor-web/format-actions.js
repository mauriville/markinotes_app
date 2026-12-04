import { syntaxTree } from "@codemirror/language";

export const inlineFormats = {
  bold: ["**", "**"], italic: ["*", "*"], underline: ["<u>", "</u>"],
  strike: ["~~", "~~"], highlight: ["==", "=="], code: ["`", "`"]
};

const paragraphFormats = {
  title: "# ", heading: "## ", subheading: "### ", body: "",
  bullet: "- ", numbered: "1. ", quote: "> ", checklist: "- [ ] "
};
const linePattern = /^([ \t]*)(?:(#{1,6} |[-*+] (?:\[[ xX]\] )?|\d+[.)] |> ?))?/;

function selectedLines(state) {
  const { from, to } = state.selection.main;
  const first = state.doc.lineAt(from).number;
  const end = state.doc.lineAt(to);
  const last = Math.max(first, end.number - (to > from && to === end.from ? 1 : 0));
  return Array.from({ length: last - first + 1 }, (_, i) => state.doc.line(first + i));
}

export function inlinePair(state, range, [left, right]) {
  const line = state.doc.lineAt(range.from);
  if (range.to > line.to) return null;
  const escape = (text) => text.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const pattern = new RegExp(`${escape(left)}(\\S(?:.*?\\S)?)${escape(right)}`, "g");
  for (const match of line.text.matchAll(pattern)) {
    const from = line.from + match.index;
    const to = from + match[0].length;
    if (left === "*" && (line.text[match.index - 1] === "*" || line.text[match.index + match[0].length] === "*")) continue;
    if ((range.from >= from + left.length && range.to <= to - right.length)
        || (range.empty && range.from === to)
        || (range.from === from && range.to === to)) return { from, to };
  }
  return null;
}

function tableAt(state) {
  const line = state.doc.lineAt(state.selection.main.head);
  let node = syntaxTree(state).resolveInner(state.selection.main.head, 0);
  while (node && node.name !== "Table") node = node.parent;
  if (!node) return null;
  const parse = (row) => row.text.trim().replace(/^\|/, "").replace(/(?<!\\)\|$/, "")
    .split(/(?<!\\)\|/).map((cell) => cell.trim());
  const start = state.doc.lineAt(node.from).number;
  const end = state.doc.lineAt(node.to).number;
  // Editing these as standalone tables would remove their quote/list container.
  if (node.parent?.name !== "Document" || end <= start) return null;
  const rows = Array.from({ length: end - start + 1 }, (_, i) => parse(state.doc.line(start + i)));
  const width = rows[0].length;
  if (rows[1].length !== width) return null;
  const offset = state.selection.main.head - line.from;
  const separators = [...line.text.matchAll(/(?<!\\)\|/g)].filter(({ index }) => index < offset).length;
  const column = Math.min(width - 1, Math.max(0, separators - Number(line.text.trimStart().startsWith("|"))));
  return { from: state.doc.line(start).from, to: state.doc.line(end).to, row: line.number - start, column, rows, width };
}

export function formatState(state, codeBlock) {
  const line = state.doc.lineAt(state.selection.main.head);
  const marker = linePattern.exec(line.text)[2] ?? "";
  const paragraph = codeBlock ? "mono" : /^[-*+] \[[ xX]\]/.test(marker) ? "checklist"
    : /^[-*+] /.test(marker) ? "bullet" : /^\d/.test(marker) ? "numbered"
      : marker.startsWith(">") ? "quote"
        : Object.keys(paragraphFormats).find((key) => paragraphFormats[key] === marker) ?? "body";
  const table = tableAt(state);
  return {
    paragraph,
    active: Object.keys(inlineFormats).filter((key) => inlinePair(state, state.selection.main, inlineFormats[key])).join(","),
    table: table ? "yes" : "no",
    deleteRow: table?.row >= 2 ? "yes" : "no",
    deleteColumn: table?.width > 1 ? "yes" : "no"
  };
}

export function applyBlock(view, action, codeBlock) {
  const { state } = view;
  const lines = selectedLines(state);
  const from = lines[0].from;
  const to = lines.at(-1).to;
  if (action === "mono") {
    if (codeBlock) {
      const source = state.sliceDoc(codeBlock.from, codeBlock.to);
      const body = source.split(/\r?\n/).slice(1, /(?:^|\n)[ \t]*(?:`{3,}|~{3,})[ \t]*$/.test(source) ? -1 : undefined).join("\n");
      view.dispatch({ changes: { from: codeBlock.from, to: codeBlock.to, insert: body },
        selection: { anchor: codeBlock.from } });
    } else {
      const fence = "`".repeat(Math.max(3, ...lines.flatMap(({ text }) =>
        [...text.matchAll(/`+/g)].map(([run]) => run.length + 1))));
      view.dispatch({ changes: { from, to, insert: `${fence}\n${state.doc.sliceString(from, to)}\n${fence}` },
        selection: { anchor: from + fence.length + 1 } });
    }
    return true;
  }
  if (!(action in paragraphFormats)) return false;
  if (action === "body" && codeBlock) return applyBlock(view, "mono", codeBlock);
  const clearChecklist = action === "checklist" && lines.every(({ text }) => /^[ \t]*[-*+] \[[ xX]\] /.test(text));
  const changes = state.changes(lines.flatMap((line, index) => {
    const [, indent, current = ""] = linePattern.exec(line.text);
    const marker = clearChecklist ? "" : action === "numbered" ? `${index + 1}. ` : paragraphFormats[action];
    if (current === marker || (action === "checklist" && !clearChecklist && /^\S \[[ xX]\] /.test(current))) return [];
    const start = line.from + indent.length;
    return [{ from: start, to: start + current.length, insert: marker }];
  }));
  view.dispatch({ changes, selection: state.selection.map(changes, 1) });
  return true;
}

export function applyTable(view, action) {
  const { state } = view;
  const table = tableAt(state);
  if (!table) {
    if (action !== "table") return false;
    const line = state.doc.lineAt(state.selection.main.head);
    const prefix = line.text ? "\n\n" : "";
    view.dispatch({ changes: { from: line.to, insert: `${prefix}| Column 1 | Column 2 |\n| --- | --- |\n|  |  |` },
      selection: { anchor: line.to + prefix.length + 2 } });
    return true;
  }
  const { rows, width, row, column, from, to } = table;
  rows.forEach((cells) => {
    while (cells.length < width) cells.push("");
  });
  if (action === "add-row") rows.splice(Math.max(2, row + 1), 0, Array(width).fill(""));
  else if (action === "delete-row" && row >= 2) rows.splice(row, 1);
  else if (action === "add-column") rows.forEach((cells, index) => cells.splice(column + 1, 0, index === 1 ? "---" : ""));
  else if (action === "delete-column" && width > 1) rows.forEach((cells) => cells.splice(column, 1));
  else return false;
  const rendered = rows.map((cells) => `| ${cells.join(" | ")} |`);
  const target = Math.min(row, rendered.length - 1);
  const offset = rendered.slice(0, target).reduce((sum, text) => sum + text.length + 1, 0);
  view.dispatch({ changes: { from, to, insert: rendered.join("\n") }, selection: { anchor: from + offset + 2 } });
  return true;
}

export function moveTableCell(view, direction) {
  const { state } = view;
  const table = tableAt(state);
  if (!table) return false;
  let row = table.row;
  let column = table.column + direction;
  if (column < 0 || column >= table.width || row === 1) {
    row += direction;
    if (row === 1) row += direction;
    column = direction > 0 ? 0 : table.width - 1;
  }
  if (row < 0 || row >= table.rows.length) return false;
  const line = state.doc.line(state.doc.lineAt(table.from).number + row);
  const separators = [...line.text.matchAll(/(?<!\\)\|/g)];
  const index = column - Number(!line.text.trimStart().startsWith("|"));
  const from = index < 0 ? 0 : (separators[index]?.index ?? line.length - 1) + 1;
  const next = separators[index + 1]?.index ?? line.length;
  const offset = line.text.slice(from, next).search(/\S/);
  view.dispatch({ selection: { anchor: line.from + from + (offset < 0 ? Math.min(1, next - from) : offset) },
    scrollIntoView: true });
  return true;
}
