import { defineConfig } from "vite";
import { readFileSync } from "node:fs";

const mermaidRuntime = new URL("./node_modules/mermaid/dist/mermaid.min.js", import.meta.url);

export default defineConfig({
  build: {
    modulePreload: false,
    rollupOptions: { output: { inlineDynamicImports: true } },
    chunkSizeWarningLimit: 800
  },
  plugins: [{
    name: "inline-editor",
    enforce: "post",
    configureServer(server) {
      server.middlewares.use("/mermaid.min.js", (_, response) => {
        response.setHeader("Content-Type", "text/javascript");
        response.end(readFileSync(mermaidRuntime));
      });
    },
    transformIndexHtml(html, context) {
      if (!context.server) return html;
      return html
        .replace("script-src ", "connect-src 'self' ws:; script-src ")
        .replace("</body>", '<script type="module" src="/dev-preview.js"></script></body>');
    },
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
      this.emitFile({ type: "asset", fileName: "mermaid.min.js", source: readFileSync(mermaidRuntime) });
    }
  }]
});
