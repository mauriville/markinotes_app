import { defineConfig } from "@playwright/test";

export default defineConfig({
  testDir: "./tests",
  testMatch: "**/*.spec.js",
  outputDir: "../build/editor-tests",
  use: {
    browserName: "webkit",
    viewport: { width: 900, height: 760 }
  }
});
