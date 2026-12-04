# Windows

This directory is reserved for a future Windows app. WinUI 3 and WebView2 are the proposed host stack.

The host would load the same `editor/dist/` output as the macOS app and implement the editor bridge using WebView2's `window.chrome.webview` transport. There is no Windows build target yet.
