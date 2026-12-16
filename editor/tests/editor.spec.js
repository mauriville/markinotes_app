import { test, expect } from "@playwright/test";
import { fixture } from "../fixture.js";

const pageURL = new URL("../dist/index.html", import.meta.url).href;

for (const colorScheme of ["light", "dark"]) {
  test(`applies color themes to the editor and reader in ${colorScheme} mode`, async ({ page }) => {
    await page.emulateMedia({ colorScheme });
    await page.addInitScript(() => { window.initialColorTheme = "green"; });
    await page.goto(pageURL);
    const editor = page.locator("#editor");
    const root = page.locator("html");
    const paper = page.locator("body");
    const green = colorScheme === "light" ? "rgb(39, 100, 71)" : "rgb(145, 207, 170)";
    const rose = colorScheme === "light" ? "rgb(153, 60, 98)" : "rgb(242, 164, 196)";
    const blue = colorScheme === "light" ? "rgb(37, 92, 168)" : "rgb(138, 186, 255)";
    const paperColor = () => paper.evaluate(element => getComputedStyle(element).backgroundColor);

    await expect(root).toHaveAttribute("data-theme", "green");
    const greenPaper = await paperColor();
    await page.evaluate(() => window.loadNote({ token: "theme", text: "# Note\n\n#topic\n\n> A quotation", focus: false }));
    await expect(editor.locator(".note-tag")).toHaveCSS("color", green);

    await page.evaluate(() => window.setTheme("rose"));
    await expect(editor.locator(".note-tag")).toHaveCSS("color", rose);
    expect(await paperColor()).not.toBe(greenPaper);
    await page.evaluate(() => window.setMode("reading"));
    const quote = page.locator("#preview blockquote");
    await expect(quote).toHaveCSS("border-inline-start-color", rose);

    await page.evaluate(() => window.setTheme("invalid"));
    await expect(root).toHaveAttribute("data-theme", "blue");
    await expect(quote).toHaveCSS("border-inline-start-color", blue);
  });
}

test("WebView2 receives ready and changes, and uses Ctrl-click for links", async ({ page }) => {
  await page.addInitScript(() => {
    window.messages = [];
    window.chrome ??= {};
    window.chrome.webview = { postMessage: (message) => window.messages.push(message) };
  });
  await page.goto(pageURL);
  expect(await page.evaluate(() => window.messages[0])).toEqual({ type: "ready" });
  await page.evaluate(() => window.loadNote({ token: "windows", text: "[[Draft]]", focus: true }));
  await page.keyboard.press("End");
  await page.keyboard.insertText(" updated");
  await expect.poll(() => page.evaluate(() => window.messages.findLast(({ type }) => type === "change")))
    .toEqual({ type: "change", token: "windows", text: "[[Draft]] updated" });
  expect(await page.evaluate(() => window.noteSnapshot("windows"))).toBe("[[Draft]] updated");
  expect(await page.evaluate(() => window.noteSnapshot("old-token"))).toBeNull();
  await page.evaluate(() => window.setMode("reading"));
  const link = page.getByRole("link", { name: "Draft" });
  await expect(link).toBeVisible();
  // Chromium on macOS turns a physical Ctrl-click into a context-menu event.
  await link.dispatchEvent("click", { ctrlKey: true });
  expect(await page.evaluate(() => window.messages.findLast(({ type }) => type === "link")))
    .toEqual({ type: "link", url: "note:Draft", reveal: "true" });
});

test("WebView2 inserts dropped files at the original drop position", async ({ page }) => {
  await page.addInitScript(() => {
    window.chrome ??= {};
    window.chrome.webview = {
      postMessage() {},
      postMessageWithAdditionalObjects(message, files) {
        window.dropped = { ...message, file: files[0].name };
      }
    };
  });
  await page.goto(pageURL);
  await page.evaluate(() => {
    window.setMode("source");
    window.loadNote({ token: "drop", text: "Start\nEnd", focus: true });
    const line = document.querySelector(".cm-line");
    const { left, top, height } = line.getBoundingClientRect();
    const transfer = new DataTransfer();
    transfer.items.add(new File(["example"], "report.pdf", { type: "application/pdf" }));
    line.dispatchEvent(new DragEvent("drop", {
      bubbles: true, cancelable: true, dataTransfer: transfer, clientX: left + 1, clientY: top + height / 2
    }));
  });
  expect(await page.evaluate(() => window.dropped)).toMatchObject({
    type: "drop-files", token: "drop", file: "report.pdf"
  });
  await page.keyboard.press("ControlOrMeta+End");
  await page.evaluate(() => window.insertDroppedFiles("drop", window.dropped.id, [
    { name: "report.pdf", path: "attachments/report.pdf", embed: true }
  ]));
  expect(await page.evaluate(() => window.noteSnapshot("drop"))).toBe("![report.pdf](attachments/report.pdf)Start\nEnd");
});

