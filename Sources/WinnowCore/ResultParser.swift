import Foundation

/// Reads the JSON files written by czkawka_cli (`-C`).
public enum ResultParser {
    /// Hash mode writes `{"<size>": [[entry, ...], ...]}`; size-name mode writes `[[entry, ...], ...]`.
    /// Reference mode nests `[ref, [entries]]`; both shapes are flattened.
    public static func duplicates(_ data: Data, config: ScanConfig) throws -> [DupGroup] {
        var seen = Set<String>()
        var groups: [DupGroup] = []
        try forEachGroup(in: data) { raw in
            var files: [FileEntry] = []
            for entry in flatten(raw) {
                guard let path = entry["path"] as? String, seen.insert(path).inserted else { continue }
                files.append(FileEntry(path: path,
                                       size: (entry["size"] as? NSNumber)?.uint64Value ?? 0,
                                       modified: (entry["modified_date"] as? NSNumber)?.int64Value ?? 0,
                                       isReference: config.isReference(path)))
            }
            // A group only matters if it has a copy that may be removed.
            guard files.count > 1, files.contains(where: { !$0.isReference }) else { return }
            files.sort { $0.path < $1.path }
            groups.append(DupGroup(id: groups.count, size: files[0].size, files: files))
        }
        return groups
    }

    public static func emptyFolders(_ data: Data, config: ScanConfig) throws -> [EmptyFolder] {
        let root = try JSONSerialization.jsonObject(with: data)
        let list = (root as? [Any]) ?? []
        var result: [EmptyFolder] = []
        var seen = Set<String>()
        for item in list {
            let path = (item as? String) ?? ((item as? [String: Any])?["path"] as? String)
            guard let path, !config.isReference(path), seen.insert(path).inserted else { continue }
            result.append(EmptyFolder(path: path))
        }
        return result.sorted { $0.path < $1.path }
    }

    /// Finds each group's own piece of the file and parses only that, one at a time: with a million
    /// duplicates, a tree of the whole file takes far more memory than the result.
    private static func forEachGroup(in data: Data, _ body: (Any) -> Void) throws {
        // Lists of groups sit under a size in hash mode, and are the whole file in size-name mode.
        let level = data.first { ![0x20, 0x09, 0x0A, 0x0D].contains($0) } == UInt8(ascii: "{") ? 3 : 2
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var depth = 0, start = 0
            var inString = false, escaped = false
            for i in bytes.indices {
                let byte = bytes[i]
                if inString {
                    if escaped { escaped = false }
                    else if byte == UInt8(ascii: "\\") { escaped = true }
                    else if byte == UInt8(ascii: "\"") { inString = false }
                    continue
                }
                switch byte {
                case UInt8(ascii: "\""): inString = true
                case UInt8(ascii: "["), UInt8(ascii: "{"):
                    depth += 1
                    if depth == level { start = i }
                case UInt8(ascii: "]"), UInt8(ascii: "}"):
                    if depth == level {
                        try autoreleasepool { body(try JSONSerialization.jsonObject(with: Data(bytes[start...i]))) }
                    }
                    depth -= 1
                default: break
                }
            }
            guard depth == 0, !inString, !bytes.isEmpty else { throw CocoaError(.propertyListReadCorrupt) }
        }
    }

    private static func flatten(_ value: Any) -> [[String: Any]] {
        if let dict = value as? [String: Any] { return [dict] }
        if let list = value as? [Any] { return list.flatMap(flatten) }
        return []
    }
}
