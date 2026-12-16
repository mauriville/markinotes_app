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

let accents = null;
function applyTheme() {
  const isDark = dark.matches;
  const foreground = isDark ? "#e7e5eb" : "#27262b";
  const accent = accents ? (isDark ? accents.dark : accents.light) : foreground;
  terminal.options.theme = {
    background: isDark ? "#202023" : "#fbfafb",
    foreground,
    cursor: accent,
    selectionBackground: `${accent}52`,
    selectionForeground: isDark ? "#ffffff" : "#000000"
  };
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
    case "theme": accents = data; applyTheme(); break;
  }
});
layout();
send("ready", { cols: terminal.cols, rows: terminal.rows });
