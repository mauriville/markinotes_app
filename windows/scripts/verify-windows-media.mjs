import { chromium } from "../../editor/node_modules/playwright/index.mjs";

const browser = await chromium.connectOverCDP(`http://127.0.0.1:${process.argv[2]}`, { timeout: 5000 });
try {
  const page = browser.contexts().flatMap(context => context.pages())
    .find(page => page.url().startsWith("https://editor.markinotes.invalid/"));
  await page.waitForFunction(() => {
    const audio = document.querySelector("#preview audio");
    const pdf = document.querySelector("#preview img.attachment-pdf-page");
    return audio?.duration === 10 && audio.seekable.length && pdf?.naturalWidth > 0;
  }, null, { timeout: 5000 });
  await page.evaluate(() => { document.querySelector("#preview audio").currentTime = 7; });
  await page.waitForFunction(() => {
    const audio = document.querySelector("#preview audio");
    return audio.currentTime === 7 && !audio.seeking;
  }, null, { timeout: 5000 });
  console.log("WebView2 rendered the PDF thumbnail and sought to 7 seconds.");
} finally {
  await browser.close();
}
