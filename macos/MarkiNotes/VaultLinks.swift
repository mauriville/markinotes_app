import Foundation

struct VaultLinkSettings: Decodable {
    var attachmentFolderPath: String?
    var useMarkdownLinks: Bool?
    var newLinkFormat: String?
    var alwaysUpdateLinks: Bool?
    var newFileLocation: String?
    var newFileFolderPath: String?
    var userIgnoreFilters: [String]?
    var trashOption: String?

    func excludes(_ path: String) -> Bool {
        (userIgnoreFilters ?? []).contains { filter in
            if filter.count > 2, filter.hasPrefix("/"), filter.hasSuffix("/") {
                return path.range(of: String(filter.dropFirst().dropLast()), options: .regularExpression) != nil
            }
            let prefix = filter.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return !prefix.isEmpty && (path == prefix || path.hasPrefix(prefix + "/"))
        }
    }

    static func read(from root: URL) -> Self {
        let config = root.appendingPathComponent(".obsidian/app.json")
        guard VaultLinks.contains(config, in: root) else { return Self() }
        return decode(at: config) ?? Self()
    }

    fileprivate static func decode(at config: URL) -> Self? {
        guard let data = try? Data(contentsOf: config) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

final class VaultSettingsCache: @unchecked Sendable {
    private struct Version: Equatable {
        let path: String
        let modified: Date
        let size: UInt64
        let inode: UInt64
    }

    private let lock = NSLock()
    private var cached: (Version, VaultLinkSettings)?

    func read(from root: URL) -> VaultLinkSettings {
        let config = root.appendingPathComponent(".obsidian/app.json")
        let resolved = config.resolvingSymlinksInPath()
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path),
              let date = attributes[.modificationDate] as? Date,
              let size = attributes[.size] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber else { return .init() }
        let version = Version(path: resolved.path, modified: date, size: size.uint64Value, inode: inode.uint64Value)
        // Validate containment even on hits: a symlink could now point outside this vault.
        guard VaultLinks.contains(resolved, in: root) else { return .init() }
        if let hit = lock.withLock({ cached }), hit.0 == version { return hit.1 }
        guard let settings = VaultLinkSettings.decode(at: resolved) else { return .init() }
        lock.withLock { cached = (version, settings) }
        return settings
    }
}

enum VaultLinks {
    static func contains(_ file: URL, in root: URL) -> Bool {
        let file = file.standardizedFileURL
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        var ancestor = file
        while !FileManager.default.fileExists(atPath: ancestor.path) {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: ancestor.path)) != nil { return false }
            let parent = ancestor.deletingLastPathComponent()
            guard parent.path != ancestor.path else { return false }
            ancestor = parent
        }
        return ancestor.resolvingSymlinksInPath().pathComponents.starts(with: root.pathComponents)
    }

    static func resolve(_ path: String, root: URL, folder: URL, candidates: [URL],
                        wiki: Bool, aliases: [String: [URL]] = [:]) -> URL? {
        guard !path.isEmpty, !path.hasPrefix("//") else { return nil }
        let relativePath = String(path.drop(while: { $0 == "/" }))
        let bases = path.hasPrefix("/") ? [root] : wiki && !path.hasPrefix(".")
            ? [root, folder] : [folder, root]
        for base in bases {
            let url = base.appendingPathComponent(relativePath).standardizedFileURL
            guard contains(url, in: root) else { continue }
            let path = url.resolvingSymlinksInPath().path
            if let match = candidates.first(where: { $0.path == url.path || $0.resolvingSymlinksInPath().path == path }) {
                return match
            }
            let matches = candidates.filter { $0.standardizedFileURL.path.caseInsensitiveCompare(url.path) == .orderedSame }
            if matches.count == 1 { return matches[0] }
        }
        guard wiki, !path.contains("/") else { return nil }
        let names = candidates.filter { $0.lastPathComponent.caseInsensitiveCompare(path) == .orderedSame }
        let matches = names.isEmpty ? aliases[path.lowercased()] ?? [] : names
        if matches.count == 1 { return matches[0] }
        let local = matches.filter { $0.deletingLastPathComponent().path == folder.path }
        return local.count == 1 ? local[0] : nil
    }

    static func relativePath(to file: URL, from folder: URL) -> String {
        let from = folder.pathComponents
        let to = file.pathComponents
        let common = zip(from, to).prefix { $0 == $1 }.count
        return (Array(repeating: "..", count: from.count - common) + to.dropFirst(common)).joined(separator: "/")
    }

    // Obsidian writes aliases as a top-level YAML sequence.
    static func aliases(in text: String) -> [String] {
        guard text.hasPrefix("---\n") || text.hasPrefix("---\r\n") else { return [] }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---"),
              let start = lines[1..<end].firstIndex(where: { $0.hasPrefix("aliases:") }) else { return [] }
        let inline = lines[start].dropFirst("aliases:".count).trimmingCharacters(in: .whitespaces)
        let entries: [String]
        if inline.hasPrefix("["), inline.hasSuffix("]") {
            entries = inline.dropFirst().dropLast().components(separatedBy: ",")
        } else if inline.isEmpty {
            entries = lines[(start + 1)..<end].prefix { $0.trimmingCharacters(in: .whitespaces).hasPrefix("- ") }
                .map { String($0.trimmingCharacters(in: .whitespaces).dropFirst(2)) }
        } else {
            entries = [inline]
        }
        return entries.map {
            let value = $0.trimmingCharacters(in: .whitespaces)
            if value.count >= 2, let quote = value.first, "\"'".contains(quote), value.last == quote {
                return String(value.dropFirst().dropLast())
            }
            return value
        }.filter { !$0.isEmpty }
    }
}
