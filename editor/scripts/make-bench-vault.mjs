import { mkdir, mkdtemp, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

// Usage: node editor/scripts/make-bench-vault.mjs [new-directory]
const destination = process.argv[2];
const root = destination ? resolve(destination) : await mkdtemp(join(tmpdir(), "markinotes-bench-"));
if (destination) await mkdir(root);

const folders = 50;
const notesPerFolder = 100;
const name = (index) => `Note ${String(index).padStart(4, "0")}`;
for (let folder = 0; folder < folders; folder++) {
  const directory = join(root, `Folder ${String(folder).padStart(2, "0")}`);
  await mkdir(directory);
  await Promise.all(Array.from({ length: notesPerFolder }, (_, offset) => {
    const index = folder * notesPerFolder + offset;
    const title = name(index);
    const next = name((index + 1) % (folders * notesPerFolder));
    const body = index % 1000 === 0
      ? "```mermaid\nflowchart TD\n  A --> B\n```\n"
      : "- [ ] Review this note.\n";
    return writeFile(join(directory, `${title}.md`),
      `---\naliases: ["Benchmark ${index}"]\n---\n# ${title}\n\nSee [[${next}]].\n\n${body}`,
      { flag: "wx" });
  }));
}

const paragraph = "A benchmark paragraph with **formatting** and a [[Note 0000|wiki link]].\n\n";
await writeFile(join(root, "Large note.md"),
  `# Large note\n\n${paragraph.repeat(Math.ceil(1_000_000 / paragraph.length))}`,
  { flag: "wx" });
console.log(root);
