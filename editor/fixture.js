export const fixture = [
  "---", "status: draft", "topics: [notes, design]", "---", "",
  "# Field notes", "",
  "A quiet place to write, with [[Field notes#Examples|a link to examples]], **bold**, *emphasis*,",
  "==highlighting==, <kbd>⌘E</kbd>, $E = mc^2$ and #design/editor.", "",
  "## Examples", "",
  "- [ ] Edit this task",
  "  - An indented item",
  "- Another item with a note reference.[^sample]", "",
  "> [!tip]+ A keyboard shortcut",
  "> Press **Command–E** to switch modes.", "",
  "| Mode | Purpose |", "| --- | --- |", "| Source | Edit Markdown |", "| Reading | Read the note |", "",
  "```javascript", "const note = { title: 'Field notes' };", "```", "",
  "$$", "\\sum_{k=1}^n k = \\frac{n(n+1)}{2}", "$$", "",
  "<details><summary>Extra context</summary><p>A small disclosure.</p></details>", "",
  "%% Hidden comment %%", "", "A referenceable paragraph. ^sample-block", "",
  "[^sample]: A footnote."
].join("\n");
