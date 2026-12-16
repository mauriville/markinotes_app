import XCTest
@testable import MarkiNotes

final class TerminalSessionTests: XCTestCase {
    @MainActor
    func testHidingRetainsDefaultShellButStopsMenuShell() throws {
        let root = FileManager.default.temporaryDirectory
        let session = TerminalSession()
        defer { session.stop() }

        session.show(root: root, folder: nil)
        let original = try XCTUnwrap(session.terminal)
        session.hide()
        session.show(root: root, folder: nil)
        XCTAssertTrue(session.terminal === original)

        let missing = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        session.restart(root: root, folder: missing)
        XCTAssertFalse(session.terminal === original)
        session.hide()
        XCTAssertNil(session.terminal)

        session.show(root: root, folder: nil)
        XCTAssertNotNil(session.terminal)
        XCTAssertFalse(session.terminal === original)
    }
}
