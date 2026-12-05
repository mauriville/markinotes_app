import MarkdownIt from "markdown-it";
import hljs from "highlight.js/lib/core";
import javascript from "highlight.js/lib/languages/javascript";
import typescript from "highlight.js/lib/languages/typescript";
import python from "highlight.js/lib/languages/python";
import bash from "highlight.js/lib/languages/bash";
import swift from "highlight.js/lib/languages/swift";
import json from "highlight.js/lib/languages/json";
import yaml from "highlight.js/lib/languages/yaml";
import { markdownExtras, sanitizeMarkdown } from "./markdown-extras.js";
import { fileEmbed, imagePath, wikiLink } from "./note-syntax.js";

for (const [name, language] of Object.entries({ javascript, typescript, python, bash, swift, json, yaml })) {
  hljs.registerLanguage(name, language);
}
const renderer = new MarkdownIt({
  html: true,
  linkify: true,
  highlight: (code, language) => hljs.getLanguage(language)
    ? hljs.highlight(code, { language, ignoreIllegals: true }).value : ""
});
markdownExtras(renderer);
renderer.inline.ruler.before("emphasis", "highlight", (state, silent) => {
  const match = /^==(\S(?:[^\n]*?\S)?)==/.exec(state.src.slice(state.pos, state.posMax));
  if (!match) return false;
  if (!silent) {
    const start = state.pos;
    const end = state.posMax;
    state.push("mark_open", "mark", 1);
    state.pos += 2;
    state.posMax = start + match[0].length - 2;
    state.md.inline.tokenize(state);
    state.posMax = end;
    state.push("mark_close", "mark", -1);
    state.pos = start + match[0].length;
  } else {
    state.pos += match[0].length;
  }
  return true;
});
renderer.renderer.rules.image = (tokens, index) => {
  const token = tokens[index];
  const escape = renderer.utils.escapeHtml;
  const source = token.attrGet("src");
  const address = escape(source);
  const size = /\|(\d{1,4})(?:x(\d{1,4}))?$/i.exec(token.content);
  const alt = size ? token.content.slice(0, size.index) : token.content;
  if (/\.(?:pdf|mp3|m4a|wav|ogg|oga|opus|flac|aac|mp4|m4v|mov|webm|ogv)(?:#.*)?$/i.test(source)) {
    return `<span class="attachment-embed" data-attachment-path="${address}">${escape(alt)}</span>`;
  }
  return `<img data-image-path="${address}" alt="${escape(alt)}"${dimensions(size?.[1], size?.[2])}>`;
};
function dimensions(width, height) {
  return `${Number(width) > 0 ? ` width="${width}"` : ""}${Number(height) > 0 ? ` height="${height}"` : ""}`;
}
renderer.core.ruler.after("inline", "tasks", ({ tokens }) => {
  for (let i = 2; i < tokens.length; i++) {
    const token = tokens[i];
    const first = token.children?.[0];
    if (tokens[i - 2].type !== "list_item_open" || first?.type !== "text") continue;
    const task = /^\[([ xX])\] /.exec(first.content);
    if (!task) continue;
    tokens[i - 2].attrJoin("class", "task-item");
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
renderer.inline.ruler.before("image", "wiki-image", (state, silent) => {
  const match = fileEmbed.exec(state.src.slice(state.pos, state.posMax));
  if (!match || /\.md$/i.test(match[1])) return false;
  if (!silent) {
    const token = state.push("wiki_image", "img", 0);
    token.meta = { path: match[1], width: match[2], height: match[3] };
  }
  state.pos += match[0].length;
  return true;
});
renderer.renderer.rules.wiki_image = (tokens, index) => {
  const { path, width, height } = tokens[index].meta;
  const address = path.split("/").map(encodeURIComponent).join("/");
  if (!imagePath.test(path)) {
    return `<span class="attachment-embed" data-attachment-path="note:${renderer.utils.escapeHtml(address)}">${renderer.utils.escapeHtml(path)}</span>`;
  }
  return `<img data-image-path="note:${renderer.utils.escapeHtml(address)}" alt="${renderer.utils.escapeHtml(path)}"` +
    `${dimensions(width, height)}>`;
};
renderer.core.ruler.push("source_lines", ({ tokens }) => {
  for (const token of tokens) {
    if (token.level === 0 && token.map && token.tag && token.type !== "html_block") {
      token.attrSet("data-source-line", token.map[0] + 1);
    }
  }
});
renderer.inline.ruler.before("link", "wiki-link", (state, silent) => {
  const match = wikiLink.exec(state.src.slice(state.pos, state.posMax));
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

export function renderMarkdown(source, block = true) {
  return sanitizeMarkdown(block ? renderer.render(source) : renderer.renderInline(source));
}
