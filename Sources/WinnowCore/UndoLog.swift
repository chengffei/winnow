import Foundation

/// Lines written to disk while a batch of moves is carried out, one before each move, so a crash or a
/// forced quit halfway leaves a record of everything that was moved.
public final class UndoJournal: @unchecked Sendable {
    struct Line: Codable, Equatable {
        var from: String
        var to: String
        /// An emptied folder that went to the Trash or was deleted, rather than something that was moved out.
        var folder: Bool?
        /// Takes the last matching line back: the move failed, or was undone.
        var undone: Bool?
    }

    private static let registry = NSLock()
    nonisolated(unsafe) private static var active = Set<String>()

    private let url: URL
    private let lock = NSLock()
    private var handle: FileHandle?

    /// nil when the file cannot be written or another batch is writing to it. The batch then runs without
    /// a journal, and its record is saved at the end only. `keeping` adds to what the file holds.
    init?(_ url: URL, keeping: Bool = false) {
        guard Self.registry.withLock({ Self.active.insert(url.path).inserted }) else { return nil }
        self.url = url
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !keeping || !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        handle = try? FileHandle(forWritingTo: url)
        guard let handle, (try? handle.seekToEnd()) != nil else {
            _ = Self.registry.withLock { Self.active.remove(url.path) }
            return nil
        }
    }

    deinit { close(keep: true) }

    /// Call before making a move.
    func will(_ from: String, _ to: String, folder: Bool = false) {
        write([Line(from: from, to: to, folder: folder ? true : nil)])
    }

    /// Call when a move noted before failed, or was put back.
    func undone(_ from: String, _ to: String) {
        write([Line(from: from, to: to, undone: true)])
    }

    /// Corrects where a move noted before ended up.
    func moved(_ from: String, notTo planned: String, but to: String, folder: Bool = false) {
        write([Line(from: from, to: planned, undone: true), Line(from: from, to: to, folder: folder ? true : nil)])
    }

    /// Lines start with the line break, so one cut short by a full disk does not spoil the next.
    func write(_ lines: [Line]) {
        var data = Data()
        for line in lines {
            guard let json = try? JSONEncoder().encode(line) else { continue }
            data.append(0x0A)
            data.append(json)
        }
        lock.withLock { try? handle?.write(contentsOf: data) }
    }

    /// Ends the journal. It is removed unless `keep`, for when the finished record could not be saved.
    public func close(keep: Bool) {
        let open = lock.withLock { () -> FileHandle? in
            defer { handle = nil }
            return handle
        }
        guard let open else { return }
        try? open.close()
        if !keep { try? FileManager.default.removeItem(at: url) }
        _ = Self.registry.withLock { Self.active.remove(url.path) }
    }

    /// What a batch that never finished had moved. Empty while a batch is still writing.
    static func leftover(_ url: URL) -> [Line] {
        guard !registry.withLock({ active.contains(url.path) }), let data = try? Data(contentsOf: url) else { return [] }
        var lines: [Line] = []
        for raw in data.split(separator: 0x0A) {
            guard let line = try? JSONDecoder().decode(Line.self, from: Data(raw)) else { continue }
            if line.undone == true {
                if let i = lines.lastIndex(where: { $0.from == line.from && $0.to == line.to }) { lines.remove(at: i) }
            } else {
                lines.append(line)
            }
        }
        return lines
    }

    /// Removes a leftover journal; one still being written is left alone.
    static func discard(_ url: URL) {
        guard !registry.withLock({ active.contains(url.path) }) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// The last batch of one tool on disk, so Undo survives a restart. It is replaced only by a batch that
/// moved something, and undoing takes out only what went back.
public struct UndoLog<Batch: Codable & Equatable> {
    let file: URL
    let empty: Batch
    let isEmpty: (Batch) -> Bool
    /// The lines that stand for a batch, and the batch that lines stand for.
    let lines: (Batch) -> [UndoJournal.Line]
    let recover: ([UndoJournal.Line]) -> Batch

    private var journalFile: URL { file.deletingPathExtension().appendingPathExtension("journal") }

    private var saved: Batch {
        guard let data = try? Data(contentsOf: file) else { return empty }
        return (try? JSONDecoder().decode(Batch.self, from: data)) ?? empty
    }

    public func load() -> Batch {
        let left = UndoJournal.leftover(journalFile)
        return left.isEmpty ? saved : recover(left)
    }

    @discardableResult
    func save(_ batch: Batch) -> Bool {
        let fm = FileManager.default
        if isEmpty(batch) {
            try? fm.removeItem(at: file)
        } else {
            try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let data = try? JSONEncoder().encode(batch), (try? data.write(to: file, options: .atomic)) != nil else { return false }
        }
        UndoJournal.discard(journalFile)
        return true
    }

    /// Starts a batch. The record of the one before stays until `finish`.
    public func begin() -> UndoJournal? {
        let left = UndoJournal.leftover(journalFile)
        if !left.isEmpty, !save(recover(left)) { return nil }
        return UndoJournal(journalFile)
    }

    /// Ends a batch. One that moved nothing leaves the record of the batch before it in place.
    public func finish(_ journal: UndoJournal?, _ batch: Batch) {
        let stored = isEmpty(batch) || save(batch)
        journal?.close(keep: !stored)
    }

    /// Starts undoing `batch`: the journal then holds what is still to be put back.
    public func beginUndo(_ batch: Batch) -> UndoJournal? {
        let journal = begin()
        journal?.write(lines(batch))
        return journal
    }

    /// Keeps what could not be put back, so Undo can be tried again. A newer batch saved meanwhile stays.
    public func finishUndo(_ journal: UndoJournal?, of batch: Batch, left: Batch) {
        let stored = saved != batch || save(left)
        journal?.close(keep: !stored)
    }
}

extension UndoLog where Batch == [Renamer.Move] {
    init(file: URL) {
        self.init(file: file, empty: [], isEmpty: \.isEmpty,
                  lines: { $0.map { UndoJournal.Line(from: $0.from, to: $0.to) } },
                  recover: { $0.map { Renamer.Move(from: $0.from, to: $0.to) } })
    }
}

extension UndoLog where Batch == Unnester.Batch {
    init(file: URL) {
        self.init(file: file, empty: Unnester.Batch(), isEmpty: \.isEmpty, lines: Unnester.lines, recover: Unnester.recover)
    }
}
