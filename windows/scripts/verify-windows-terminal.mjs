import { chromium } from "../../editor/node_modules/playwright/index.mjs";
import { writeFile } from "node:fs/promises";

const browser = await chromium.connectOverCDP(`http://127.0.0.1:${process.argv[2]}`, { timeout: 5000 });
try {
  const context = browser.contexts()[0];
  const editor = context.pages().find(page => page.url() === "https://editor.markinotes.invalid/index.html");
  const terminalPage = context.waitForEvent("page", { timeout: 10000 });
  await editor.keyboard.press("Control+Backquote");
  const page = await terminalPage;
  await page.waitForURL("https://terminal.markinotes.invalid/index.html");
  await page.waitForFunction(() => typeof terminal !== "undefined" && terminal.buffer.active
    .getLine(terminal.buffer.active.cursorY)?.translateToString().includes(">"));
  await run("$marki = 'marki' + 'notes-ok'; Write-Output $marki");
  await waitForLine("markinotes-ok");
  await page.keyboard.press("Control+Backquote");
  await editor.keyboard.press("Control+Backquote");
  await run("Write-Output ('kept:' + $marki)");
  await waitForLine("kept:markinotes-ok");
  await run("$child = Start-Process powershell.exe -NoNewWindow -PassThru -ArgumentList '-NoProfile','-Command','Start-Sleep -Seconds 120'");
  let shell = 0;
  let child = 0;
  for (let attempt = 0; attempt < 3 && !child; attempt++) {
    await run("Write-Output ('terminal-pids:' + $PID + ',' + [int]$child.Id)");
    const line = await waitForLine(/^terminal-pids:(\d+),(\d+)$/).catch(() => null);
    const match = line && /^terminal-pids:(\d+),(\d+)$/.exec(line);
    if (match?.[2] !== "0") {
      shell = Number(match[1]);
      child = Number(match[2]);
      break;
    }
  }
  if (!child) throw new Error(`PowerShell child process was not reported: ${await buffer()}`);
  await writeFile(process.argv[3], JSON.stringify([shell, child]));
  console.log("PowerShell ran a command and retained its session while the panel was hidden.");

  async function run(command) {
    await page.locator(".xterm-helper-textarea").focus();
    await page.keyboard.type(command);
    await page.keyboard.press("Enter");
  }
  async function waitForLine(text, pattern = null) {
    const filter = typeof text === "string" ? { text, pattern: pattern?.source } : { text: "", pattern: text.source };
    const line = await page.waitForFunction(({ text, pattern }) => {
      const buffer = terminal.buffer.active;
      for (let i = 0; i < buffer.length; i++) {
        const row = buffer.getLine(i)?.translateToString(true).trim();
        if (pattern ? new RegExp(pattern).test(row) : row === text) return row;
      }
    }, filter, { timeout: 15000 });
    return line.jsonValue();
  }
  async function buffer() {
    return page.evaluate(() => {
      const buffer = terminal.buffer.active;
      const rows = [];
      for (let i = 0; i < buffer.length; i++) rows.push(buffer.getLine(i)?.translateToString(true).trimEnd());
      return rows.filter(Boolean).slice(-20).join("\n");
    });
  }
} finally {
  await browser.close();
}
