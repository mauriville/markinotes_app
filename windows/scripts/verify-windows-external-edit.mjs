import { chromium } from "../../editor/node_modules/playwright/index.mjs";
import { readFile, writeFile } from "node:fs/promises";

const [port, notePath] = process.argv.slice(2);
const browser = await chromium.connectOverCDP(`http://127.0.0.1:${port}`, { timeout: 5000 });
try {
  const page = browser.contexts().flatMap(context => context.pages())
    .find(page => page.url() === "https://editor.markinotes.invalid/index.html");
  page.setDefaultTimeout(15000);

  // Put the caret at the end of the second line and type something that can be undone.
  await page.evaluate(() => window.setMode("source"));
  await page.waitForFunction(() => !document.querySelector("#preview") || document.querySelector("#preview").hidden);
  await page.locator(".cm-content").focus();
  await page.keyboard.press("Control+Home");
  await page.keyboard.press("ArrowDown");
  await page.keyboard.press("End");
  await page.keyboard.type(" typed-in-app");
  const typed = await page.evaluate(() => document.querySelector(".cm-content").textContent);
  if (!typed.includes("typed-in-app")) throw new Error(`Editor did not accept typing: ${typed}`);

  // Wait for autosave so the app is idle before the outside edit arrives.
  const deadline = Date.now() + 15000;
  for (;;) {
    if ((await readFile(notePath, "utf8")).includes("typed-in-app")) break;
    if (Date.now() > deadline) throw new Error("Autosave did not finish before the outside edit.");
    await new Promise(resolve => setTimeout(resolve, 100));
  }

  // Change the file from outside while the note is open.
  const original = await readFile(notePath, "utf8");
  await writeFile(notePath, `${original}\nAppended by another program.`);

  // The note should update in place: the outside line appears, and the app must not reload it.
  await page.waitForFunction(() => !document.body.inert &&
    document.querySelector(".cm-content").textContent.includes("Appended by another program."),
    null, { timeout: 15000 });

  // Typing continues at the caret, which proves the document was not reloaded.
  await page.keyboard.type("!");
  const merged = await page.evaluate(() => document.querySelector(".cm-content").textContent);
  if (!merged.includes("typed-in-app!")) throw new Error(`Caret moved during the merge: ${merged}`);

  // Undo removes the typing but never the merged line.
  await page.keyboard.press("Control+z");
  await page.keyboard.press("Control+z");
  const undone = await page.evaluate(() => document.querySelector(".cm-content").textContent);
  if (undone.includes("typed-in-app") || !undone.includes("Appended by another program.")) {
    throw new Error(`Undo history did not survive the merge: ${undone}`);
  }
  console.log("Outside edit merged in place: caret and undo history survived.");
} finally {
  await browser.close();
}
