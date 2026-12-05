import XCTest
@testable import MarkiNotes

final class VaultSaveTests: XCTestCase {
    #if DEBUG
    @MainActor
    func testWatcherSkipsAutosaveAndCoalescesExternalChanges() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = root.appendingPathComponent("First.md")
        try Data("First".utf8).write(to: first)
        let vault = Vault(defaults: defaults)
        vault.open(root, background: false)
        XCTAssertFalse(vault.needsPolling)
        // FSEvents can deliver changes from fixture creation in its first batch.
        try await Task.sleep(for: .milliseconds(850))
        let initialScans = vault.scansStarted
        vault.select(try XCTUnwrap(vault.notes.first?.url))
        vault.edit("Saved in app", token: vault.editorToken)
        XCTAssertTrue(vault.flush())
        try await Task.sleep(for: .milliseconds(850))
        XCTAssertEqual(vault.scansStarted, initialScans)

        let other = root.appendingPathComponent("External.md")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", #"for value in 1 2 3; do printf '%s' "$value" > "$1"; sleep 0.05; done"#,
                             "watcher-test", other.path]
        try process.run()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !vault.notes.contains(where: { $0.title == "External" && $0.excerpt == "3" }),
              ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(vault.notes.contains { $0.title == "External" && $0.excerpt == "3" })
        XCTAssertEqual(vault.scansStarted, initialScans + 1)
    }
    #endif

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
