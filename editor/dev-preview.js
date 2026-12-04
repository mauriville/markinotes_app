import { fixture } from "./fixture.js";

window.loadNote({ token: "dev", text: fixture, focus: true });
window.setNoteNames(["Field notes", "Daily notes"]);
const picker = document.createElement("select");
picker.setAttribute("aria-label", "Editor mode");
picker.style.cssText = "position:fixed;inset:auto 12px 12px auto;z-index:10";
for (const [mode, name] of [["livePreview", "Live Preview"], ["source", "Source"], ["reading", "Reading"]]) {
  picker.add(new Option(name, mode));
}
picker.addEventListener("change", () => window.setMode(picker.value));
document.body.append(picker);
