import XCTest
@testable import MarkiNotes

final class ColorThemeTests: XCTestCase {
    func testNativeAccentsMatchBundledEditor() throws {
        let page = try XCTUnwrap(Bundle(for: Vault.self).url(forResource: "index", withExtension: "html",
                                                           subdirectory: "editor"))
        let html = try String(contentsOf: page, encoding: .utf8)
        for theme in ColorTheme.allCases {
            let selector = theme == .blue ? ":root" : #":root:where\(\[data-theme=["']?"# +
                theme.rawValue + #"["']?\]\)"#
            let pattern = selector +
                #"\s*\{[^}]*--accent:\s*light-dark\(\s*(#[a-fA-F0-9]{6})\s*,\s*(#[a-fA-F0-9]{6})\s*\)"#
            let regex = try NSRegularExpression(pattern: pattern)
            let content = html as NSString
            let match = try XCTUnwrap(regex.firstMatch(in: html, range: NSRange(location: 0, length: content.length)),
                                      "Missing palette for \(theme.title)")
            for (index, dark) in [false, true].enumerated() {
                let accent = theme.accent(dark: dark)
                let rgb = [accent.redComponent, accent.greenComponent, accent.blueComponent]
                    .map { String(format: "%02x", Int(($0 * 255).rounded())) }.joined()
                XCTAssertEqual("#\(rgb)", content.substring(with: match.range(at: index + 1)).lowercased(), theme.title)
            }
        }
    }
}
