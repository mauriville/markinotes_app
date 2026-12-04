import { defineConfig } from "vite";
import { readFileSync } from "node:fs";

export default defineConfig({
  build: {
    modulePreload: false,
    rollupOptions: { output: { inlineDynamicImports: true } },
    chunkSizeWarningLimit: 800
  },
  plugins: [{
    name: "inline-editor",
    enforce: "post",
    generateBundle(_, bundle) {
      // A standalone page avoids file:// module imports in WKWebView.
      const page = bundle["index.html"];
      page.source = page.source
        .replace(/<script\b[^>]*src="\.\/([^"]+)"[^>]*><\/script>/g, (_, path) => {
          const code = bundle[path].code.replace(/<\/script/gi, "<\\/script");
          delete bundle[path];
          return `<script type="module">${code}</script>`;
        })
        .replace(/<link\b[^>]*href="\.\/([^"]+\.css)"[^>]*>/g, (_, path) => {
          const css = bundle[path].source;
          delete bundle[path];
          return `<style>${css}</style>`;
        });
      // Keep the standalone vendor bundle inert until the first diagram appears.
      const vendor = readFileSync(new URL("./node_modules/mermaid/dist/mermaid.min.js", import.meta.url), "base64");
      page.source = page.source.replace("</body>",
        `<script id="mermaid-runtime" type="application/octet-stream">${vendor}</script></body>`);
    }
  }]
});
