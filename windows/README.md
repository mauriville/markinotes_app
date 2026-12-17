# Windows

The Windows 11 app opens local Markdown vaults using the shared editor in WebView2. Its three-pane workspace has a folder tree, a notes list with previews, and an editor with native formatting and status controls.

Choose **Open vault…** to open an existing folder, or **Create vault…** to create one inside a folder you select. Search note names and contents in the title bar. Right-click a note to pin, duplicate, rename, move, or trash it. Right-click a folder to create a note or subfolder, rename or move it, or send it to Trash. Both menus can copy relative or full paths. MarkiNotes reopens the last vault on startup. In Obsidian vaults, it honors the new-note location, ignore filters, and local trash preference.

Choose the **Theme** button in the sidebar to change the app and Markdown editor colors. The six themes work in light and dark mode.

Edits save automatically. Press **Ctrl+S** to save immediately or **Ctrl+E** to toggle Reading. If your edits conflict with a disk change, MarkiNotes offers to reload from disk or save a recovered copy. Click **Conflict** in the status bar to reopen the dialog.

If WebView2 cannot start, you can still open, browse, and search a vault. Select **Retry** in the editor pane to open the selected note once WebView2 is available.

Type `[[` to autocomplete note paths and Obsidian aliases. Click links in Reading or Ctrl-click wiki links in Source. Links can open a note at a heading or block anchor, and following a missing wiki link creates the note. When you rename or move a note, MarkiNotes offers to update affected links and reports any notes it couldn’t check or update. It honors Obsidian’s `alwaysUpdateLinks` setting.

Use **Attach file**, paste an image or copied files, or drop files into an editable note. Files outside the vault are copied into its attachment folder. MarkiNotes honors Obsidian’s attachment folder and link format preferences. Images display inline, supported audio and video play in the note, and PDFs show a first-page preview. Open an attachment from its preview or Ctrl-click to reveal it in Explorer. Other file types are revealed in Explorer.

Open the **Terminal** from the status bar or with **Ctrl+backtick**. It starts PowerShell 7 if installed, otherwise Windows PowerShell, at the vault root. Choose **Open in Terminal** from a note or folder menu to start a fresh shell in that location. Drag the divider to resize the panel. Hiding the default terminal keeps its session running; hiding a shell opened from a note or folder menu stops it. Closing or switching vaults, restarting the terminal, or quitting MarkiNotes ends the session.

**Ctrl+C** copies selected text or interrupts the running command. **Ctrl+V**, **Ctrl+Shift+V**, or right-click pastes. Press **Enter** after the shell exits to restart it.

## Build and run

On Windows 11 (build 22621 or newer), install the .NET 10 SDK, Node.js with npm, and the WebView2 Evergreen Runtime if it isn't already present. Run from the repository root:

```powershell
dotnet build windows/MarkiNotes.slnx
dotnet test windows/MarkiNotes.Tests
dotnet run --project windows/MarkiNotes
```

The app build restores and builds `editor/` and copies its standalone page beside the app. To publish the unpackaged x64 app:

```powershell
dotnet publish windows/MarkiNotes -c Release -o build/windows
```

Run `build/windows/MarkiNotes.exe` from that folder. Distribute the whole folder: the executable needs the runtime files and shared editor beside it.

To package the per-user installer and portable ZIP, install Inno Setup 6 (`winget install --id JRSoftware.InnoSetup --exact`), a current serviced .NET 10 SDK, and the Visual Studio **Desktop development with C++** workload for Native AOT. Run `make release-win` from the repository root. Normal build and test commands still use JIT compilation. For a JIT package, run `powershell -NoProfile -ExecutionPolicy Bypass -File scripts/release-win.ps1 -NoAot`. Add `-Replace` only when deliberately rebuilding existing release files. See [release packaging](../releases/README.md#package-a-new-version) for verification and publishing steps.

To smoke-test the published app with an isolated vault and WebView2 profile:

```powershell
powershell -NoProfile -File windows/scripts/smoke-windows-ui.ps1 -VerifyStartupRetry -VerifySingleInstance -VerifyAttachment
```

To include the PowerShell session and shutdown check, enable a loopback debugging port for the isolated test WebView and add `-VerifyTerminal`:

```powershell
$env:MARKINOTES_SMOKE_CDP = '48931'
$env:WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS = '--remote-debugging-port=48931 --remote-debugging-address=127.0.0.1'
powershell -NoProfile -File windows/scripts/smoke-windows-ui.ps1 -VerifyTerminal
# Separately check large-note counts, Mermaid, and wiki links in WebView2.
powershell -NoProfile -File windows/scripts/smoke-windows-ui.ps1 -VerifyEditor
# Check that a note changed on disk merges in place without losing the caret or undo history.
powershell -NoProfile -File windows/scripts/smoke-windows-ui.ps1 -VerifyExternalEdit
Remove-Item Env:\MARKINOTES_SMOKE_CDP, Env:\WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS
```
