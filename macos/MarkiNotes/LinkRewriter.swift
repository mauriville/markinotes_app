import Foundation

struct LinkRewriter {
    let root: URL
    private let moved: [URL: URL]
    private let before: Index
    private let after: Index
    private let sourceNames: Set<String>

    init(root: URL, source: URL, destination: URL, notes: [URL], attachments: [URL], aliases: [String: [URL]]) {
        self.init(root: root, moved: [source: destination], notes: notes, attachments: attachments, aliases: aliases)
    }

    init(root: URL, moved: [URL: URL], notes: [URL], attachments: [URL], aliases: [String: [URL]]) {
        self.root = root
        self.moved = moved
        sourceNames = Set(aliases.compactMap { key, targets in
            targets.contains { moved[$0] != nil } ? String(key.dropLast(3)) : nil
        }).union(moved.keys.map { $0.deletingPathExtension().lastPathComponent.lowercased() })
        before = Index(notes: notes, attachments: attachments, aliases: aliases)
        after = Index(notes: notes.map { moved[$0] ?? $0 }, attachments: attachments.map { moved[$0] ?? $0 },
                      aliases: aliases.mapValues { $0.map { moved[$0] ?? $0 } })
    }

    private struct Index {
        let paths: [String: [URL]]
        let names: [String: [URL]]
        let aliases: [String: [URL]]

        init(notes: [URL], attachments: [URL], aliases: [String: [URL]]) {
            let files = notes + attachments
            paths = Dictionary(grouping: files) { $0.standardizedFileURL.path.lowercased() }
            names = Dictionary(grouping: files) { $0.lastPathComponent.lowercased() }
            self.aliases = aliases
        }

        func resolve(_ path: String, wiki: Bool, folder: URL, root: URL) -> URL? {
            guard !path.isEmpty, !path.hasPrefix("//") else { return nil }
            let address = String(path.drop(while: { $0 == "/" }))
            let bases = path.hasPrefix("/") ? [root] : wiki && !path.hasPrefix(".") ? [root, folder] : [folder, root]
            let implicitNote = !path.lowercased().hasSuffix(".md")
            let keys = implicitNote ? [address, address + ".md"] : [address]
            for key in keys {
                for base in bases {
                    let absolute = base.appendingPathComponent(key).standardizedFileURL.path.lowercased()
                    if let matches = paths[absolute] { return matches.count == 1 ? matches[0] : nil }
                }
                if wiki, !key.contains("/"), let matches = names[key.lowercased()] ?? aliases[key.lowercased()] {
                    return matches.count == 1 ? matches[0] : nil
                }
            }
            return nil
        }
    }

