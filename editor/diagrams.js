export const diagrams = {
  Flowchart: "flowchart TD\n    A[Start] --> B[Next step]",
  Sequence: "sequenceDiagram\n    Alice->>Bob: Hello\n    Bob-->>Alice: Hi",
  "Mind Map": "mindmap\n  root((Idea))\n    First thought\n    Second thought",
  Gantt: "gantt\n    title Project plan\n    dateFormat YYYY-MM-DD\n    Draft :2026-01-01, 3d",
  Class: "classDiagram\n    Animal <|-- Dog\n    Animal : +eat()"
};

const appearance = matchMedia("(prefers-color-scheme: dark)");
const sources = new WeakMap();
const cache = new Map();
let queue = Promise.resolve();
let generation = 0;
let nextID = 0;
let runtimeLoad;

function runtime() {
  return runtimeLoad ??= new Promise((resolve, reject) => {
    const script = document.createElement("script");
    script.src = "./mermaid.min.js";
    script.addEventListener("load", () => {
      if (globalThis.mermaid) resolve(globalThis.mermaid);
      else reject(new Error("Mermaid did not initialize"));
    }, { once: true });
    script.addEventListener("error", () => reject(new Error("Could not load Mermaid")), { once: true });
    document.head.append(script);
  });
}

function draw(source, dark) {
  const key = JSON.stringify([dark, source]);
  if (cache.has(key)) return cache.get(key);
  const pending = queue.then(async () => {
    const mermaid = await runtime();
    mermaid.initialize({
      startOnLoad: false,
      securityLevel: "strict",
      theme: dark ? "dark" : "default",
      htmlLabels: false,
      suppressErrorRendering: true,
      secure: ["secure", "securityLevel", "startOnLoad", "htmlLabels", "theme", "suppressErrorRendering"]
    });
    // Strip document-supplied configuration so it cannot override app settings.
    const diagram = source.replace(/^\s*---[ \t]*\r?\n[\s\S]*?\r?\n---[ \t]*\r?\n/, "")
      .replace(/%%\{[\s\S]*?\}%%/g, "");
    if (diagram.length > 50_000) throw new Error("Diagram too large");
    const { svg } = await mermaid.render(`marki-diagram-${++nextID}`, diagram);
    return svg;
  });
  queue = pending.catch(() => {});
  cache.set(key, pending);
  if (cache.size > 32) cache.delete(cache.keys().next().value);
  return pending;
}

function render(element, source, view) {
  const current = generation;
  draw(source, appearance.matches).then((svg) => {
    if (!element.isConnected || current !== generation) return;
    // An image isolates generated SVG from the note and scoped styles.
    const image = document.createElement("img");
    image.alt = "Mermaid diagram";
    image.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`;
    if (view) image.addEventListener("load", () => view.requestMeasure(), { once: true });
    element.replaceChildren(image);
  }).catch(() => {
    if (!element.isConnected || current !== generation) return;
    element.textContent = view ? "Couldn’t render this diagram. Click to edit its source."
      : "Couldn’t render this diagram. Switch to edit mode to check its source.";
    element.classList.add("diagram-error");
    view?.requestMeasure();
  });
}

export function renderDiagrams(container, view) {
  for (const element of container.querySelectorAll("pre > code.language-mermaid")) {
    const source = element.textContent;
    const block = document.createElement("div");
    block.className = "mermaid-diagram";
    block.textContent = "Rendering diagram…";
    element.parentElement.replaceWith(block);
    sources.set(block, { source, view });
    render(block, source, view);
  }
}

appearance.addEventListener("change", () => {
  generation++;
  for (const element of document.querySelectorAll(".mermaid-diagram")) {
    const { source, view } = sources.get(element);
    element.classList.remove("diagram-error");
    render(element, source, view);
  }
});
