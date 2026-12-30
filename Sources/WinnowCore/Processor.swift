import Foundation

public enum ProcessAction: String, CaseIterable {
    case stage, trash, delete
}

public struct PlanItem: Hashable {
    public var path: String
    public var size: UInt64
    /// Expected modification time; nil for folders.
    public var modified: Int64?
    public var groupID: Int?

    public var isFolder: Bool { groupID == nil }
}

public struct SafetyReport {
    /// Every group still has a kept copy in the marks.
    public var everyGroupKeepsOne = true
    public var noReferenceMarked = true
    /// Marked items that changed or vanished since the scan; they are skipped.
    public var changed: [String] = []
    /// Groups whose kept copies are gone or changed; nothing in them is touched.
    public var unsafeGroups: [Int] = []
    /// Marked items that could not be confirmed as a copy of a kept file: the sampled content
    /// differs, or the kept "copy" is the very same file reached by another path. They are skipped.
    public var unconfirmed: [String] = []
    /// Items that pass every check.
    public var items: [PlanItem] = []
    /// The kept copies of each group in `items`, looked at again right before each item is processed.
    public var kept: [Int: [PlanItem]] = [:]
    /// The scan may have used fingerprints from an earlier one, so a file changed without a new size or
    /// date would still pass for a copy. Before deleting for good, contents are then compared in full.
    public var comparesBeforeDeleting = false

    public var blocking: Bool { !everyGroupKeepsOne || !noReferenceMarked }

    public init() {}
}

public struct ProcessOutcome {
    public var done: [PlanItem] = []
    public var moves: [Move] = []
    public var failures: [(path: String, reason: String)] = []
    public var stagingRoots: [String] = []
    /// Stopped by the user; items after that point were not looked at.
    public var stopped = false
}

public enum Processor {
    public static let stagingPrefix = "_Winnow-Staging-"
    /// Folder names used before 0.2, still recognised so old staging folders are skipped and restorable.
    public static let legacyStagingPrefixes = ["_待清理_"]
    public static var allStagingPrefixes: [String] { [stagingPrefix] + legacyStagingPrefixes }

    public static func plan(_ record: ScanRecord) -> [PlanItem] {
        var items: [PlanItem] = []
        for g in record.groups {
            for f in g.files where f.mark == .delete {
                items.append(PlanItem(path: f.path, size: f.size, modified: f.modified, groupID: g.id))
            }
        }
        for folder in record.emptyFolders where folder.mark == .delete {
            items.append(PlanItem(path: folder.path, size: 0, modified: nil, groupID: nil))
        }
        return items
    }

    /// Looks at the disk again. Slow on network volumes; call off the main thread.
    public static func check(_ record: ScanRecord) -> SafetyReport {
        var report = SafetyReport()
        report.comparesBeforeDeleting = record.config.method == .hash && record.usedCache != false
        for g in record.groups {
            let marked = g.files.filter { $0.mark == .delete }
            guard !marked.isEmpty else { continue }
            if marked.contains(where: { $0.isReference || record.config.isReference($0.path) }) {
                report.noReferenceMarked = false
            }
            let kept = g.files.filter { $0.mark == .keep }
            if kept.isEmpty { report.everyGroupKeepsOne = false; continue }
            // At least one kept copy must still be there, unchanged.
            let keepers = kept.filter { unchanged($0.path, size: $0.size, modified: $0.modified) }
            guard !keepers.isEmpty else {
                report.unsafeGroups.append(g.id)
                continue
            }
            // Size and name alone do not make two files copies, so their content is sampled here.
            let sample = record.config.method == .sizeName
            var passed = false
            for f in marked where !f.isReference {
                guard unchanged(f.path, size: f.size, modified: f.modified) else {
                    report.changed.append(f.path)
                    continue
                }
                guard keepers.contains(where: { isSeparateCopy(f.path, of: $0.path, size: f.size, sample: sample) }) else {
                    report.unconfirmed.append(f.path)
                    continue
                }
                report.items.append(PlanItem(path: f.path, size: f.size, modified: f.modified, groupID: g.id))
                passed = true
            }
            if passed {
                report.kept[g.id] = keepers.map { PlanItem(path: $0.path, size: $0.size, modified: $0.modified, groupID: g.id) }
            }
        }
        for folder in record.emptyFolders where folder.mark == .delete {
            if record.config.isReference(folder.path) { report.noReferenceMarked = false; continue }
            if isStillEmpty(folder.path) {
                report.items.append(PlanItem(path: folder.path, size: 0, modified: nil, groupID: nil))
            } else {
                report.changed.append(folder.path)
            }
        }
        return report
    }