test("outside edits merge without losing the caret or undo history", async ({ page }) => {
  await page.addInitScript(() => {
    window.messages = [];
    window.webkit = { messageHandlers: { editor: { postMessage: (message) => window.messages.push(message) } } };
  });
  await page.goto(pageURL);
  await page.evaluate(() => {
    window.setMode("source");
    window.loadNote({ token: "merge", text: "One\nTwo\nThree", focus: true });
  });
  await page.locator(".cm-content").focus();
  await page.keyboard.press("ControlOrMeta+Home");
  await page.keyboard.press("ArrowDown");
  await page.keyboard.press("End");
  await page.keyboard.type(" typed");

  // The file gains a line at the end while the caret sits on line two.
  const typed = await page.evaluate(() => window.noteSnapshot("merge"));
  await page.evaluate(current => window.updateNote({
    token: "merge", text: `${current}\nFour`, expected: current
  }), typed);
  await page.keyboard.type("!");
  expect(await page.evaluate(() => window.noteSnapshot("merge"))).toBe("One\nTwo typed!\nThree\nFour");

  // Merges are not undo steps, so undo only walks back the typing and never removes the merged line.
  await page.keyboard.press("ControlOrMeta+z");
  await page.keyboard.press("ControlOrMeta+z");
  expect(await page.evaluate(() => window.noteSnapshot("merge"))).toBe("One\nTwo\nThree\nFour");

  await page.evaluate(() => window.updateNote({ token: "merge", text: "Changed", expected: "Something else" }));
  expect(await page.evaluate(() => window.messages.findLast(({ type }) => type === "external-conflict")))
    .toEqual({ type: "external-conflict", token: "merge", text: "One\nTwo\nThree\nFour" });
});

test("shows a missing wiki link without changing its click target", async ({ page }) => {
  await page.goto(pageURL);
  await page.evaluate(() => {
    window.messages = [];
    window.webkit = { messageHandlers: { editor: { postMessage(message) {
      window.messages.push(message);
      if (message.type === "link-status") {
        queueMicrotask(() => window.resolveLinkStatus(message.token, message.id, true));
      }
    } } } };
    window.loadNote({ token: "links", text: "# Draft\n\n[[Projects/New note]] and [[Projects/New note|Again]]", focus: false });
    window.setMode("reading");
  });
  const link = page.getByRole("link", { name: "Projects/New note" });
  await expect(link).toHaveClass("missing-note");
  await expect(page.getByRole("link", { name: "Again" })).toHaveClass("missing-note");
  expect(await page.evaluate(() => window.messages.filter(({ type }) => type === "link-status").length)).toBe(1);
  await link.click();
  expect(await page.evaluate(() => window.messages.findLast(({ type }) => type === "link")?.url))
    .toBe("note:Projects%2FNew%20note");
});

test("imported PDFs enter the note as embeds in both link styles", async ({ page }) => {
  await page.goto(pageURL);
  await page.evaluate(() => {
    window.loadNote({ token: "import", text: "", focus: true });
    window.insertFiles("import", [
      { name: "Report.pdf", path: "[[Media/Report.pdf]]", embed: true },
      { name: "Other.pdf", path: "Media/Other.pdf", embed: true }
    ], null);
    window.setMode("reading");
  });
  await expect(page.locator("#preview [data-attachment-path]")).toHaveCount(2);
});

test("shows missing local attachments in Live Preview and Reading", async ({ page }) => {
  await page.goto(pageURL);
  await page.evaluate(() => {
    window.webkit = { messageHandlers: { editor: { postMessage(message) {
      if (message.type === "image") queueMicrotask(() => window.resolveImage(message.token, message.id, null));
    } } } };
    window.loadNote({ token: "missing-image", text: "# Draft\n\n![[missing diagram.svg]]", focus: false });
  });
  await expect(page.locator("#editor .attachment-unavailable")).toHaveText("Missing: missing diagram.svg");
  await page.evaluate(() => window.setMode("reading"));
  await expect(page.locator("#preview .attachment-unavailable")).toHaveText("Missing: missing diagram.svg");
});

