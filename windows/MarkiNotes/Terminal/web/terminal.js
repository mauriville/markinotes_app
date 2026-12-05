const bridge = window.chrome.webview;
const send = (type, fields = {}) => bridge.postMessage({ type, ...fields });
const panel = document.querySelector("#terminal");
const dark = matchMedia("(prefers-color-scheme: dark)");
const terminal = new Terminal({
  fontFamily: '"Cascadia Mono", Consolas, monospace',
  fontSize: 13,
  cursorBlink: true,
  scrollback: 5000,
  screenReaderMode: true
});
const fit = new FitAddon.FitAddon();
terminal.loadAddon(fit);
terminal.loadAddon(new WebLinksAddon.WebLinksAddon((_, uri) => send("link", { uri })));
terminal.open(panel);

function applyTheme() {
  terminal.options.theme = dark.matches
    ? { background: "#202023", foreground: "#e7e5eb", cursor: "#e7e5eb", selectionBackground: "#4d4765" }
    : { background: "#fbfafb", foreground: "#27262b", cursor: "#27262b", selectionBackground: "#dcd5f1" };
}
applyTheme();
dark.addEventListener("change", applyTheme);

function layout() {
  if (panel.clientWidth > 16 && panel.clientHeight > 20) fit.fit();
}
new ResizeObserver(layout).observe(panel);
terminal.onResize(({ cols, rows }) => send("resize", { cols, rows }));
terminal.onData(text => send("input", { text }));

terminal.attachCustomKeyEventHandler(event => {
  if (!event.ctrlKey || event.altKey) return true;
  const key = event.key.toLowerCase();
  if (key === "`" || event.code === "Backquote") {
    if (event.type === "keydown" && !event.repeat) send("toggle");
    return false;
  }
  if (key === "c" && terminal.hasSelection()) {
    if (event.type === "keydown") send("copy", { text: terminal.getSelection() });
    return false;
  }
  if (key === "v") {
    event.preventDefault();
    if (event.type === "keydown") send("paste");
    return false;
  }
  return true;
});
panel.addEventListener("contextmenu", event => {
  event.preventDefault();
  send("paste");
});

bridge.addEventListener("message", ({ data }) => {
  switch (data.type) {
    case "output": terminal.write(data.text); break;
    case "clear": terminal.reset(); break;
    case "paste": terminal.paste(data.text); break;
    case "focus": layout(); terminal.focus(); break;
  }
});
layout();
send("ready", { cols: terminal.cols, rows: terminal.rows });
