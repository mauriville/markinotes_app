import XCTest
@testable import MarkiNotes

final class VaultSearchTests: XCTestCase {
    @MainActor
    func testSearchTracksDiskChangesAndUnsavedText() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = root.appendingPathComponent("First.md")
        let second = root.appendingPathComponent("Second.md")
        try Data("Find this phrase".utf8).write(to: first)
        try Data("Other content".utf8).write(to: second)
        let vault = Vault(defaults: defaults)
        vault.open(root, background: false)
        vault.query = "phrase"
        await vault.updateSearch(vault.searchRequest)
        XCTAssertEqual(vault.visibleNotes.map(\.title), ["First"])

        try Data("Changed externally".utf8).write(to: first, options: .atomic)
        vault.refresh()
        await vault.updateSearch(vault.searchRequest)
        XCTAssertTrue(vault.visibleNotes.isEmpty)

        let note = try XCTUnwrap(vault.notes.first(where: { $0.title == "Second" }))
        vault.select(note.url)
        let request = vault.searchRequest
        vault.edit("Unrelated edits", token: vault.editorToken)
        XCTAssertEqual(vault.searchRequest, request)
        vault.edit("New phrase in memory", token: vault.editorToken)
        XCTAssertNotEqual(vault.searchRequest, request)
        await vault.updateSearch(vault.searchRequest)
        XCTAssertEqual(vault.visibleNotes.map(\.title), ["Second"])
        XCTAssertEqual(try String(contentsOf: second, encoding: .utf8), "Other content")
    }
}
