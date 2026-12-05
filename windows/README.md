# Windows

The Windows 11 preview opens local Markdown vaults and individual UTF-8 Markdown files using the shared editor in WebView2. It supports Source, Live Preview, and Reading.

Use **Vault → Open vault…** to choose an existing folder, or **Create vault…** to create one inside a folder you select. The sidebar lets you browse folders, search note names and contents, and create notes. The Vault menu also lists recent vaults and lets you pin the current note. For Obsidian vaults, MarkiNotes reads `.obsidian/app.json` for new-note location and ignore filters.

Use **Save** to write edits. Clean notes reload when their file changes. If you have unsaved edits, **Resolve disk change…** lets you reload from disk or save your edits as a recovered copy.

Type `[[` to autocomplete note paths and Obsidian aliases. Click links in Reading or Ctrl-click wiki links in Source. Links can open a note at a heading or block anchor, and following a missing wiki link creates the note. Use **Vault → Rename note…** or **Move note…** to change the current note’s path. MarkiNotes offers to update affected links and reports any notes it couldn’t check or update. It honors Obsidian’s `alwaysUpdateLinks` setting.

Opening and embedding vault attachments and the terminal are planned for later phases.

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
