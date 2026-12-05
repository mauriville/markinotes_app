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
  await run("Write-Output ('terminal-pids:' + $PID + ',' + $child.Id)");
  const line = await waitForLine("terminal-pids:", /^terminal-pids:(\d+),(\d+)$/);
  const [, shell, child] = /^terminal-pids:(\d+),(\d+)$/.exec(line);
  await writeFile(process.argv[3], JSON.stringify([Number(shell), Number(child)]));
  console.log("PowerShell ran a command and retained its session while the panel was hidden.");

  async function run(command) {
    await page.locator(".xterm-helper-textarea").focus();
    await page.keyboard.type(command);
    await page.keyboard.press("Enter");
  }
  async function waitForLine(text, pattern = null) {
    const line = await page.waitForFunction(({ text, pattern }) => {
      const buffer = terminal.buffer.active;
      for (let i = 0; i < buffer.length; i++) {
        const row = buffer.getLine(i)?.translateToString(true).trim();
        if (pattern ? new RegExp(pattern).test(row) : row === text) return row;
      }
    }, { text, pattern: pattern?.source });
    return line.jsonValue();
  }
} finally {
  await browser.close();
}