    static func unchanged(_ path: String, size: UInt64, modified: Int64) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let s = (attrs[.size] as? NSNumber)?.uint64Value,
              let m = attrs[.modificationDate] as? Date else { return false }
        return s == size && Int64(m.timeIntervalSince1970) == modified
    }

    /// Whether `path` is a second file holding what `kept` holds. The same file reached by two
    /// paths (a hard link, or `/Users` and `/System/Volumes/Data/Users`) is not a copy: removing
    /// one path removes the only file. With `sample`, the first, middle and last megabyte must match.
    static func isSeparateCopy(_ path: String, of kept: String, size: UInt64, sample: Bool) -> Bool {
        guard path != kept, let a = identity(path), let b = identity(kept), a != b else { return false }
        return !sample || sameSample(path, kept, size: size)
    }

    private struct FileIdentity: Equatable { let volume: UInt64, file: UInt64 }

    private static func identity(_ path: String) -> FileIdentity? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let volume = (attrs[.systemNumber] as? NSNumber)?.uint64Value,
              let file = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
        return FileIdentity(volume: volume, file: file)
    }

    /// Compares up to three megabytes of two files of the same size. Not proof that they are
    /// equal, but two different photos or disk images of one size differ within the first megabyte.
    static func sameSample(_ a: String, _ b: String, size: UInt64) -> Bool {
        guard let fa = FileHandle(forReadingAtPath: a), let fb = FileHandle(forReadingAtPath: b) else { return false }
        defer { try? fa.close(); try? fb.close() }
        let window: UInt64 = 1 << 20
        var offsets: [UInt64] = [0]
        if size > window { offsets.append(size - window) }
        if size > 3 * window { offsets.append(size / 2) }
        for offset in offsets {
            guard (try? fa.seek(toOffset: offset)) != nil, (try? fb.seek(toOffset: offset)) != nil,
                  let da = try? fa.read(upToCount: Int(window)), let db = try? fb.read(upToCount: Int(window)),
                  da == db else { return false }
        }
        return true
    }

    /// Reads both files from start to end. A read that fails counts as different.
    static func sameContent(_ a: String, _ b: String, isCancelled: () -> Bool = { false }) -> Bool {
        guard let fa = FileHandle(forReadingAtPath: a), let fb = FileHandle(forReadingAtPath: b) else { return false }
        defer { try? fa.close(); try? fb.close() }
        while !isCancelled() {
            // nil: go on; otherwise the answer.
            let answer = autoreleasepool { () -> Bool? in
                do {
                    let da = try fa.read(upToCount: 4 << 20) ?? Data(), db = try fb.read(upToCount: 4 << 20) ?? Data()
                    if da != db { return false }
                    return da.isEmpty ? true : nil
                } catch { return false }
            }
            if let answer { return answer }
        }
        return false
    }

    /// Empty means nothing below it but folders and Finder's .DS_Store. A symbolic link counts as
    /// content, whatever it points at.
    static func isStillEmpty(_ path: String) -> Bool {
        let fm = FileManager.default
        guard (try? fm.attributesOfItem(atPath: path))?[.type] as? FileAttributeType == .typeDirectory,
              let walker = fm.enumerator(atPath: path) else { return false }
        for case let rel as String in walker {
            let type = (try? fm.attributesOfItem(atPath: path + "/" + rel))?[.type] as? FileAttributeType
            if type == .typeDirectory { continue }
            if type == .typeRegular, (rel as NSString).lastPathComponent == ".DS_Store" { continue }
            return false
        }
        return true
    }

    /// Removes a folder that holds nothing but folders and .DS_Store. `rmdir` refuses a folder
    /// with anything in it, so a file that appeared after the check is never deleted along with it.
    static func removeEmptyFolder(_ path: String) throws {
        let fm = FileManager.default
        for name in try fm.contentsOfDirectory(atPath: path) {
            let child = path + "/" + name
            let type = try fm.attributesOfItem(atPath: child)[.type] as? FileAttributeType
            if type == .typeDirectory {
                try removeEmptyFolder(child)
            } else if type == .typeRegular, name == ".DS_Store" {
                try fm.removeItem(atPath: child)
            } else {
                throw Refusal(L("The folder is no longer empty"))
            }
        }
        guard rmdir(path) == 0 else { throw Refusal(String(cString: strerror(errno))) }
    }

    /// Why one item was left alone.
    struct Refusal: LocalizedError {
        let reason: String
        init(_ reason: String) { self.reason = reason }
        var errorDescription: String? { reason }
    }

    public static func isLocal(_ path: String) -> Bool {
        let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIsLocalKey])
        return values?.volumeIsLocal ?? true
    }

    /// Where a staged item goes: a dated folder at the top of its own volume, so the move is a rename.
    /// Items on the startup disk go under the home folder instead, since / is not writable.
    public static func stagingTarget(for path: String, date: Date, home: String = NSHomeDirectory()) -> (root: String, target: String) {
        let folder = stagingPrefix + dayString(date)
        let volume = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeURLKey]))?.volume?.path ?? "/"
        let base: String
        let rel: String
        if volume != "/" && Paths.contains(volume, path) {
            base = volume
            rel = String(path.dropFirst(volume.count))
        } else if Paths.contains(home, path) {
            base = home
            rel = String(path.dropFirst(home.count))
        } else {
            base = home
            rel = path
        }
        let root = (base as NSString).appendingPathComponent(folder)
        return (root, root + (rel.hasPrefix("/") ? rel : "/" + rel))
    }

    static func dayString(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// Looks at every item again right before touching it: the sheet may have been open for a
    /// while, and thousands of items on a network drive take minutes. `kept` is `SafetyReport.kept`;
    /// a group missing from it is processed without looking at its kept copies. With `comparing`,
    /// files about to be deleted for good are first read in full and compared with a kept copy.
    public static func execute(_ action: ProcessAction, items: [PlanItem], kept: [Int: [PlanItem]] = [:],
                               comparing: Bool = false, date: Date = Date(), home: String = NSHomeDirectory(),
                               journal: UndoJournal? = nil, isCancelled: () -> Bool = { false },
                               progress: ((Int) -> Void)? = nil) -> ProcessOutcome {
        let fm = FileManager.default
        var outcome = ProcessOutcome()
        var roots = Set<String>()
        var goneFolders: [String] = []
        for (n, item) in items.enumerated() {
            if isCancelled() { outcome.stopped = true; break }
            do {
                if let group = item.groupID {
                    guard let modified = item.modified, unchanged(item.path, size: item.size, modified: modified) else {
                        throw Refusal(L("Changed since the scan"))
                    }
                    if let keepers = kept[group] {
                        func holds(_ k: PlanItem) -> Bool {
                            unchanged(k.path, size: k.size, modified: k.modified ?? -1)
                                && isSeparateCopy(item.path, of: k.path, size: item.size, sample: false)
                        }
                        let copies = keepers.filter(holds)
                        guard !copies.isEmpty else { throw Refusal(L("The kept copy is gone or changed")) }
                        if comparing, action == .delete {
                            let same = copies.first { sameContent(item.path, $0.path, isCancelled: isCancelled) }
                            if isCancelled() { outcome.stopped = true; break }
                            guard let same else { throw Refusal(L("Its content is not the same as the kept copy’s")) }
                            // Reading a large file takes a while, so look once more.
                            guard holds(same), unchanged(item.path, size: item.size, modified: modified) else {
                                throw Refusal(L("Changed since the scan"))
                            }
                        }
                    }
                } else if !fm.fileExists(atPath: item.path), goneFolders.contains(where: { Paths.contains($0, item.path) }) {
                    // Went with an empty folder above it earlier in this run.
                    outcome.done.append(item)
                    progress?(n + 1)
                    continue
                } else {
                    guard isStillEmpty(item.path) else { throw Refusal(L("The folder is no longer empty")) }
                }
                switch action {
                case .stage:
                    let (root, target) = stagingTarget(for: item.path, date: date, home: home)
                    let dest = freeName(target)
                    journal?.will(item.path, dest)
                    do {
                        try fm.createDirectory(atPath: (dest as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                        try fm.moveItem(atPath: item.path, toPath: dest)
                    } catch {
                        journal?.undone(item.path, dest)
                        throw error
                    }
                    outcome.moves.append(Move(from: item.path, to: dest))
                    roots.insert(root)
                case .trash:
                    try fm.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
                case .delete:
                    if item.isFolder { try removeEmptyFolder(item.path) } else { try fm.removeItem(atPath: item.path) }
                }
                if item.isFolder { goneFolders.append(item.path) }
                outcome.done.append(item)
            } catch {
                outcome.failures.append((item.path, error.localizedDescription))
            }
            progress?(n + 1)
        }
        outcome.stagingRoots = roots.sorted()
        return outcome
    }

    /// Puts staged items back, newest move first. Returns the moves that could not be undone.
    public static func restore(_ moves: [Move]) -> (restored: [Move], failures: [(path: String, reason: String)]) {
        let fm = FileManager.default
        var restored: [Move] = []
        var failures: [(String, String)] = []
        for m in moves.reversed() {
            if fm.fileExists(atPath: m.from), !fm.fileExists(atPath: m.to), Renamer.volumeIsMounted(m.to) {
                // Back already: an earlier restore was cut short before the record was saved.
                restored.append(m)
                continue
            }
            if fm.fileExists(atPath: m.from) {
                failures.append((m.from, L("Something with the same name is already there")))
                continue
            }
            do {
                try fm.createDirectory(atPath: (m.from as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                try fm.moveItem(atPath: m.to, toPath: m.from)
                restored.append(m)
            } catch {
                failures.append((m.to, error.localizedDescription))
            }
        }
        return (restored, failures)
    }

    /// Drops processed items from the record; groups left with one copy are no longer duplicates.
    public static func applyOutcome(_ outcome: ProcessOutcome, to record: inout ScanRecord) {
        let done = Set(outcome.done.map(\.path))
        for g in record.groups.indices {
            record.groups[g].files.removeAll { done.contains($0.path) }
        }
        record.groups.removeAll { $0.files.count < 2 || !$0.files.contains(where: { !$0.isReference }) }
        record.emptyFolders.removeAll { done.contains($0.path) }
        record.moves += outcome.moves
    }

    /// Adds the moves of a run that never finished to its record, as `applyOutcome` would have.
    static func applyJournal(_ lines: [UndoJournal.Line], to record: inout ScanRecord) {
        var moves = lines.map { Move(from: $0.from, to: $0.to) }
        let fm = FileManager.default
        // Each move is noted before it is made, so the last one may not have happened.
        if let last = moves.last, fm.fileExists(atPath: last.from), !fm.fileExists(atPath: last.to) { moves.removeLast() }
        let known = Set(record.moves)
        var outcome = ProcessOutcome()
        outcome.moves = moves.filter { !known.contains($0) }
        outcome.done = outcome.moves.map { PlanItem(path: $0.from, size: 0) }
        applyOutcome(outcome, to: &record)
    }

    static func freeName(_ path: String) -> String {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return path }
        let ns = path as NSString
        let ext = ns.pathExtension
        let stem = (ns.lastPathComponent as NSString).deletingPathExtension
        let dir = ns.deletingLastPathComponent
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            let candidate = (dir as NSString).appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate) { return candidate }
            n += 1
        }
    }
}