test("renders an inline PDF page and file actions in Live Preview and Reading", async ({ page }) => {
  await page.goto(pageURL);
  await page.evaluate(() => {
    window.messages = [];
    window.webkit = { messageHandlers: { editor: { postMessage(message) {
      window.messages.push(message);
      if (message.type === "attachment") queueMicrotask(() => window.resolveAttachment(message.token, message.id, {
        name: "report.pdf", mime: "application/pdf", size: "10 KB", pages: 4,
        source: "data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='20' height='30'/%3E"
      }));
    } } } };
    window.loadNote({ token: "pdf", text: "# Draft\n\n![[report.pdf]]", focus: false });
  });
  await expect(page.locator("#editor .attachment-pdf-page")).toHaveAttribute("alt", "First page of report.pdf");
  await page.evaluate(() => window.setMode("reading"));
  await expect(page.locator("#preview .attachment-pdf-page")).toBeVisible();
  await expect(page.locator("#preview .attachment-meta")).toContainText("Page 1 of 4");
  await page.getByRole("link", { name: "Reveal in Finder" }).click();
  expect(await page.evaluate(() => window.messages.findLast(({ type }) => type === "link")))
    .toEqual({ type: "link", url: "note:report.pdf", reveal: "true" });
});

test("reports document counts and caret position to the native status bar", async ({ page }) => {
  await page.goto(pageURL);
  await page.evaluate(() => {
    window.messages = [];
    window.webkit = { messageHandlers: { editor: { postMessage: (message) => window.messages.push(message) } } };
    window.loadNote({ token: "status-test", text: "One two\nThree", focus: true });
  });
  const status = () => page.evaluate(() => window.messages.findLast(({ type }) => type === "status"));
  await expect.poll(status).toMatchObject({ token: "status-test", words: "3", characters: "13", line: "1", column: "8" });
  await page.keyboard.press("ArrowDown");
  await expect.poll(status).toMatchObject({ words: "3", line: "2", column: "6" });
});

test.beforeEach(async ({ page }) => {
  await page.addInitScript(() => {
    window.messages = [];
    window.webkit = { messageHandlers: { editor: { postMessage: (message) => window.messages.push(message) } } };
  });
  await page.goto(pageURL);
  await page.evaluate((text) => window.loadNote({ token: "test", text, focus: true }), fixture);
});

test("all three modes share the document and undo history", async ({ page }) => {
  const errors = [];
  page.on("pageerror", (error) => errors.push(error.message));
  await page.evaluate(() => window.setMode("source"));
  const editor = page.getByRole("textbox", { name: "Note text" });
  await editor.press("Meta+End");
  await editor.press("End");
  await page.keyboard.insertText(" added text");
  await page.evaluate(() => window.setMode("livePreview"));
  await expect(page.locator(".cm-content")).toContainText("added text");
  await page.evaluate(() => window.setMode("reading"));
  await expect(page.locator("#preview")).toContainText("added text");
  await page.evaluate(() => window.setMode("source"));
  await editor.press("ControlOrMeta+z");
  await expect(page.locator(".cm-content")).not.toContainText("added text");
  expect(errors).toEqual([]);
});

test("Live Preview shows a code card and reveals its source on click without changing Markdown", async ({ page }) => {
  const code = page.locator(".live-codecard");
  await expect(code).toContainText("const note");
  await expect(code).not.toContainText("```");
  await code.locator("code").click();
  await expect(page.locator(".cm-content")).toContainText("```javascript");
  expect(await page.evaluate(() => window.messages.some(({ type }) => type === "change"))).toBe(false);
});

