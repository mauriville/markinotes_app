import { chromium } from "../../editor/node_modules/playwright/index.mjs";

const browser = await chromium.connectOverCDP(`http://127.0.0.1:${process.argv[2]}`, { timeout: 5000 });
try {
  const page = browser.contexts().flatMap(context => context.pages())
    .find(page => page.url().startsWith("https://editor.markinotes.invalid/"));
  await page.waitForFunction(() => {
    const audio = document.querySelector("#preview audio");
    const pdf = document.querySelector("#preview img.attachment-pdf-page");
    return audio?.duration === 10 && audio.seekable.length && pdf?.naturalWidth > 0;
  }, null, { timeout: 5000 }).catch(async error => {
    const state = await page.evaluate(() => ({
      mode: document.querySelector("#preview")?.hidden,
      audio: [...document.querySelectorAll("#preview audio")].map(a => [a.duration, a.error?.message]),
      cards: [...document.querySelectorAll("#preview .attachment-embed")].map(a => a.textContent),
      missing: [...document.querySelectorAll("#preview .attachment-unavailable")].map(a => a.textContent)
    }));
    console.log(JSON.stringify(state, null, 2));
    throw error;
  });
  await page.evaluate(() => { document.querySelector("#preview audio").currentTime = 7; });
  await page.waitForFunction(() => {
    const audio = document.querySelector("#preview audio");
    return audio.currentTime === 7 && !audio.seeking;
  }, null, { timeout: 5000 });
  console.log("WebView2 rendered the PDF thumbnail and sought to 7 seconds.");
} finally {
  await browser.close();
}
