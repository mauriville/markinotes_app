import XCTest
@testable import MarkiNotes

final class LinkUpdateTests: XCTestCase {
    @MainActor
    func testDuplicateCopiesPendingEditsAndUsesAvailableNames() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("Projects", isDirectory: true)
        let source = folder.appendingPathComponent("Note.md")
        let suite = "MarkiNotesTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("# Original".utf8).write(to: source)
        let vault = Vault(defaults: defaults)
        vault.open(root, background: false)
        vault.folder = folder
        vault.select(source)
        vault.togglePin(source)
        vault.edit("# Edited", token: vault.editorToken)

        vault.duplicate(source)

        let first = try XCTUnwrap(vault.selected)
        XCTAssertEqual(first, folder.appendingPathComponent("Note copy.md"))
        XCTAssertEqual(vault.text, "# Edited")
        XCTAssertTrue(vault.notes.contains { $0.url == first })
        XCTAssertFalse(vault.isPinned(first))
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "# Edited")

        vault.duplicate(source)
        let second = try XCTUnwrap(vault.selected)
        XCTAssertEqual(second, folder.appendingPathComponent("Note copy 2.md"))
        XCTAssertEqual(try Data(contentsOf: second), try Data(contentsOf: first))
    }

    func testSettingsCacheRefreshesWhenConfigIsReplacedOrDeleted() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let directory = root.appendingPathComponent(".obsidian", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let config = directory.appendingPathComponent("app.json")
        let cache = VaultSettingsCache()
        XCTAssertNil(cache.read(from: root).newFileLocation)
        try Data(#"{"newFileLocation":"root"}"#.utf8).write(to: config, options: .atomic)
        XCTAssertEqual(cache.read(from: root).newFileLocation, "root")
        try Data(#"{"newFileLocation":"folder"}"#.utf8).write(to: config, options: .atomic)
        XCTAssertEqual(cache.read(from: root).newFileLocation, "folder")
        try files.removeItem(at: config)
        XCTAssertNil(cache.read(from: root).newFileLocation)
    }

    @MainActor
    func testObsidianNoteLocationExclusionsMissingLinksAndLocalTrash() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suite = "MarkiNotesTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? files.removeItem(at: root)
        }
        for directory in [".obsidian", "Ignore"] {
            try files.createDirectory(at: root.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        try Data().write(to: root.appendingPathComponent("Ignore/Hidden.md"))
        try Data().write(to: root.appendingPathComponent(".Cloud.md.icloud"))
        try Data(#"{"newFileLocation":"folder","newFileFolderPath":"Inbox","userIgnoreFilters":["Ignore"],"trashOption":"local"}"#.utf8)
            .write(to: root.appendingPathComponent(".obsidian/app.json"))
        let vault = Vault(defaults: defaults)
        vault.open(root, background: false)
        XCTAssertEqual(VaultLinkSettings.read(from: root).userIgnoreFilters, ["Ignore"])
        XCTAssertEqual(vault.notes.map(\.title), ["Cloud"], "\(root.path): \(vault.notes.map { $0.url.path })")
        XCTAssertTrue(vault.notes[0].downloading)
        vault.newNote()
        XCTAssertTrue(files.fileExists(atPath: root.appendingPathComponent("Inbox/Untitled.md").path))
        XCTAssertTrue(vault.notes.contains { $0.title == "Untitled" })
        XCTAssertTrue(vault.folders.contains { $0.lastPathComponent == "Inbox" })
        XCTAssertTrue(vault.isMissingWikiLink("note:New%20idea"))
        let created = try XCTUnwrap(vault.follow("note:New%20idea"))
        XCTAssertEqual(created.lastPathComponent, "New idea.md")
        XCTAssertEqual(created.deletingLastPathComponent().lastPathComponent, "Inbox")
        XCTAssertNil(vault.follow("note:../../Outside"))
        vault.trash(created)
        XCTAssertTrue(files.fileExists(atPath: root.appendingPathComponent(".trash/New idea.md").path))
        XCTAssertFalse(files.fileExists(atPath: created.path))
    }
    private let root = URL(fileURLWithPath: "/Vault", isDirectory: true)

    func testPreservesLinkSyntaxAndSkipsCode() {
        let source = root.appendingPathComponent("Folder/Old Note.md")
        let destination = root.appendingPathComponent("Folder/New Note.md")
        let note = root.appendingPathComponent("Folder/Other.md")
        let rewriter = LinkRewriter(root: root, source: source, destination: destination,
                                    notes: [source, note], attachments: [], aliases: [:])
        let text = """
            ---
            related: "[[Old Note]]"
            ---
            ![[Old Note#^block|label]] [[Folder/Old Note.md#Heading]]
            [label](./Old%20Note.md#Heading "title") [space](<Old Note.md>)
            `[[Old Note]]` [external](https://example.com/Old%20Note.md)
            ```markdown
            [[Old Note]]
            ```
            """
        let result = rewriter.rewrite(text, in: note)
        XCTAssertEqual(result.count, 5)
        XCTAssertEqual(result.text, """
            ---
            related: "[[New Note]]"
            ---
            ![[New Note#^block|label]] [[Folder/New Note.md#Heading]]
            [label](./New%20Note.md#Heading "title") [space](<New Note.md>)
            `[[Old Note]]` [external](https://example.com/Old%20Note.md)
            ```markdown
            [[Old Note]]
            ```
            """)
    }

    func testMoveRepairsRelativeLinksAndHandlesNameCollisions() {
        let source = root.appendingPathComponent("A/Old.md")
        let destination = root.appendingPathComponent("B/New.md")
        let other = root.appendingPathComponent("A/New.md")
        let note = root.appendingPathComponent("A/Index.md")
        let image = root.appendingPathComponent("A/image.png")
        let rewriter = LinkRewriter(root: root, source: source, destination: destination,
                                    notes: [source, other, note], attachments: [image], aliases: ["alias.md": [source]])
        XCTAssertEqual(rewriter.rewrite("[[Old]] [[Alias]] [[Missing]]", in: note).text,
                       "[[B/New]] [[Alias]] [[Missing]]")
        XCTAssertEqual(rewriter.rewrite("![Image](./image.png) [Index](Index.md)", in: source).text,
                       "![Image](../A/image.png) [Index](../A/Index.md)")
    }

    @MainActor
    func testFolderRelocationPreservesLinksSelectionAndPins() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suite = "MarkiNotesTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? files.removeItem(at: root)
        }
        let source = root.appendingPathComponent("Old", isDirectory: true)
        let subfolder = source.appendingPathComponent("Nested", isDirectory: true)
        let destination = root.appendingPathComponent("New", isDirectory: true)
        try files.createDirectory(at: subfolder, withIntermediateDirectories: true)
        let note = subfolder.appendingPathComponent("Note.md")
        let outside = root.appendingPathComponent("Outside.md")
        try Data("[Peer](../Peer.md) [Outside](../../Outside.md)".utf8).write(to: note)
        try Data().write(to: source.appendingPathComponent("Peer.md"))
        try Data().write(to: source.appendingPathComponent("image.png"))
        try Data("[[Old/Nested/Note]] [Note](Old/Nested/Note.md) ![Image](/Old/image.png)".utf8).write(to: outside)
        let vault = Vault(defaults: defaults)
        vault.open(root, background: false)
        vault.folder = subfolder
        vault.terminalFolder = subfolder
        vault.select(note)
        vault.togglePin(note)

        await vault.relocate(source, to: subfolder.appendingPathComponent("Old", isDirectory: true), directory: true) { _, _ in
            XCTFail("A folder cannot be moved into its own subtree")
            return .cancel
        }
        XCTAssertTrue(files.fileExists(atPath: note.path))

        await vault.relocate(source, to: destination, directory: true) { count, notes in
            XCTAssertEqual(count, 3)
            XCTAssertEqual(notes, 1)
            return .update
        }

        let renamedSubfolder = destination.appendingPathComponent("Nested", isDirectory: true)
        let renamedNote = renamedSubfolder.appendingPathComponent("Note.md")
        XCTAssertEqual(vault.selected, renamedNote)
        XCTAssertEqual(vault.folder, renamedSubfolder)
        XCTAssertEqual(vault.terminalFolder, renamedSubfolder)
        XCTAssertTrue(vault.isPinned(renamedNote))
        XCTAssertFalse(vault.isPinned(note))
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8),
                       "[[New/Nested/Note]] [Note](New/Nested/Note.md) ![Image](/New/image.png)")
        XCTAssertEqual(try String(contentsOf: renamedNote, encoding: .utf8), "[Peer](../Peer.md) [Outside](../../Outside.md)")

        let archive = root.appendingPathComponent("Archive", isDirectory: true)
        try files.createDirectory(at: archive, withIntermediateDirectories: false)
        let moved = archive.appendingPathComponent("New", isDirectory: true)
        await vault.relocate(destination, to: moved, directory: true) { _, _ in .update }
        let movedNote = moved.appendingPathComponent("Nested/Note.md")
        XCTAssertEqual(vault.selected, movedNote)
        XCTAssertEqual(try String(contentsOf: movedNote, encoding: .utf8), "[Peer](../Peer.md) [Outside](../../../Outside.md)")
    }

    @MainActor
    func testTrashFolderRemovesDescendantsWithoutTouchingSibling() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suite = "MarkiNotesTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? files.removeItem(at: root)
        }
        for path in [".obsidian", "Folder/Nested", "Folder Other"] {
            try files.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try Data(#"{"trashOption":"local"}"#.utf8).write(to: root.appendingPathComponent(".obsidian/app.json"))
        let folder = root.appendingPathComponent("Folder", isDirectory: true)
        let nested = folder.appendingPathComponent("Nested", isDirectory: true)
        let note = nested.appendingPathComponent("Note.md")
        let sibling = root.appendingPathComponent("Folder Other/Note.md")
        try Data().write(to: note)
        try Data().write(to: sibling)
        let vault = Vault(defaults: defaults)
        vault.open(root, background: false)
        vault.folder = nested
        vault.terminalFolder = nested
        vault.select(note)
        vault.togglePin(note)
        vault.togglePin(sibling)
        vault.edit("Save before trashing", token: vault.editorToken)

        vault.trashFolder(folder)

        let trashed = root.appendingPathComponent(".trash/Folder/Nested/Note.md")
        XCTAssertEqual(try String(contentsOf: trashed, encoding: .utf8), "Save before trashing")
        XCTAssertNil(vault.folder)
        XCTAssertNil(vault.terminalFolder)
        XCTAssertNil(vault.selected)
        XCTAssertEqual(vault.notes.map(\.url.path), [sibling.path])
        XCTAssertEqual(vault.folders.map(\.lastPathComponent), ["Folder Other"])
        XCTAssertFalse(vault.isPinned(note))
        XCTAssertTrue(vault.isPinned(sibling))
    }

    @MainActor
    func testRelocationChoicesAndConcurrentChange() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let suite = "MarkiNotesTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let source = folder.appendingPathComponent("Old.md")
        let destination = folder.appendingPathComponent("New.md")
        let link = folder.appendingPathComponent("Link.md")
        try Data().write(to: source)
        try Data("[[Old]]".utf8).write(to: link)
        let vault = Vault(defaults: defaults)
        vault.open(folder, background: false)
        let original = try XCTUnwrap(vault.notes.first { $0.title == "Old" }?.url)
        await vault.relocate(original, to: destination) { _, _ in .cancel }
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        await vault.relocate(original, to: destination) { _, _ in .skip }
        XCTAssertEqual(try String(contentsOf: link, encoding: .utf8), "[[Old]]")
        XCTAssertTrue(FileManager.default.fileExists(atPath: destination.path))

        try Data("[[New]]".utf8).write(to: link)
        let renamed = try XCTUnwrap(vault.notes.first { $0.title == "New" }?.url)
        await vault.relocate(renamed, to: source) { _, _ in
            try? Data("Changed elsewhere".utf8).write(to: link)
            return .update
        }
        XCTAssertEqual(try String(contentsOf: link, encoding: .utf8), "Changed elsewhere")
        XCTAssertTrue(vault.error?.contains("Link.md") == true)

        let config = folder.appendingPathComponent(".obsidian", isDirectory: true)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try Data(#"{"alwaysUpdateLinks":true}"#.utf8).write(to: config.appendingPathComponent("app.json"))
        try Data("[[Old]]".utf8).write(to: link)
        let restored = try XCTUnwrap(vault.notes.first { $0.title == "Old" }?.url)
        vault.select(restored)
        vault.edit("Unsaved self-link: [[Old]]", token: vault.editorToken)
        await vault.relocate(restored, to: destination) { _, _ in
            XCTFail("Automatic updates should not prompt")
            return .cancel
        }
        XCTAssertEqual(try String(contentsOf: link, encoding: .utf8), "[[New]]")
        XCTAssertEqual(vault.text, "Unsaved self-link: [[New]]")
        XCTAssertEqual(vault.externalPreviousURL, restored)
        XCTAssertEqual(vault.linkUpdateStatus, "Updated 2 links in 2 notes")

        try FileManager.default.removeItem(at: config.appendingPathComponent("app.json"))
        let moved = try XCTUnwrap(vault.selected)
        await vault.relocate(moved, to: source) { _, _ in
            vault.edit("Newer edit: [[New]]", token: vault.editorToken)
            return .update
        }
        XCTAssertEqual(try String(contentsOf: source, encoding: .utf8), "Newer edit: [[New]]")
        XCTAssertEqual(vault.text, "Newer edit: [[New]]")
        XCTAssertTrue(vault.error?.contains("Old.md") == true)
    }

    @MainActor
    func testTerminationWaitsForRelocationWritesAndSavesPendingEdit() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? files.removeItem(at: root)
        }
        try Data("Original".utf8).write(to: root.appendingPathComponent("Original.md"))
        for index in 0..<50 {
            try Data("[[Original]]".utf8).write(to: root.appendingPathComponent("Link \(index).md"))
        }
        let vault = Vault(defaults: defaults)
        vault.open(root, background: false)
        defer { vault.close() }
        let source = try XCTUnwrap(vault.notes.first { $0.title == "Original" }?.url)
        let destination = source.deletingLastPathComponent().appendingPathComponent("Renamed.md")
        vault.select(source)

        var reply: Bool?
        var quitRequest: Task<Void, Never>?
        await vault.relocate(source, to: destination) { _, _ in
            // The main actor runs this when relocation suspends for its disk writes.
            quitRequest = Task {
                let deferred = vault.deferTerminationWhileWriting { reply = $0 }
                XCTAssertTrue(deferred)
                XCTAssertNil(reply)
                vault.edit("Typed while writing", token: vault.editorToken)
            }
            return .update
        }
        await quitRequest?.value
        XCTAssertEqual(reply, true)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "Typed while writing")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("Link 49.md"), encoding: .utf8), "[[Renamed]]")
    }

    func testRenameRewritesPartiallyEncodedLink() {
        let source = root.appendingPathComponent("Old Note.md")
        let destination = root.appendingPathComponent("New Note.md")
        let other = root.appendingPathComponent("Other.md")
        let rewriter = LinkRewriter(root: root, source: source, destination: destination,
                                    notes: [source, other], attachments: [], aliases: [:])
        let result = rewriter.rewrite("[open](%4Fld%20%4Eote.md)", in: other)
        XCTAssertEqual(result.text, "[open](New%20Note.md)")
        XCTAssertEqual(result.count, 1)
    }

    func testScanBudgetForFiveThousandNotes() {
        let source = root.appendingPathComponent("Old.md")
        let destination = root.appendingPathComponent("New.md")
        let notes = (0..<5_000).map { root.appendingPathComponent("Notes/Note-\($0).md") }
        let started = ContinuousClock.now
        let rewriter = LinkRewriter(root: root, source: source, destination: destination,
                                    notes: notes + [source], attachments: [], aliases: [:])
        let count = notes.reduce(0) { total, note in
            total + rewriter.rewrite("A link to [[Old]], an unchanged [[Note-1]], and `[[Old]]`.", in: note).count
        }
        XCTAssertEqual(count, notes.count)
        XCTAssertLessThan(started.duration(to: .now), .seconds(10))
    }
}
