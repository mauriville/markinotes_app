import { webkit } from "@playwright/test";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { pathToFileURL } from "node:url";

const [notePath, ...editorPaths] = process.argv.slice(2);
if (!notePath || !editorPaths.length) {
  console.error("Usage: node editor/scripts/bench-typing.mjs <note.md> <index.html> [comparison-index.html]");
  process.exit(1);
}

const text = await readFile(notePath, "utf8");
const builds = editorPaths.map((path) => resolve(path));
const modes = ["source", "livePreview"];
const rounds = 4;
const keystrokes = 40;
const warmup = 5;
const results = new Map();
const browser = await webkit.launch();

try {
  for (let round = 0; round < rounds; round++) {
    const order = round % 2 ? builds.toReversed() : builds;
    for (const mode of modes) {
      for (const build of order) {
        const page = await browser.newPage();
        try {
          await page.addInitScript(() => {
            window.typingSamples = [];
            let sample;
            window.webkit ??= {};
            window.webkit.messageHandlers ??= {};
            window.webkit.messageHandlers.editor = {
              postMessage(message) {
                if (message.type === "change" && sample) {
                  sample.change = performance.now() - sample.start;
                }
              }
            };
            document.addEventListener("keydown", (event) => {
              if (event.key !== "a") return;
              const current = { start: performance.now() };
              sample = current;
              window.typingSamples.push(current);
              requestAnimationFrame(() => requestAnimationFrame(() => {
                current.frame = performance.now() - current.start;
              }));
            }, { capture: true });
          });
          await page.goto(pathToFileURL(build).href);
          await page.evaluate(({ text, mode }) => {
            window.setMode(mode);
            window.loadNote({ token: "benchmark", text, focus: true });
          }, { text, mode });
          await page.waitForTimeout(800);
          for (let i = 0; i < keystrokes; i++) {
            await page.keyboard.press("a");
            await page.waitForTimeout(30 + (i * 7) % 23);
          }
          await page.waitForFunction((count) => window.typingSamples.length === count &&
            window.typingSamples.every(({ frame }) => frame !== undefined), keystrokes);
          const samples = await page.evaluate(() => window.typingSamples);
          if (samples.some(({ change }) => change === undefined)) {
            throw new Error(`An edit did not report its change immediately: ${mode}, ${build}`);
          }
          const key = `${mode}: ${build}`;
          if (!results.has(key)) results.set(key, []);
          results.get(key).push(...samples.slice(warmup));
        } finally {
          await page.close();
        }
      }
    }
  }
} finally {
  await browser.close();
}

function percentile(samples, field, fraction) {
  const sorted = samples.map((sample) => sample[field]).sort((a, b) => a - b);
  return sorted[Math.ceil(sorted.length * fraction) - 1].toFixed(1);
}

console.log("Headless WebKit, milliseconds. Frames are a responsiveness proxy; the native bridge is mocked.");
console.table([...results].map(([build, samples]) => ({
  build,
  samples: samples.length,
  "change median": percentile(samples, "change", 0.5),
  "change p95": percentile(samples, "change", 0.95),
  "two frames median": percentile(samples, "frame", 0.5),
  "two frames p95": percentile(samples, "frame", 0.95)
})));
