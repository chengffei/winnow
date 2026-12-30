import Foundation

/// Finds folders that only wrap one folder or a few files, and moves what is inside out.
public enum Unnester {
    public struct Item: Identifiable, Equatable, Sendable {
        public var id: String { outer }
        /// The folder that only wraps something.
        public let outer: String
        /// What it holds: one folder, or one or more files.
        public let inners: [String]
        public let holdsFolder: Bool
        /// Files much smaller than the largest one and not named after it: links, notes, promo pictures.
        public let extras: Set<String>
        /// Files that go with a main file, such as its subtitles: each one's path and its main file's path.
        public let companions: [String: String]
        public var include = true

        public var inner: String { inners[0] }
        public var innerName: String { (inner as NSString).lastPathComponent }

        public init(outer: String, inner: String) {
            self.outer = outer
            self.inners = [inner]
            self.holdsFolder = true
            self.extras = []
            self.companions = [:]
        }

        /// `sizes` go with `files`; without them every file counts as a main file.
        public init(outer: String, files: [String], sizes: [UInt64]? = nil) {
            self.outer = outer
            self.inners = files
            self.holdsFolder = false
            let roles = sizes.map { Unnester.classify(zip(files, $0).map { ($0, $1) }) }
            self.extras = roles?.extras ?? []
            self.companions = roles?.companions ?? [:]
        }
    }

    public enum Reason: String, Codable, Sendable {
        /// The folder no longer holds what the preview showed.
        case changed
        /// A name is already used where the items would go.
        case nameTaken
        /// The drive would not move something, for instance a file that is open.
        case refused
    }

    /// Tests turn this off to act like a drive without a Trash, as most network drives are.
    nonisolated(unsafe) static var usesTrash = true
    /// Tests use this to make the drive refuse a rollback.
    nonisolated(unsafe) static var beforeRollback: (() -> Void)?

    public struct Batch: Codable, Equatable, Sendable {
        public var moves: [Renamer.Move] = []
        /// Emptied outer folders: where they were, and where they are in the Trash, or "" when deleted for want of one.
        public var trashed: [Renamer.Move] = []
        public var failures: [String] = []
        /// Why each of `failures` was skipped, in the same order. Absent in older records.
        public var reasons: [Reason]?
        /// Small extras moved to a staging folder: where they were and where they are. Absent in older records.
        public var aside: [Renamer.Move]?
        /// Every move on disk in the order it happened; Undo replays it backwards. Absent in older records.
        public var log: [Renamer.Move]?
        /// Items of a skipped folder that could not be put back either: where they were and where they
        /// are now, possibly under a temporary name. Undo tries again. Absent in older records.
        public var stranded: [Renamer.Move]?

        public var isEmpty: Bool { undoable == 0 && trashed.isEmpty && (aside ?? []).isEmpty && (log ?? []).isEmpty }
        /// How many items Undo would put back, not counting small extras.
        public var undoable: Int { moves.count + (stranded?.count ?? 0) }

        public init() {}
    }