for (const colorScheme of ["light", "dark"]) {
  test(`renders the note in Live Preview and Reading (${colorScheme})`, async ({ page }, testInfo) => {
    await page.emulateMedia({ colorScheme });
    await expect(page.locator(".live-notemath math")).toHaveCount(1);
    await expect(page.locator(".live-notedisplaymath math")).toHaveCount(1);
    await expect(page.locator(".live-wikilink a")).toHaveText("a link to examples");
    await expect(page.locator(".live-noteinlinehtml kbd")).toHaveText("⌘E");
    await page.screenshot({ path: testInfo.outputPath("live-preview.png") });
    await page.screenshot({ path: testInfo.outputPath("live-preview.png") });
    await page.evaluate(() => window.setMode("reading"));
    const preview = page.locator("#preview");
    await expect(preview.locator("math")).toHaveCount(2);
    await expect(preview.locator(".properties")).toContainText("status");
    await expect(preview.locator(".callout-tip")).toContainText("A keyboard shortcut");
    await expect(preview.locator("table")).toContainText("Reading");
    await expect(preview.locator(".code-toolbar")).toContainText("javascript");
    await expect(preview.locator(".footnotes")).toContainText("A footnote.");
    await expect(preview).not.toContainText("Hidden comment");
    await expect(preview.locator("#block-sample-block")).toHaveText("A referenceable paragraph.");
    await page.screenshot({ path: testInfo.outputPath("reading.png") });
    await preview.getByRole("checkbox", { name: "Toggle task" }).check();
    await expect.poll(() => page.evaluate(() => window.messages.findLast(({ type }) => type === "change")?.text))
      .toContain("- [x] Edit this task");
    await page.screenshot({ path: testInfo.outputPath("reading.png"), fullPage: true });
  });
}

test("raw HTML is sanitized while formatting and math still render", async ({ page }) => {
  await page.evaluate(() => {
    window.loadNote({ token: "html", text: '<kbd style="color:red" onclick="return false">Key</kbd> $x$\n\n<iframe title="Frame"></iframe>', focus: false });
    window.setMode("reading");
  });
  await expect(page.locator("#preview kbd")).toHaveText("Key");
  await expect(page.locator("#preview [style], #preview [onclick], #preview iframe")).toHaveCount(0);
  await expect(page.locator("#preview math")).toHaveCount(1);
});

test("clicking a rendered table cell edits that cell and Tab advances", async ({ page }) => {
  await page.getByRole("cell", { name: "Edit Markdown" }).click();
  await page.keyboard.press("Shift+Tab");
  await page.keyboard.insertText("Direct ");
  await page.evaluate(() => window.setMode("reading"));
  await expect(page.locator("#preview td").filter({ hasText: "Direct Source" })).toHaveCount(1);
});

test("packaged Mermaid draws offline and reading anchors navigate within the note", async ({ page }) => {
  const runtimeScript = page.locator('script[src="./mermaid.min.js"]');
  await page.evaluate(() => {
    window.loadNote({ token: "plain", focus: false, text: "# No diagrams" });
    window.setMode("reading");
  });
  await expect(page.getByRole("heading", { name: "No diagrams" })).toBeVisible();
  await expect(runtimeScript).toHaveCount(0);
  expect(await page.evaluate(() => typeof window.mermaid)).toBe("undefined");

  await page.evaluate(() => {
    window.loadNote({ token: "test", focus: false, text: [
      "# Beginning", "", "[[#Target]]", "", "```mermaid", "flowchart TD", "A --> B", "```", "",
      ...Array.from({ length: 70 }, () => "Room to scroll.\n"), "## Target", "",
      ...Array.from({ length: 30 }, () => "Another paragraph.\n")
    ].join("\n") });
    window.setMode("reading");
  });
  await expect(page.locator("#preview .mermaid-diagram img")).toBeVisible();
  await expect(runtimeScript).toHaveCount(1);
  await page.getByRole("link", { name: "#Target" }).click();
  await expect.poll(() => page.locator("#heading-target").evaluate((heading) => heading.getBoundingClientRect().top))
    .toBeLessThan(30);
});

test("image replies insert at the original paste position after the caret moves", async ({ page }) => {
  await page.evaluate(() => {
    window.loadNote({ token: "paste", text: "First\nSecond", focus: true });
    window.setMode("source");
    const clipboardData = new DataTransfer();
    clipboardData.items.add(new File(["image-data"], "sample.png", { type: "image/png" }));
    document.querySelector(".cm-content").dispatchEvent(
      new ClipboardEvent("paste", { clipboardData, bubbles: true, cancelable: true })
    );
  });
  await expect.poll(() => page.evaluate(() => window.messages.some(({ type }) => type === "paste-image"))).toBe(true);
  await page.keyboard.press("ArrowDown");
  await page.evaluate(() => {
    const { id } = window.messages.find(({ type }) => type === "paste-image");
    window.insertAttachment("paste", id, "attachments/sample.png");
  });
  await expect.poll(() => page.evaluate(() => window.messages.findLast(({ type }) => type === "change")?.text))
    .toBe("First![Image](attachments/sample.png)\nSecond");
});
