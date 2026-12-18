const sample = `# Field notes

**Saturday, 12 September** · Cedar Creek loop

A cool morning on the ridge. Start adding your own notes here, or switch to **Source** to see the Markdown.

> [!tip] At the trailhead
> Refill water before heading up the ridge.

## Walk log

| Stop | Observation |
| --- | --- |
| Footbridge | Water low and clear |
| North ridge | First maples turning |

- [x] Mark the footbridge on the map
- [ ] Compare with [[Last week's walk]]

Distance: $3.2 + 1.4 = 4.6$ km · #fieldwork
`;

const frame = document.querySelector("#editor-demo");
const modes = document.querySelector("#modes");
const themes = document.querySelector("#themes");
const status = document.querySelector("#demo-status");
const platform = navigator.userAgentData?.platform || navigator.platform;
const downloads = document.querySelector("#download-options");
if (/^win/i.test(platform)) {
  downloads.prepend(downloads.querySelector('[data-platform="windows"]'));
}

frame.addEventListener("load", () => {
  const editor = frame.contentWindow;
  if (typeof editor?.loadNote !== "function") {
    frame.hidden = true;
    status.textContent = "The sample editor couldn’t load. Reload the page to try again.";
    return;
  }
  frame.hidden = false;
  editor.loadNote({ token: "field-notes", text: sample, focus: false });
  editor.setMode(modes.querySelector(":checked").value);
  editor.setTheme(themes.querySelector(":checked").value);
  modes.disabled = false;
  themes.disabled = false;
  status.hidden = true;
});

modes.addEventListener("change", event => frame.contentWindow.setMode(event.target.value));
themes.addEventListener("change", event => frame.contentWindow.setTheme(event.target.value));
status.textContent = "Loading the sample editor…";
status.hidden = false;
const loadDemo = () => { frame.src = "demo/index.html"; };
if ("IntersectionObserver" in window) {
  const observer = new IntersectionObserver(([entry]) => {
    if (!entry.isIntersecting) return;
    observer.disconnect();
    loadDemo();
  }, { rootMargin: "300px" });
  observer.observe(status);
} else {
  loadDemo();
}