    /// Visible entries of a folder; hidden files such as .DS_Store do not count.
    static func visible(_ path: String) -> [String]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        return names.filter { !$0.hasPrefix(".") }
    }

    /// Folders under `roots` (the roots themselves excluded) whose only visible entry is a folder,
    /// or that hold nothing but files, `maxFiles` at most.
    /// In a chain A/B/C only A is listed: moving B out brings C along.
    public static func plan(roots: [String], maxFiles: Int = 0, unreadable: (@Sendable (String) -> Void)? = nil) -> [Item] {
        let rootSet = Set(roots)
        let found = FastWalk.walk(roots, list: FastWalk.details, unreadable: unreadable) { dir, entries -> (found: [Item], descend: [String]) in
            if !rootSet.contains(dir) {
                if entries.count == 1, entries[0].isFolder {
                    return ([Item(outer: dir, inner: dir + "/" + entries[0].name)], [])
                }
                if !entries.isEmpty, entries.count <= maxFiles, !entries.contains(where: \.isFolder) {
                    let files = entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    return ([Item(outer: dir, files: files.map { dir + "/" + $0.name }, sizes: files.map(\.size))], [])
                }
            }
            return ([], entries.filter(\.isFolder).map { dir + "/" + $0.name })
        }
        return found.sorted { $0.outer.localizedStandardCompare($1.outer) == .orderedAscending }
    }

    /// Sorts a folder's files into main files, their companions and small extras.
    /// A main file is at least a tenth the size of the largest. A smaller file named like a main file
    /// up to a dot ("Movie.chs.srt" beside "Movie.mkv") is its companion. The rest are extras.
    static func classify(_ files: [(path: String, size: UInt64)]) -> (extras: Set<String>, companions: [String: String]) {
        guard files.count > 1, let largest = files.map(\.size).max(), largest > 0 else { return ([], [:]) }
        func name(_ path: String) -> String { (path as NSString).lastPathComponent }
        let mains = files.filter { $0.size >= largest / 10 }
        let stems = mains.compactMap { main -> (stem: String, path: String)? in
            let stem = (name(main.path) as NSString).deletingPathExtension
            return stem.isEmpty || stem == name(main.path) ? nil : (stem.lowercased() + ".", main.path)
        }.sorted { $0.stem.count > $1.stem.count }
        var extras = Set<String>()
        var companions: [String: String] = [:]
        for file in files where file.size < largest / 10 {
            if let main = stems.first(where: { name(file.path).lowercased().hasPrefix($0.stem) }) {
                companions[file.path] = main.path
            } else {
                extras.insert(file.path)
            }
        }
        return (extras, companions)
    }

    /// What moves out of the folder and under which name. With `setAside` the small extras are left out.
    /// With `rename` the items take the outer folder's name and keep their own extension; several main
    /// files are numbered ("Name 1.mkv", "Name 2.mkv") and a companion follows its main file ("Name 1.chs.srt").
    public static func moves(for item: Item, rename: Bool, setAside: Bool = false) -> [(from: String, name: String)] {
        let moved = setAside ? item.inners.filter { !item.extras.contains($0) } : item.inners
        func own(_ path: String) -> String { (path as NSString).lastPathComponent }
        guard rename else { return moved.map { ($0, own($0)) } }
        let base = (item.outer as NSString).lastPathComponent
        if item.holdsFolder { return moved.map { ($0, base) } }
        // Main files are numbered first, then any extras that come along.
        let numbered = moved.filter { item.companions[$0] == nil && !item.extras.contains($0) } + moved.filter(item.extras.contains)
        var label: [String: String] = [:]
        for (i, path) in numbered.enumerated() { label[path] = numbered.count > 1 ? "\(base) \(i + 1)" : base }
        return moved.map { path in
            if let main = item.companions[path], let mainLabel = label[main] {
                let stem = (own(main) as NSString).deletingPathExtension
                return (path, mainLabel + String(own(path).dropFirst(stem.count)))
            }
            return (path, (label[path] ?? base) + fileExtension(own(path)))
        }
    }

    /// The names the moved items end up with.
    public static func names(for item: Item, rename: Bool, setAside: Bool = false) -> [String] {
        moves(for: item, rename: rename, setAside: setAside).map(\.name)
    }

    /// ".mkv", ".tar.gz", or nothing.
    static func fileExtension(_ name: String) -> String {
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty, !ext.contains(" "), ext.count < name.count - 1 else { return "" }
        let stem = (name as NSString).deletingPathExtension
        return (stem.lowercased().hasSuffix(".tar") && stem.count > 4 ? ".tar" : "") + "." + ext
    }

    /// Moves what each included folder holds into `destination`, or next to that folder when it is nil,
    /// then gets rid of the folder if it is left empty: to the Trash, or deleted on a drive that has none.
    /// Folders that changed since the preview, or whose names are taken in the destination, are skipped whole.
    /// With `setAside` each folder's small extras go to a dated staging folder at the top of their drive.
    public static func apply(_ items: [Item], to destination: String? = nil, trashEmptied: Bool, rename: Bool = false,
                             setAside: Bool = false, date: Date = Date(), home: String = NSHomeDirectory(),
                             journal: UndoJournal? = nil) -> Batch {
        var batch = Batch()
        var aside: [Renamer.Move] = []
        var log: [Renamer.Move] = []
        var reasons: [Reason] = []
        var stranded: [Renamer.Move] = []
        let fm = FileManager.default
        for item in items where item.include {
            func skip(_ reason: Reason) {
                batch.failures.append(item.inner)
                reasons.append(reason)
            }
            let dest = destination ?? (item.outer as NSString).deletingLastPathComponent
            let moved = moves(for: item, rename: rename, setAside: setAside)
            let targets = moved.map { (dest as NSString).appendingPathComponent($0.name) }
            let extras = setAside ? item.inners.filter(item.extras.contains) : []
            // A lone item may take the outer folder's own name and place, once that folder is gone.
            let swap = targets.count == 1 && targets[0].compare(item.outer, options: .caseInsensitive) == .orderedSame
            guard let now = visible(item.outer),
                  now.sorted() == item.inners.map({ ($0 as NSString).lastPathComponent }).sorted() else {
                skip(.changed); continue
            }
            guard !item.inners.contains(where: { Paths.contains($0, dest) }),
                  Set(targets.map { $0.lowercased() }).count == targets.count,
                  swap ? trashEmptied : !targets.contains(where: { fm.fileExists(atPath: $0) }) else {
                skip(.nameTaken); continue
            }
            var steps: [Renamer.Move] = []
            var gone: String?
            // A network drive can refuse a move for a moment while something still has the file open.
            func step(_ from: String, _ to: String) -> Bool {
                journal?.will(from, to)
                if (try? fm.moveItem(atPath: from, toPath: to)) == nil {
                    usleep(400_000)
                    guard (try? fm.moveItem(atPath: from, toPath: to)) != nil else {
                        journal?.undone(from, to)
                        return false
                    }
                }
                steps.append(Renamer.Move(from: from, to: to))
                return true
            }
            func removeOuter() -> Bool {
                // Where it lands in the Trash is known only afterwards; until then the journal says it was
                // deleted, which Undo answers by making it again.
                journal?.will(item.outer, "", folder: true)
                var result: NSURL?
                if usesTrash, (try? fm.trashItem(at: URL(fileURLWithPath: item.outer), resultingItemURL: &result)) != nil, let result {
                    gone = (result as URL).path
                    journal?.moved(item.outer, notTo: "", but: (result as URL).path, folder: true)
                    steps.append(Renamer.Move(from: item.outer, to: (result as URL).path))
                    return true
                }
                // No Trash here. A folder holding nothing but Finder's own leftovers is deleted; Undo makes it again.
                guard let left = try? fm.contentsOfDirectory(atPath: item.outer),
                      left.allSatisfy({ $0 == ".DS_Store" || $0.hasPrefix("._") }) else {
                    journal?.undone(item.outer, "")
                    return false
                }
                for name in left { try? fm.removeItem(atPath: item.outer + "/" + name) }
                guard rmdir(item.outer) == 0 else {
                    journal?.undone(item.outer, "")
                    return false
                }
                gone = ""
                steps.append(Renamer.Move(from: item.outer, to: ""))
                return true
            }
            var ok = true
            let hold = item.outer + ".winnow-" + UUID().uuidString.prefix(8)
            if swap {
                ok = step(moved[0].from, hold)
            } else {
                for (from, to) in zip(moved.map(\.from), targets) where ok { ok = step(from, to) }
            }
            var staged: [Renamer.Move] = []
            for path in extras where ok {
                let target = Processor.freeName(Processor.stagingTarget(for: path, date: date, home: home).target)
                try? fm.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                ok = step(path, target)
                if ok { staged.append(Renamer.Move(from: path, to: target)) }
            }
            if swap {
                ok = ok && removeOuter() && step(hold, targets[0])
            } else if ok, trashEmptied, visible(item.outer)?.isEmpty == true {
                _ = removeOuter()
            }
            guard ok else {
                // What the drive will not take back stays in the record, so it is never lost track of.
                beforeRollback?()
                let left = revert(steps, journal: journal)
                log += left
                stranded += left.filter { item.inners.contains($0.from) }
                batch.trashed += left.filter { $0.from == item.outer }
                skip(.refused); continue
            }
            batch.moves += zip(moved.map(\.from), targets).map { Renamer.Move(from: $0, to: $1) }
            aside += staged
            if let gone { batch.trashed.append(Renamer.Move(from: item.outer, to: gone)) }
            log += steps
        }
        batch.log = log
        batch.aside = aside
        batch.reasons = reasons
        batch.stranded = stranded
        return batch
    }

    /// Takes steps back, last first, and returns those that could not be, in their original order.
    /// A step with nowhere to come back from is a deleted empty folder, made again.
    /// A step that shares a path with a later one still in place waits for it: the folder a file came
    /// from has to return first, and a folder's own place may still be taken by what was inside.
    static func revert(_ steps: [Renamer.Move], journal: UndoJournal? = nil) -> [Renamer.Move] {
        var left: [Renamer.Move] = []
        var stuck = Set<String>(), above = Set<String>()
        func paths(_ step: Renamer.Move) -> [String] { [step.from, step.to].filter { !$0.isEmpty }.map { $0.lowercased() } }
        func parents(_ path: String) -> [String] {
            var out: [String] = []
            var at = path
            while at.count > 1 {
                at = (at as NSString).deletingLastPathComponent
                out.append(at)
            }
            return out
        }
        for step in steps.reversed() {
            let own = paths(step)
            let waits = own.contains { stuck.contains($0) || above.contains($0) || parents($0).contains(where: stuck.contains) }
            if !waits, putBack(step) {
                journal?.undone(step.from, step.to)
            } else {
                left.append(step)
                stuck.formUnion(own)
                for path in own { above.formUnion(parents(path)) }
            }
        }
        return left.reversed()
    }

    private static func putBack(_ step: Renamer.Move) -> Bool {
        let fm = FileManager.default
        if step.to.isEmpty {
            var isFolder: ObjCBool = false
            if fm.fileExists(atPath: step.from, isDirectory: &isFolder) { return isFolder.boolValue }
            return (try? fm.createDirectory(atPath: step.from, withIntermediateDirectories: false)) != nil
        }
        if Renamer.undo([step]).left.isEmpty { return true }
        // The same short wait as when moving: a network drive can refuse for a moment.
        guard fm.fileExists(atPath: step.to), !fm.fileExists(atPath: step.from) else { return false }
        usleep(400_000)
        return Renamer.undo([step]).left.isEmpty
    }

    public struct Undone: Equatable, Sendable {
        public var done: [Renamer.Move] = []
        public var failures: [String] = []
        /// What is still to be put back; empty when everything is.
        public var left = Batch()
    }

    /// Replays the batch backwards: outer folders come back and their contents go home.
    public static func undo(_ batch: Batch, journal: UndoJournal? = nil) -> Undone {
        var outcome = Undone()
        let steps = revert(allSteps(batch), journal: journal)
        // An item is home once its first step, the one that took it from its place, has been taken back.
        let out = Set(steps.map(\.from))
        func still(_ moves: [Renamer.Move]) -> [Renamer.Move] { moves.filter { out.contains($0.from) } }
        outcome.done = (batch.moves + (batch.stranded ?? [])).filter { !out.contains($0.from) }
            .map { Renamer.Move(from: $0.to, to: $0.from) }
        guard !steps.isEmpty else { return outcome }
        outcome.left.log = steps
        outcome.left.moves = still(batch.moves)
        outcome.left.trashed = still(batch.trashed)
        outcome.left.aside = still(batch.aside ?? [])
        outcome.left.stranded = still(batch.stranded ?? [])
        let contents = outcome.left.moves + (outcome.left.aside ?? []) + (outcome.left.stranded ?? [])
        outcome.failures = contents.isEmpty ? outcome.left.trashed.map(\.from) : contents.map(\.to)
        return outcome
    }

    /// Records from before `log` existed had their emptied folders trashed after all the moves.
    private static func allSteps(_ batch: Batch) -> [Renamer.Move] { batch.log ?? batch.moves + batch.trashed }

    // MARK: Last batch on disk

    public static func undoLog(in folder: URL = Store.supportFolder) -> UndoLog<Batch> {
        UndoLog(file: folder.appendingPathComponent("last-unnest.json"))
    }

    static func lines(_ batch: Batch) -> [UndoJournal.Line] {
        let folders = Set(batch.trashed.map(\.from))
        return allSteps(batch).map { UndoJournal.Line(from: $0.from, to: $0.to, folder: folders.contains($0.from) ? true : nil) }
    }

    /// The batch a journal stands for. Extras set aside count as ordinary moves in it.
    static func recover(_ lines: [UndoJournal.Line]) -> Batch {
        var batch = Batch()
        batch.log = lines.map { Renamer.Move(from: $0.from, to: $0.to) }
        var at: [String: Int] = [:]
        for line in lines {
            if line.folder == true {
                batch.trashed.append(Renamer.Move(from: line.from, to: line.to))
            } else if let i = at.removeValue(forKey: line.from) {
                // The second half of a move by way of a temporary name.
                batch.moves[i] = Renamer.Move(from: batch.moves[i].from, to: line.to)
                at[line.to] = i
            } else {
                at[line.to] = batch.moves.count
                batch.moves.append(Renamer.Move(from: line.from, to: line.to))
            }
        }
        return batch
    }
}
