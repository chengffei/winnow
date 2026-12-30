import Foundation

/// One JSON file per scan under Application Support, so a long NAS scan survives a restart.
/// Beside each is a small summary for the History page, so the results themselves are read only when opened.
/// Everything goes through one queue, so an older copy of a record never replaces a newer one.
public enum Store {
    public static var directory: URL {
        if let env = ProcessInfo.processInfo.environment["WINNOW_STORE"] { return URL(fileURLWithPath: env) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Winnow/scans", isDirectory: true)
    }

    /// Where the other tools keep their files.
    public static var supportFolder: URL { directory.deletingLastPathComponent() }

    private static let queue = DispatchQueue(label: "winnow.store", qos: .userInitiated)

    private static func file(_ id: UUID, _ ext: String) -> URL { directory.appendingPathComponent("\(id.uuidString).\(ext)") }

    // MARK: Reading

    /// Summaries that are ready, newest first, and the scans that have none yet: saved by an older version,
    /// or cut short while moving files. Those need `summarize`, which reads the whole record.
    public static func loadSummaries() -> (ready: [ScanSummary], rest: [UUID]) {
        queue.sync {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            var ready: [ScanSummary] = [], rest: [UUID] = []
            for name in names where name.hasSuffix(".json") {
                guard let id = UUID(uuidString: (name as NSString).deletingPathExtension) else { continue }
                if let summary = freshSummary(id) { ready.append(summary) } else { rest.append(id) }
            }
            return (ready.sorted { $0.date > $1.date }, rest)
        }
    }

    private static func freshSummary(_ id: UUID) -> ScanSummary? {
        func modified(_ url: URL) -> Date? {
            (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
        }
        guard !FileManager.default.fileExists(atPath: file(id, "journal").path),
              let record = modified(file(id, "json")), let summary = modified(file(id, "summary")), summary >= record,
              let data = try? Data(contentsOf: file(id, "summary")) else { return nil }
        return try? JSONDecoder().decode(ScanSummary.self, from: data)
    }

    /// Reads a whole record to write its summary. Moves that a crash kept out of the record are added first.
    public static func summarize(_ id: UUID) -> ScanSummary? {
        queue.sync {
            guard var record = read(id) else { return nil }
            let journal = file(id, "journal")
            let moves = UndoJournal.leftover(journal)
            if moves.isEmpty {
                write(ScanSummary(record))
            } else {
                Processor.applyJournal(moves, to: &record)
                guard write(record) else { return ScanSummary(record) }
            }
            UndoJournal.discard(journal)
            return ScanSummary(record)
        }
    }

    public static func load(_ id: UUID) -> ScanRecord? { queue.sync { read(id) } }

    private static func read(_ id: UUID) -> ScanRecord? {
        guard let data = try? Data(contentsOf: file(id, "json")) else { return nil }
        return try? JSONDecoder().decode(ScanRecord.self, from: data)
    }

    // MARK: Writing

    @discardableResult
    public static func save(_ record: ScanRecord) -> Bool { queue.sync { write(record) } }

    /// Saves in the background, in the order asked. `done` gets whether it worked, off the main thread.
    public static func saveLater(_ record: ScanRecord, done: @escaping @Sendable (Bool) -> Void = { _ in }) {
        queue.async { done(write(record)) }
    }

    @discardableResult
    private static func write(_ record: ScanRecord) -> Bool {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(record),
              (try? data.write(to: file(record.id, "json"), options: .atomic)) != nil else { return false }
        write(ScanSummary(record))
        return true
    }

    private static func write(_ summary: ScanSummary) {
        guard let data = try? JSONEncoder().encode(summary) else { return }
        try? data.write(to: file(summary.id, "summary"), options: .atomic)
    }

    /// Notes each move into a staging folder as it is made, until the record with all of them is saved.
    public static func beginMoves(_ id: UUID) -> UndoJournal? {
        UndoJournal(file(id, "journal"), keeping: true)
    }

    public static func delete(_ id: UUID) {
        queue.sync {
            for ext in ["json", "summary", "journal"] { try? FileManager.default.removeItem(at: file(id, ext)) }
        }
    }

    public static func deleteAll() {
        queue.sync {
            let dir = directory
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            for name in names where [".json", ".summary", ".journal"].contains(where: name.hasSuffix) {
                try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
            }
        }
    }
}
