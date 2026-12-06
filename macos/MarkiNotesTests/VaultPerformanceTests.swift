import XCTest
@testable import MarkiNotes

final class VaultPerformanceTests: XCTestCase {
    @MainActor
    func testFiveThousandNoteTimings() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = root.appendingPathComponent("Original.md")
        let second = root.appendingPathComponent("Renamed.md")
        try Data("The target".utf8).write(to: first)
        for index in 0..<4_999 {
            let body = index < 50 ? "[[Original]]\nneedle" : "Unrelated note"
            try Data(body.utf8).write(to: root.appendingPathComponent("Note \(index).md"))
        }
        let vault = Vault(defaults: defaults)
        defer { vault.close() }
        vault.open(root, background: false)
        XCTAssertEqual(vault.notes.count, 5_000)
        let note = try XCTUnwrap(vault.notes.first(where: { $0.title == "Original" }))
        vault.select(note.url)

        var isolatedSaves: [Double] = []
        for iteration in 0..<5 {
            vault.edit("Isolated save \(iteration)", token: vault.editorToken)
            let start = ContinuousClock.now
            XCTAssertTrue(vault.flush())
            isolatedSaves.append(milliseconds(since: start))
            try await Task.sleep(for: .milliseconds(600))
        }
        var saves: [Double] = []
        var searches: [Double] = []
        var renames: [Double] = []
        var renameMainActorGaps: [Double] = []
        for iteration in 0..<3 {
            vault.edit("Target, revision \(iteration)", token: vault.editorToken)
            var start = ContinuousClock.now
            XCTAssertTrue(vault.flush())
            saves.append(milliseconds(since: start))

            vault.query = "needle"
            start = ContinuousClock.now
            await vault.updateSearch(vault.searchRequest)
            searches.append(milliseconds(since: start))
            XCTAssertEqual(vault.visibleNotes.count, 50)

            let source = try XCTUnwrap(vault.selected)
            let name = source.lastPathComponent == first.lastPathComponent ? second.lastPathComponent : first.lastPathComponent
            let destination = source.deletingLastPathComponent().appendingPathComponent(name)
            start = ContinuousClock.now
            var lastBeat = start
            var longestGap = 0.0
            let heartbeat = Task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(10)) } catch { return }
                    longestGap = max(longestGap, milliseconds(since: lastBeat))
                    lastBeat = .now
                }
            }
            await vault.relocate(source, to: destination) { count, notes in
                XCTAssertEqual(count, 50)
                XCTAssertEqual(notes, 50)
                return .update
            }
            heartbeat.cancel()
            renameMainActorGaps.append(max(longestGap, milliseconds(since: lastBeat)))
            renames.append(milliseconds(since: start))
            XCTAssertEqual(vault.selected?.lastPathComponent, destination.lastPathComponent, vault.error ?? "")
        }
        print("Vault benchmark (ms): save \(saves); search including debounce \(searches); rename \(renames); longest main-actor gap during rename \(renameMainActorGaps)")
        print("Vault benchmark (ms): saves without rename \(isolatedSaves)")
    }

    private func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now).components
        return (Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15).rounded()
    }
}
