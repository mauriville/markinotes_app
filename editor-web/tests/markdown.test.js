import assert from "node:assert/strict";
import test from "node:test";
import { JSDOM } from "jsdom";
import { parser } from "@lezer/markdown";
import { noteSyntax } from "../note-syntax.js";

globalThis.window = new JSDOM("").window;
const { renderMarkdown } = await import("../markdown-renderer.js");
const parse = (source) => parser.configure(noteSyntax).parse(source).toString();

test("editor and renderer agree on wiki links, images, tags, comments, and math", () => {
  const source = "[[Note#Title|label]] ![[my photo.png|300]] #tag/sub %% hidden %% $x^2$";
  const tree = parse(source);
  for (const node of ["WikiLink", "WikiImage", "NoteTag", "NoteComment", "NoteMath"]) assert.match(tree, new RegExp(node));
  const html = renderMarkdown(source);
  assert.match(html, /href="note:Note%23Title">label/);
  assert.match(html, /data-image-path="note:my%20photo\.png"[^>]*width="300"/);
  assert.match(html, /class="note-tag">#tag\/sub/);
  assert.doesNotMatch(html, /hidden/);
  assert.match(html, /<math/);
});

test("renders nested highlighting, properties, and collapsible callouts", () => {
  const html = renderMarkdown("---\nstatus: draft\n---\n\n==**bold**==\n\n> [!warning]- Check this\n> Context");
  assert.match(html, /<mark><strong>bold<\/strong><\/mark>/);
  assert.match(html, /<dt>status<\/dt><dd>draft<\/dd>/);
  assert.match(html, /<details class="callout callout-warning"[^>]*>(?!.*\bopen=)/);
  assert.match(html, /Check this<\/summary>[\s\S]*Context/);
});

test("math is escaped on error and code is never interpreted as note syntax", () => {
  assert.match(renderMarkdown("$\\unsupported$"), /class="math-error"/);
  assert.doesNotMatch(renderMarkdown("```\n$y$ #tag [[note]]\n```"), /<math|class="note-tag"|href="note:/);
});

test("renders attachment placeholders and Obsidian image sizes", () => {
  const source = "![[report.pdf]] ![[memo.m4a]] ![[clip.mp4]] ![[sheet.csv]]";
  assert.match(parse(source), /WikiAttachment/);
  const html = renderMarkdown(source);
  for (const name of ["report.pdf", "memo.m4a", "clip.mp4", "sheet.csv"]) {
    assert.ok(html.includes(`data-attachment-path="note:${name}"`));
  }
  assert.match(renderMarkdown("![[photo.png|300x200]]"), /width="300" height="200"/);
  assert.match(renderMarkdown("![Alt text|320](photo.png)"), /alt="Alt text" width="320"/);
});
