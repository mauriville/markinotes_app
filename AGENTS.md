# Working in MarkiNotes

- Put shared editor behavior, rendering, and styles in `editor/`. Put native UI, vault access, file watching, and terminal integration in the platform directory.
- Keep platform-specific WebView calls at the editor/host boundary. When changing bridge messages or callbacks, check `editor/src.js`, `macos/MarkiNotes/Editor.swift`, and `windows/MarkiNotes/Editor/EditorHost.cs`.
- Edit `macos/project.yml` to change the Xcode project. The generated `.xcodeproj`, `editor/dist/`, and `macos/MarkiNotes/Resources/editor/` are build outputs.
- Run `make test` for editor changes and `make mac` to verify the macOS build. Native tests live in `macos/MarkiNotesTests/`.
- On Windows, run `dotnet build windows/MarkiNotes.slnx` and `dotnet test windows/MarkiNotes.Tests`. If Make is unavailable, run `npm test` from `editor/`.
