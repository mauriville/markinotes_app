import { cssLanguage } from "@codemirror/lang-css";
import { htmlLanguage } from "@codemirror/lang-html";
import { javascriptLanguage, typescriptLanguage } from "@codemirror/lang-javascript";
import { jsonLanguage } from "@codemirror/lang-json";
import { pythonLanguage } from "@codemirror/lang-python";
import { yamlLanguage } from "@codemirror/lang-yaml";

const languages = new Map(Object.entries({
  javascript: javascriptLanguage, js: javascriptLanguage,
  typescript: typescriptLanguage, ts: typescriptLanguage,
  python: pythonLanguage, py: pythonLanguage,
  json: jsonLanguage, css: cssLanguage, html: htmlLanguage,
  yaml: yamlLanguage, yml: yamlLanguage
}));

export const codeLanguages = (info) => languages.get(info.trim().split(/\s+/, 1)[0].toLowerCase()) ?? null;
