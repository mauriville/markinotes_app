# MarkiNotes

MarkiNotes is a desktop Markdown editor for local notes and Obsidian vaults. The macOS app is available to build; Windows support is planned.

## Repository layout

| Path | Purpose |
| --- | --- |
| `macos/` | SwiftUI app, native vault and terminal integrations, XCTest suite, and XcodeGen configuration |
| `windows/` | Placeholder for the future Windows app |
| `editor/` | Shared CodeMirror editor, Markdown rendering, styles, and web tests |
| `Makefile` | Build, run, and editor test commands |

Vite builds the web editor into `editor/dist/`. The macOS build copies that output into its app bundle and loads it in WKWebView. The editor sends messages such as `change`, `image`, and `attachment` to the host; the host calls editor functions such as `loadNote`, `setMode`, and `resolveImage`. The future Windows host will need its own bridge transport.

## Build and test

For macOS builds, install Xcode, XcodeGen, and Node.js with npm. Run these commands from the repository root:

| Command | Purpose |
| --- | --- |
| `make` or `make mac` | Build the editor and the macOS app |
| `make run` | Build and launch the macOS app |
| `make editor` | Build only the web editor |
| `make test` | Run the Markdown unit tests and Playwright browser tests |

For the first browser test run, install Playwright's WebKit runtime with `cd editor && npm ci && npx playwright install webkit`.
