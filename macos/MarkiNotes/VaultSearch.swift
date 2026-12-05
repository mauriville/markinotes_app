import Foundation

struct VaultSearch: Equatable, Sendable {
    let root: URL?
    let notesRevision: UInt64
    let folder: URL?
    let query: String
    let pins: Set<String>
    let selected: URL?
    let selectedMatches: Bool

    func results(in notes: [Note], using cache: SearchTextCache) -> [Note] {
        guard let root else { return [] }
        let pinnedPaths = Set(pins.map { root.appendingPathComponent($0).path })
        var matches: [Note] = []
        for note in notes {
            if Task.isCancelled { return [] }
            guard folder == nil || note.folder == folder else { continue }
            if query.isEmpty || note.title.localizedCaseInsensitiveContains(query) {
                matches.append(note)
            } else if !note.downloading {
                let matchesBody = note.url == selected
                    ? selectedMatches : cache.contents(of: note).localizedCaseInsensitiveContains(query)
                if matchesBody { matches.append(note) }
            }
        }
        return matches.sorted {
            let firstPinned = pinnedPaths.contains($0.url.path)
            let secondPinned = pinnedPaths.contains($1.url.path)
            if firstPinned != secondPinned { return firstPinned }
            if $0.modified != $1.modified { return $0.modified > $1.modified }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }
}

// NSCache supports concurrent access; the wrapper has no other mutable state.
final class SearchTextCache: @unchecked Sendable {
    private let cache = NSCache<NSString, NSString>()

    init() { cache.totalCostLimit = 32 * 1024 * 1024 }

    func contents(of note: Note) -> String {
        let key = "\(note.modified.timeIntervalSinceReferenceDate):\(note.url.path)" as NSString
        if let text = cache.object(forKey: key) { return text as String }
        guard let text = try? String(contentsOf: note.url, encoding: .utf8) else { return "" }
        let contents = text as NSString
        let cost = max(1, contents.length * 2)
        if cost <= cache.totalCostLimit { cache.setObject(contents, forKey: key, cost: cost) }
        return text
    }
}
