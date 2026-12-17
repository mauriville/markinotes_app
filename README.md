# MarkiNotes

MarkiNotes is a desktop Markdown editor for notes on your own disk. Open any folder of Markdown files or an existing Obsidian vault. Your notes stay in their original folders as plain `.md` files.

[Download for macOS](https://github.com/mauriville/markinotes_app/raw/refs/heads/main/releases/MarkiNotes-0.1.0-macOS.zip) · [Download for Windows](https://github.com/mauriville/markinotes_app/raw/refs/heads/main/releases/MarkiNotes-0.1.0-Windows-x64-Setup.exe) · [Portable ZIP](https://github.com/mauriville/markinotes_app/raw/refs/heads/main/releases/MarkiNotes-0.1.0-Windows-x64.zip) · [First-launch instructions](releases/README.md) · [Try the browser demo](https://mauriville.github.io/markinotes_app/) · [Build from source](#build-from-source)

## What you can do

- **Write and read:** Switch between Source, Live Preview, and Reading without changing files. Format notes with tables, checklists, callouts, math, and Mermaid diagrams.
- **Navigate a vault:** Search note names and contents. Use wiki links, aliases, heading links, and block anchors. When you rename or move a note or folder, MarkiNotes can update affected links.
- **Organize notes and folders:** Pin or duplicate notes, rename or move items, copy relative or full paths, and move unwanted items to Trash.
- **Work with attachments:** Paste or drop files, display images and supported media inline, and preview the first page of a PDF.
- **Make the workspace yours:** Choose from Blue, Purple, Green, Orange, Rose, and Graphite in both light and dark mode. Open the built-in terminal at the vault root or from a note or folder menu.

MarkiNotes honors supported Obsidian preferences for new-note locations, attachments, link formatting and updates, ignored paths, and local trash.

## Platforms

| Platform | Status | Theme picker |
| --- | --- | --- |
| macOS 14+ | Native SwiftUI app with WKWebView | Settings → Appearance or View → Theme |
| Windows 11 x64, build 22621+ | [WinUI 3](windows/README.md) with WebView2 | Theme button in the sidebar |

Both apps use the same Markdown editor and renderer.

## Keyboard shortcuts

| Action | macOS | Windows |
| --- | --- | --- |
| New note | `⌘N` | `Ctrl+N` |
| New folder | `⇧⌘N` | `Ctrl+Shift+N` |
| Open vault | `⌘O` | `Ctrl+O` |
| Search notes | `⇧⌘F` | `Ctrl+Shift+F` |
| Toggle Reading | `⌘E` | `Ctrl+E` |
| Toggle terminal | `⌘` + backtick | `Ctrl` + backtick |
| Open Settings | `⌘,` | Use the Vaults menu for themes |

## Build from source

### macOS

Install Xcode, XcodeGen, and Node.js with npm. From the repository root:

```sh
make mac    # Build build/Build/Products/Debug/MarkiNotes.app
make run    # Build and launch the app
```

### Windows

Install the .NET 10 SDK, Node.js with npm, and the WebView2 Evergreen Runtime if it isn't already present. With GNU Make, run `make build` from the repository root. For direct .NET commands and packaging instructions, see the [Windows guide](windows/README.md#build-and-run).

## Development

| Path | Purpose |
| --- | --- |
| [`macos/`](macos/) | SwiftUI app, vault and terminal integrations, and XCTest suites |
| [`windows/`](windows/) | WinUI 3 app, WebView2 host, and .NET tests |
| [`editor/`](editor/) | Shared CodeMirror editor, Markdown renderer, and browser tests |

Run `make editor` to build the standalone editor. Run `make test` for Markdown unit tests and Playwright browser tests. Before the first browser test run, install Chromium and WebKit with `cd editor && npm ci && npx playwright install chromium webkit`.

Use `make win-test` for Windows tests. On a logged-in macOS desktop, quit any running copy of MarkiNotes and run `make mac-ui` for the XCUITest smoke test. It creates a temporary 5,000-note vault and saves screenshots in the test result under `build/Logs/Test/`.

Run `make site` after editor or logo changes to refresh the static GitHub Pages demo. To preview it locally, run `python3 -m http.server --directory docs 8000` and open `http://localhost:8000/`.

Edit [`branding/logo.svg`](branding/logo.svg), then run `make icons` on macOS (requires Python 3 and `sips`). Commit the regenerated macOS assets and Windows icon with the artwork. Update the shared version and macOS build number in [`branding/Version.xcconfig`](branding/Version.xcconfig).
