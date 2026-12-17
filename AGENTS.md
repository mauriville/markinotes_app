# Working in MarkiNotes

- Put shared editor behavior, rendering, and styles in `editor/`. Put native UI, vault access, file watching, and terminal integration in the platform directory.
- Keep platform-specific WebView calls at the editor/host boundary. When changing bridge messages or callbacks, check `editor/src.js`, `macos/MarkiNotes/Editor.swift`, and `windows/MarkiNotes/Editor/EditorHost.cs`.
- Edit `macos/project.yml` to change the Xcode project. The generated `.xcodeproj`, `editor/dist/`, and `macos/MarkiNotes/Resources/editor/` are build outputs.
- Run `make site` to refresh the committed GitHub Pages demo in `docs/demo/` and its copy of the app logo.
- Run `make test` for editor changes and `make mac` to verify the macOS build. Native tests live in `macos/MarkiNotesTests/`.
- On Windows, run `make build` and `make win-test`. Install GNU Make with `winget install --id ezwinports.make --exact`. Without Make, run `dotnet build windows/MarkiNotes.slnx`, `dotnet test windows/MarkiNotes.Tests`, and `npm test` from `editor/` for editor changes.
