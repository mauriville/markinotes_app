# MarkiNotes

MarkiNotes is a desktop Markdown editor for local notes and Obsidian vaults. The [Windows 11 preview](windows/README.md) supports vault browsing, search, and Markdown editing.

## Repository layout

| Path | Purpose |
| --- | --- |
| `macos/` | SwiftUI app, native vault and terminal integrations, XCTest suite, and XcodeGen configuration |
| `windows/` | WinUI 3 app, WebView2 editor host, and .NET tests |
| `editor/` | Shared CodeMirror editor, Markdown rendering, styles, and web tests |
| `Makefile` | Build, run, and editor test commands |

Vite builds the web editor into `editor/dist/`. The macOS app loads it in WKWebView and the Windows app loads it in WebView2. Both use the same editor API, including `loadNote`, `setMode`, and `change` messages.

## Build and test

For macOS builds, install Xcode, XcodeGen, and Node.js with npm. Run these commands from the repository root:

| Command | Purpose |
| --- | --- |
| `make` or `make mac` | Build the editor and the macOS app |
| `make run` | Build and launch the macOS app |
| `make editor` | Build only the web editor |
| `make test` | Run the Markdown unit tests and Playwright browser tests |

For the first browser test run, install the Playwright runtimes with `cd editor && npm ci && npx playwright install webkit chromium`.
