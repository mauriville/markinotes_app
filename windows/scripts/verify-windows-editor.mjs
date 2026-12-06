import { chromium } from "../../editor/node_modules/playwright/index.mjs";

const browser = await chromium.connectOverCDP(`http://127.0.0.1:${process.argv[2]}`, { timeout: 5000 });
try {
  const page = browser.contexts().flatMap(context => context.pages())
    .find(page => page.url() === "https://editor.markinotes.invalid/index.html");
  page.setDefaultTimeout(10000);
  await page.waitForFunction(() => document.querySelector("#editor")?.textContent.includes("Editor checks") ||
    document.querySelector("#preview h1")?.textContent === "Editor checks");
  await page.evaluate(() => {
    window.setMode("source");
    const bridge = window.chrome.webview;
    const post = bridge.postMessage.bind(bridge);
    bridge.postMessage = message => {
      if (message.type === "status") window.lastSmokeStatus = message;
      post(message);
    };
  });
  await page.locator(".cm-content").focus();
  await page.keyboard.press("Control+End");
  await page.waitForFunction(() => Number(window.lastSmokeStatus?.words) > 20_000);
  const initialWords = await page.evaluate(() => Number(window.lastSmokeStatus.words));
  await page.keyboard.insertText(" smokeword");
  await page.waitForFunction(initial => Number(window.lastSmokeStatus?.words) === initial + 1, initialWords);

  await page.evaluate(() => window.setMode("reading"));
  await page.waitForFunction(() => document.querySelector("#preview .mermaid-diagram img")?.naturalWidth > 0);
  await page.locator("#preview a.missing-note", { hasText: "Missing test note" }).waitFor();
  await page.locator("#preview").getByRole("link", { name: "Meeting notes" }).click({ modifiers: ["Control"] });
  await page.waitForFunction(() => [...document.querySelectorAll("#preview h1, .cm-content .cm-line")]
    .some(line => line.textContent.trim().replace(/^# /, "") === "Meeting notes"));
  console.log("Verified large-note word counts, packaged Mermaid, missing-link styling, and Ctrl-click in WebView2.");
} finally {
  await browser.close();
}
