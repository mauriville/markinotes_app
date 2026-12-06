import CoreGraphics
import XCTest

final class VaultSmokeTests: XCTestCase {
    @MainActor
    func testLargeVaultWorkflow() throws {
        continueAfterFailure = false
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MarkiNotes UI \(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let app = XCUIApplication()
        defer {
            if app.state != .notRunning { app.terminate() }
            UserDefaults.standard.removePersistentDomain(forName: "local.markinotes.mac.UITest.\(id)")
            try? FileManager.default.removeItem(at: root)
        }
        try makeVault(at: root)
        app.launchEnvironment["MARKINOTES_UI_TEST_VAULT"] = root.path
        app.launchEnvironment["MARKINOTES_UI_TEST_ID"] = id
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 15))

        search("Large benchmark", in: app)
        let large = app.staticTexts["Large benchmark"].firstMatch
        XCTAssertTrue(large.waitForExistence(timeout: 15))
        large.click()
        let editor = app.webViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        let note = editor.descendants(matching: .any).matching(identifier: "Note text").firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 15))
        let toolbar = app.toolbars.firstMatch
        XCTAssertTrue(toolbar.exists)
        XCTAssertGreaterThanOrEqual(editor.frame.minY, toolbar.frame.maxY)
        XCTAssertGreaterThanOrEqual(large.frame.minY, toolbar.frame.maxY)
        app.typeText("UiSmokeEdit")
        let largeFile = root.appendingPathComponent("Large benchmark.md")
        eventually("the large note autosaves the typed text") {
            (try? String(contentsOf: largeFile, encoding: .utf8))?.contains("UiSmokeEdit") == true
        }
        capture("Large note after autosave", in: app)

        search("Rename target", in: app)
        let target = app.staticTexts["Rename target"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        target.click()
        target.rightClick()
        app.menuItems["Rename…"].firstMatch.click()
        let name = app.textFields.matching(NSPredicate(format: "value == %@", "Rename target")).firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeKey("a", modifierFlags: .command)
        name.typeText("Renamed benchmark")
        app.buttons["Save"].firstMatch.click()

        let checkingLinks = app.staticTexts["Checking links…"].firstMatch
        XCTAssertTrue(checkingLinks.waitForExistence(timeout: 5))
        capture("Checking links", in: app)
        let update = app.buttons["Update Links"].firstMatch
        XCTAssertTrue(update.waitForExistence(timeout: 15))
        update.click()
        eventually("the app rewrites the incoming links") {
            (0..<50).allSatisfy { index in
                let file = root.appendingPathComponent("Note \(index).md")
                return (try? String(contentsOf: file, encoding: .utf8)) == "[[Renamed benchmark]]"
            }
        }
        XCTAssertTrue(app.staticTexts["Updated 50 links in 50 notes"].firstMatch.waitForExistence(timeout: 10))

        search("PDF benchmark", in: app)
        let pdf = app.staticTexts["PDF benchmark"].firstMatch
        XCTAssertTrue(pdf.waitForExistence(timeout: 10))
        pdf.click()
        let preview = editor.images["First page of report.pdf"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        capture("Inline PDF in Live Preview", in: app)
        app.typeKey("e", modifierFlags: .command)
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        capture("Inline PDF in Reading", in: app)

        search("External benchmark", in: app)
        XCTAssertTrue(app.staticTexts["No matching notes"].firstMatch.waitForExistence(timeout: 10))
        try Data("Written outside the application".utf8).write(to: root.appendingPathComponent("External benchmark.md"))
        XCTAssertTrue(app.staticTexts["External benchmark"].firstMatch.waitForExistence(timeout: 10))

        search("", in: app)
        let searchField = app.searchFields["vault-search"].firstMatch
        XCTAssertEqual(searchField.value as? String, "")
        capture("Cleared search after external edit", in: app)
    }

    @MainActor
    private func search(_ text: String, in app: XCUIApplication) {
        app.typeKey("f", modifierFlags: [.command, .shift])
        let field = app.searchFields["vault-search"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeKey("a", modifierFlags: .command)
        if text.isEmpty { field.typeKey(.delete, modifierFlags: []) }
        else { field.typeText(text) }
    }

    @MainActor
    private func eventually(_ description: String, condition: @escaping () -> Bool) {
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 15), .completed, description)
    }

    @MainActor
    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.windows["main"].screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func makeVault(at root: URL) throws {
        for index in 0..<4_997 {
            let text = index < 50 ? "[[Rename target]]" : "Unrelated content."
            try Data(text.utf8).write(to: root.appendingPathComponent("Note \(index).md"))
        }
        let paragraph = "This is a benchmark paragraph with several words.\n"
        let large = "# Large file\n\n" + String(repeating: paragraph, count: 1_000_000 / paragraph.utf8.count + 1)
        try Data(large.utf8).write(to: root.appendingPathComponent("Large benchmark.md"))
        try Data("This note has 50 incoming links.".utf8).write(to: root.appendingPathComponent("Rename target.md"))
        try Data("# PDF benchmark\n\n![[report.pdf]]\n".utf8).write(to: root.appendingPathComponent("PDF benchmark.md"))
        var page = CGRect(x: 0, y: 0, width: 100, height: 100)
        let pdf = try XCTUnwrap(CGContext(root.appendingPathComponent("report.pdf") as CFURL, mediaBox: &page, nil))
        pdf.beginPDFPage(nil)
        pdf.fill(page.insetBy(dx: 20, dy: 20))
        pdf.endPDFPage()
        pdf.closePDF()
    }
}