    // Match code and comments before links, so their contents are never rewritten.
    private static let tokens = try! NSRegularExpression(pattern: #"""
        (?mx)
        ^[\x20\t]*(?:>[\x20\t]*)*(?:(?:[-+*]|\d+[.)])[\x20\t]+)?(?<fence>`{3,}|~{3,})[^\r\n]*(?:\r?\n|\z)
          (?s:.*?)(?:^[\x20\t]*(?:>[\x20\t]*)*\k<fence>[`~]*[\x20\t]*(?=\r?$)|\z)
        | ^(?:\x20{4}|\t)[^\r\n]*
        | <!-- (?s:.*?) (?:-->|\z)
        | %% (?s:.*?) (?:%%|\z)
        | (?<!`)(`+)(?!`)(?s:.*?) (?<!`)\2(?!`)
        | (?<!\\) \[\[ (?<wiki>[^\]\r\n]+) \]\]
        | (?<!\\) \[(?:\\.|[^\]\\\r\n])*\]\(
          [\x20\t]* (?:<(?<angle>[^>\r\n]+)>|(?<plain>(?:\\.|[^\s()\\]|\([^()\r\n]*\))+))
          (?:[\x20\t]+(?:"[^"\r\n]*"|'[^'\r\n]*'|\([^)\r\n]*\)))?[\x20\t]*\)
        """#)

    func rewrite(_ text: String, in note: URL) -> (text: String, count: Int) {
        // Every supported link begins with an opening square bracket.
        guard text.utf8.contains(0x5b) else { return (text, 0) }
        // A URL may percent-encode any subset of its characters.
        if moved[note] == nil, !text.utf8.contains(0x25) {
            let folded = text.lowercased()
            guard sourceNames.contains(where: { folded.contains($0) }) else { return (text, 0) }
        }
        let originalFolder = note.deletingLastPathComponent()
        let newFolder = (moved[note] ?? note).deletingLastPathComponent()
        let result = NSMutableString(string: text)
        let input = text as NSString
        var count = 0
        for token in Self.tokens.matches(in: text, range: NSRange(location: 0, length: input.length)).reversed() {
            let wiki = token.range(withName: "wiki").location != NSNotFound
            let angle = token.range(withName: "angle").location != NSNotFound
            let range = token.range(withName: wiki ? "wiki" : angle ? "angle" : "plain")
            guard range.location != NSNotFound else { continue }
            let target = input.substring(with: range)
            let rawPath = String(target.prefix { $0 != "#" && (!wiki || $0 != "|") })
            guard !rawPath.isEmpty, let path = rawPath.removingPercentEncoding,
                  URLComponents(string: path)?.scheme == nil,
                  let oldTarget = before.resolve(path, wiki: wiki, folder: originalFolder, root: root)
            else { continue }
            let wanted = moved[oldTarget] ?? oldTarget
            guard wanted != oldTarget || originalFolder != newFolder else { continue }
            let short = wiki && !path.contains("/")
            let duplicate = after.names[wanted.lastPathComponent.lowercased(), default: []].count > 1
            let oldName = path.lowercased().hasSuffix(".md")
                ? oldTarget.lastPathComponent : oldTarget.deletingPathExtension().lastPathComponent
            let bareFileName = short && oldName.caseInsensitiveCompare(path) == .orderedSame
            let explicitRelative = path.hasPrefix("./") || path.hasPrefix("../")
            let isRelative = explicitRelative || (!wiki && !path.hasPrefix("/"))
            if after.resolve(path, wiki: wiki, folder: newFolder, root: root) == wanted,
               !(isRelative && originalFolder != newFolder),
               !(bareFileName && duplicate && wanted != oldTarget) { continue }
            let fullPath = VaultLinks.relativePath(to: wanted, from: root)
            let relative = VaultLinks.relativePath(to: wanted, from: newFolder)
            var replacement: String
            if isRelative {
                replacement = relative
                if (path.hasPrefix("./") || wiki) && !relative.hasPrefix("../") { replacement = "./" + relative }
            } else if short && !duplicate {
                replacement = wanted.lastPathComponent
            } else {
                replacement = (path.hasPrefix("/") || (duplicate && !fullPath.contains("/")) ? "/" : "") + fullPath
            }
            if wanted.pathExtension.lowercased() == "md", !path.lowercased().hasSuffix(".md") {
                replacement = String(replacement.dropLast(3))
            }
            if after.resolve(replacement, wiki: wiki, folder: newFolder, root: root) != wanted {
                replacement = "/" + (wanted.pathExtension.lowercased() == "md" && !path.lowercased().hasSuffix(".md")
                    ? String(fullPath.dropLast(3)) : fullPath)
            }
            guard after.resolve(replacement, wiki: wiki, folder: newFolder, root: root) == wanted else { continue }
            if wiki, replacement.contains(where: { "#|[]%\r\n".contains($0) }) { continue }
            if !wiki {
                let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: angle ? "/-._~ " : "/-._~"))
                replacement = replacement.addingPercentEncoding(withAllowedCharacters: allowed) ?? replacement
            }
            guard replacement != rawPath else { continue }
            result.replaceCharacters(in: NSRange(location: range.location, length: rawPath.utf16.count), with: replacement)
            count += 1
        }
        return (result as String, count)
    }
}
