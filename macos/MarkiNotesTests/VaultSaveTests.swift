import XCTest
@testable import MarkiNotes

final class VaultSaveTests: XCTestCase {
    @MainActor
    func testSaveUpdatesOnlyTheSavedNoteAndExternalChangesStillReconcile() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = root.appendingPathComponent("First.md")
        let second = root.appendingPathComponent("Second.md")
        try Data("First".utf8).write(to: first)
        try Data("Second".utf8).write(to: second)
        let vault = Vault(defaults: defaults)
        vault.open(root, background: false)
        XCTAssertEqual(Set(vault.notes.map(\.title)), ["First", "Second"])
        vault.select(try XCTUnwrap(vault.notes.first(where: { $0.title == "First" })?.url))

        try Data("Unrelated external change".utf8).write(to: second, options: .atomic)
        vault.edit("---\naliases: [Updated]\n---\nNew text", token: vault.editorToken)
        XCTAssertTrue(vault.flush())
        XCTAssertEqual(vault.notes.first(where: { $0.title == "First" })?.aliases, ["Updated"])
        XCTAssertEqual(vault.notes.first(where: { $0.title == "Second" })?.excerpt, "Second")

        try Data("External edit".utf8).write(to: first, options: .atomic)
        vault.refresh()
        XCTAssertEqual(vault.text, "External edit")
        XCTAssertEqual(vault.notes.first(where: { $0.title == "Second" })?.excerpt, "Unrelated external change")

        vault.edit("Unsaved edits", token: vault.editorToken)
        try Data("Concurrent edit".utf8).write(to: first, options: .atomic)
        XCTAssertFalse(vault.flush())
        XCTAssertTrue(vault.conflict)
        XCTAssertEqual(vault.text, "Unsaved edits")
    }
}
