import XCTest
@testable import WinnowCore

/// A temporary folder standing in for both the user's files and Application Support.
class TemporaryFolderTestCase: XCTestCase {
    var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("winnow-undo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: ScanRunner.realPath(root.path))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    func p(_ rel: String) -> String { root.appendingPathComponent(rel).path }
    func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: p(rel)) }
    @discardableResult func write(_ rel: String, _ data: Data = Data("x".utf8)) -> String {
        let url = root.appendingPathComponent(rel)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: data)
        return url.path
    }
    func remove(_ rel: String) { try? FileManager.default.removeItem(atPath: p(rel)) }
    /// A folder nothing can be moved out of or into, as a drive that refuses for a while.
    func lock(_ rel: String, _ locked: Bool) {
        try? FileManager.default.setAttributes([.posixPermissions: locked ? 0o555 : 0o755], ofItemAtPath: p(rel))
    }
    var support: URL { root.appendingPathComponent("support") }
    var journal: String { "support/last-search-move.journal" }
}

final class MoveUndoTests: TemporaryFolderTestCase {
    /// Audit 4: what could not be put back stays in the record and can be tried again.
    func testFailedItemsCanBeRetried() throws {
        for f in ["a/1.txt", "b/2.txt", "c/3.txt"] { write(f) }
        write("dest/keep")
        let log = FileSearch.undoLog(in: support)
        let moved = FileSearch.move([p("a/1.txt"), p("b/2.txt"), p("c/3.txt")], to: p("dest"), journal: nil).done
        log.finish(nil, moved)

        write("b/2.txt", Data("in the way".utf8))
        let first = Renamer.undo(moved)
        log.finishUndo(nil, of: moved, left: first.left)
        XCTAssertEqual(first.done.count, 2)
        XCTAssertEqual(first.left, [moved[1]])
        XCTAssertEqual(log.load(), [moved[1]])

        remove("b/2.txt")
        let second = Renamer.undo(log.load())
        XCTAssertEqual(second.done.count, 1)
        XCTAssertTrue(second.left.isEmpty)
        XCTAssertTrue(exists("b/2.txt")); XCTAssertFalse(exists("dest/2.txt"))
        log.finishUndo(nil, of: first.left, left: second.left)
        XCTAssertTrue(log.load().isEmpty)
        XCTAssertFalse(exists("support/last-search-move.json"))
    }

    /// Audit 5: a batch that never got to its end can still be undone after a restart.
    func testInterruptedBatchIsRecovered() throws {
        for i in 1...5 { write("src/\(i).txt") }
        write("dest/keep")
        let log = FileSearch.undoLog(in: support)
        log.save([Renamer.Move(from: "/old/a", to: "/old/b")])
        do {
            let journal = try XCTUnwrap(log.begin())
            _ = FileSearch.move((1...3).map { p("src/\($0).txt") }, to: p("dest"), journal: journal)
            // While the batch runs, the record is still the one before it.
            XCTAssertEqual(log.load(), [Renamer.Move(from: "/old/a", to: "/old/b")])
            // Quit after noting the fourth move, before making it, and with a fifth line cut short.
            journal.will(p("src/4.txt"), p("dest/4.txt"))
            journal.close(keep: true)
        }
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: p(journal)))
        try handle.seekToEnd(); try handle.write(contentsOf: Data("\n{\"from\":\"/tr".utf8)); try handle.close()

        let recovered = FileSearch.undoLog(in: support).load()
        XCTAssertEqual(recovered.map(\.from), (1...4).map { p("src/\($0).txt") })
        let undoing = log.beginUndo(recovered)
        let back = Renamer.undo(recovered, journal: undoing)
        log.finishUndo(undoing, of: recovered, left: back.left)
        XCTAssertEqual(back.done.count, 3, "the fourth never moved and is neither done nor failed")
        XCTAssertTrue(back.failures.isEmpty)
        for i in 1...5 { XCTAssertTrue(exists("src/\(i).txt")) }
        XCTAssertTrue(log.load().isEmpty)
        XCTAssertFalse(exists(journal))
    }

    /// An undo cut short leaves only what is still to be put back.
    func testInterruptedUndoIsRecovered() throws {
        for i in 1...3 { write("src/\(i).txt") }
        write("dest/keep")
        let log = FileSearch.undoLog(in: support)
        let moved = FileSearch.move((1...3).map { p("src/\($0).txt") }, to: p("dest")).done
        log.finish(nil, moved)
        let journal = try XCTUnwrap(log.beginUndo(moved))
        _ = Renamer.undo([moved[2]], journal: journal)
        journal.close(keep: true)
        XCTAssertEqual(log.load(), Array(moved.prefix(2)))
    }

    /// Audit 6: a batch in which nothing moved must not wipe the record of the one before.
    func testBatchThatMovesNothingKeepsTheRecord() throws {
        write("n/【x】a.txt")
        let log = Renamer.undoLog(in: support)
        func run(_ items: [Renamer.Item]) -> Renamer.Outcome {
            let journal = log.begin()
            let outcome = Renamer.apply(items, journal: journal)
            log.finish(journal, outcome.done)
            return outcome
        }
        let good = run(Renamer.plan(roots: [p("n")], text: "【x】"))
        XCTAssertEqual(good.done.count, 1)
        let bad = run([Renamer.Item(path: p("n/gone.txt"), newName: "new.txt")])
        XCTAssertEqual(bad.failures.count, 1)
        XCTAssertEqual(log.load(), good.done)

        let nested = Unnester.undoLog(in: support)
        write("w/A/B/f.txt")
        let batch = Unnester.apply([Unnester.Item(outer: p("w/A"), inner: p("w/A/B"))], trashEmptied: false)
        nested.finish(nil, batch)
        let none = Unnester.apply([Unnester.Item(outer: p("w/Gone"), inner: p("w/Gone/B"))], trashEmptied: false)
        XCTAssertEqual(none.reasons, [.changed])
        XCTAssertTrue(none.isEmpty)
        nested.finish(nil, none)
        XCTAssertEqual(nested.load(), batch)
    }

    /// A batch that crashed is still there after a later one in which nothing moved.
    func testLeftoverJournalSurvivesAnEmptyBatch() throws {
        write("s/a.txt"); write("dest/keep")
        let log = FileSearch.undoLog(in: support)
        let crashed = try XCTUnwrap(log.begin())
        let moved = FileSearch.move([p("s/a.txt")], to: p("dest"), journal: crashed).done
        crashed.close(keep: true)
        log.finish(log.begin(), [])
        XCTAssertEqual(log.load(), moved)
    }

    /// Undoing an older batch while a newer one finishes must not take the newer record away.
    func testNewerBatchIsNotOverwritten() {
        let log = FileSearch.undoLog(in: support)
        let old = [Renamer.Move(from: "/a", to: "/b")], new = [Renamer.Move(from: "/c", to: "/d")]
        log.save(old)
        log.save(new)
        log.finishUndo(nil, of: old, left: [])
        XCTAssertEqual(log.load(), new)
    }

    func testOnlyOneJournalAtATime() throws {
        let log = FileSearch.undoLog(in: support)
        let first = try XCTUnwrap(log.begin())
        XCTAssertNil(log.begin(), "the second batch must not write over the first one's journal")
        first.close(keep: false)
        XCTAssertNotNil(log.begin())
    }

    func testMissingFileOnADisconnectedDriveIsNotTakenAsBack() {
        XCTAssertFalse(Renamer.volumeIsMounted("/Volumes/winnow-no-such-drive/a.txt"))
        XCTAssertTrue(Renamer.volumeIsMounted(p("a.txt")))
        let here = write("a.txt")
        let away = [Renamer.Move(from: here, to: "/Volumes/winnow-no-such-drive/a.txt")]
        XCTAssertEqual(Renamer.undo(away).left, away)
    }

    /// Records written by 0.5.1 and earlier.
    func testOldRecordsStillLoad() throws {
        write("support/last-rename.json", Data(#"[{"from":"/x/old","to":"/x/new"}]"#.utf8))
        write("support/last-search-move.json", Data(#"[{"from":"/x/1","to":"/y/1"}]"#.utf8))
        XCTAssertEqual(Renamer.undoLog(in: support).load(), [Renamer.Move(from: "/x/old", to: "/x/new")])
        XCTAssertEqual(FileSearch.undoLog(in: support).load(), [Renamer.Move(from: "/x/1", to: "/y/1")])

        // The oldest nested folder records had neither `log` nor `reasons`.
        write("out/B/f.txt"); write("trash/A/.DS_Store")
        write("src/keep")
        let old = """
        {"moves":[{"from":"\(p("src/A/B"))","to":"\(p("out/B"))"}],"trashed":[{"from":"\(p("src/A"))","to":"\(p("trash/A"))"}],"failures":[]}
        """
        write("support/last-unnest.json", Data(old.utf8))
        let batch = Unnester.undoLog(in: support).load()
        XCTAssertNil(batch.log)
        let back = Unnester.undo(batch)
        XCTAssertTrue(back.failures.isEmpty, "\(back.failures)")
        XCTAssertEqual(back.done.count, 1)
        XCTAssertTrue(back.left.isEmpty)
        XCTAssertTrue(exists("src/A/B/f.txt"))
    }
}

final class NestedUndoTests: TemporaryFolderTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        Unnester.usesTrash = false
    }

    override func tearDownWithError() throws {
        Unnester.usesTrash = true
        for rel in ["dl", "dl/A"] where exists(rel) { lock(rel, false) }
        try super.tearDownWithError()
    }

    /// Audit 4, with folders to make again and an item that took its folder's own place.
    func testFailedFoldersCanBeRetried() throws {
        write("dl/One/x.mkv"); write("dl/Same/Same/f.txt"); write("dl/Two/y.mkv")
        let log = Unnester.undoLog(in: support)
        let batch = Unnester.apply(Unnester.plan(roots: [p("dl")], maxFiles: 1), trashEmptied: true, rename: true)
        XCTAssertEqual(batch.moves.count, 3)
        log.finish(nil, batch)

        // Someone is using the name the folder One needs back.
        write("dl/One")
        let first = Unnester.undo(batch)
        XCTAssertEqual(first.done.count, 2)
        XCTAssertEqual(first.failures, [p("dl/One.mkv")], "one item, however many steps it took")
        XCTAssertEqual(first.left.undoable, 1)
        XCTAssertTrue(exists("dl/Same/Same/f.txt")); XCTAssertTrue(exists("dl/Two/y.mkv"))
        log.finishUndo(nil, of: batch, left: first.left)
        XCTAssertEqual(log.load(), first.left)

        remove("dl/One")
        let second = Unnester.undo(log.load())
        XCTAssertTrue(second.failures.isEmpty)
        XCTAssertTrue(second.left.isEmpty)
        XCTAssertTrue(exists("dl/One/x.mkv")); XCTAssertFalse(exists("dl/One.mkv"))
    }

    /// When an item that sits in its folder's own place will not move, that folder must wait for it.
    func testStepsWaitForTheOnesTheyDependOn() {
        write("dl/Same/f.txt")
        let hold = p("dl/Same.winnow-1")
        write("dl/Same.winnow-1") // in the way of the first step back
        let steps = [Renamer.Move(from: p("dl/Same/Same"), to: hold), Renamer.Move(from: p("dl/Same"), to: ""),
                     Renamer.Move(from: hold, to: p("dl/Same"))]
        XCTAssertEqual(Unnester.revert(steps), steps, "nothing is skipped as done")
        remove("dl/Same.winnow-1")
        XCTAssertEqual(Unnester.revert(steps), [])
        XCTAssertTrue(exists("dl/Same/Same/f.txt"))
    }

    /// Audit 7: a rollback the drive refuses leaves the item under a temporary name; the record must know where.
    func testRollbackThatFailsIsKeptForUndo() throws {
        write("dl/A/A/f.txt"); write("dl/A/.@__thumb")          // the hidden file keeps the outer folder from going
        let log = Unnester.undoLog(in: support)
        let journal = try XCTUnwrap(log.begin())
        // The drive refuses to put anything back into A once the inner folder is out.
        Unnester.beforeRollback = { [self] in lock("dl/A", true) }
        defer { Unnester.beforeRollback = nil }
        let batch = Unnester.apply([Unnester.Item(outer: p("dl/A"), inner: p("dl/A/A"))], trashEmptied: true, journal: journal)
        log.finish(journal, batch)
        lock("dl/A", false)

        XCTAssertEqual(batch.reasons, [.refused])
        XCTAssertTrue(batch.moves.isEmpty)
        let stranded = try XCTUnwrap(batch.stranded?.first)
        XCTAssertEqual(stranded.from, p("dl/A/A"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stranded.to + "/f.txt"), "the record says where it is")
        XCTAssertEqual(batch.undoable, 1)

        let back = Unnester.undo(log.load())
        XCTAssertEqual(back.done.count, 1)
        XCTAssertTrue(back.left.isEmpty)
        XCTAssertTrue(exists("dl/A/A/f.txt"))
    }

    /// Audit 5: stopped at any point, the journal alone is enough to put everything back.
    func testInterruptedAtAnyPointIsRecovered() throws {
        func tree() -> [String] { (FileManager.default.enumerator(atPath: p("dl"))?.allObjects as? [String] ?? []).sorted() }
        write("dl/Same/Same/f.txt"); write("dl/Show/e1.mkv"); write("dl/Show/e2.mkv")
        let before = tree()
        let log = Unnester.undoLog(in: support)
        let items = Unnester.plan(roots: [p("dl")], maxFiles: 2)
        let journal = try XCTUnwrap(log.begin())
        let whole = Unnester.apply(items, trashEmptied: true, rename: true, journal: journal)
        journal.close(keep: true)
        let file = p("support/last-unnest.journal")
        let lines = try String(contentsOfFile: file, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertGreaterThan(lines.count, 5)
        XCTAssertEqual(log.load().moves, whole.moves)
        XCTAssertEqual(log.load().trashed, whole.trashed)
        XCTAssertTrue(Unnester.undo(log.load()).left.isEmpty)
        XCTAssertEqual(tree(), before)

        // Replay the moves up to each line, both with that line's move made and not made.
        struct Step: Decodable { let from: String, to: String }
        let steps = try lines.map { try JSONDecoder().decode(Step.self, from: Data($0.utf8)) }
        for n in 1...steps.count {
            for made in [n - 1, n] {
                for step in steps.prefix(made) {
                    if step.to.isEmpty { XCTAssertEqual(rmdir(step.from), 0) } else {
                        try FileManager.default.moveItem(atPath: step.from, toPath: step.to)
                    }
                }
                try lines.prefix(n).joined(separator: "\n").write(toFile: file, atomically: true, encoding: .utf8)
                let back = Unnester.undo(log.load())
                XCTAssertTrue(back.left.isEmpty, "stopped at \(n), \(made) made: \(back.failures)")
                XCTAssertEqual(tree(), before, "stopped at \(n), \(made) made")
            }
        }
    }
}

final class StoreTests: TemporaryFolderTestCase {
    private var oldStore: String?

    override func setUpWithError() throws {
        try super.setUpWithError()
        oldStore = ProcessInfo.processInfo.environment["WINNOW_STORE"]
        setenv("WINNOW_STORE", p("support/scans"), 1)
        XCTAssertEqual(Store.directory.path, p("support/scans"))
    }

    override func tearDownWithError() throws {
        if let oldStore { setenv("WINNOW_STORE", oldStore, 1) } else { unsetenv("WINNOW_STORE") }
        try super.tearDownWithError()
    }

    func record(copies: Int = 3) throws -> ScanRecord {
        let blob = Data(repeating: 5, count: 4000)
        var files: [FileEntry] = []
        for i in 0..<copies {
            let path = write("data/\(i)/x.bin", blob)
            let modified = try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as! Date
            files.append(FileEntry(path: path, size: 4000, modified: Int64(modified.timeIntervalSince1970), mark: i == 0 ? .keep : .delete))
        }
        return ScanRecord(config: ScanConfig(locations: [Location(path: p("data"))]), groups: [DupGroup(id: 0, size: 4000, files: files)])
    }

    /// Audit 5: staged, then quit before the record was saved. The next launch knows where the files are.
    func testStagedMovesSurviveACrash() throws {
        let record = try record()
        Store.save(record)
        let report = Processor.check(record)
        let journal = try XCTUnwrap(Store.beginMoves(record.id))
        let outcome = Processor.execute(.stage, items: report.items, kept: report.kept, home: p("home"), journal: journal)
        XCTAssertEqual(outcome.moves.count, 2)
        journal.close(keep: true)

        XCTAssertEqual(Store.loadSummaries().rest, [record.id], "a leftover journal asks for a full read")
        let summary = try XCTUnwrap(Store.summarize(record.id))
        XCTAssertEqual(summary.groups, 0)
        let stored = try XCTUnwrap(Store.load(record.id))
        XCTAssertEqual(stored.moves, outcome.moves)
        XCTAssertFalse(exists("support/scans/\(record.id.uuidString).journal"))
        XCTAssertTrue(Store.loadSummaries().rest.isEmpty)
        XCTAssertEqual(Processor.restore(stored.moves).restored.count, 2)
        XCTAssertTrue(exists("data/1/x.bin")); XCTAssertTrue(exists("data/2/x.bin"))

        // A restore cut short before the record was saved can be finished.
        let again = Processor.restore(stored.moves)
        XCTAssertTrue(again.failures.isEmpty)
        XCTAssertEqual(Set(again.restored), Set(stored.moves))
    }

    /// The last line may stand for a move that never happened, and the record may have the rest already.
    func testJournalAddsOnlyWhatHappened() throws {
        var record = try record()
        let files = record.groups[0].files.map(\.path)
        let known = Move(from: files[1], to: p("staged/1"))
        write("staged/1"); remove("data/1/x.bin")
        record.moves = [known]
        Processor.applyJournal([UndoJournal.Line(from: known.from, to: known.to), UndoJournal.Line(from: files[2], to: p("staged/2"))], to: &record)
        XCTAssertEqual(record.moves, [known])
        XCTAssertTrue(record.groups[0].files.contains { $0.path == files[2] })
    }

    /// Audit 12: History needs only the summaries, and records from before them get one.
    func testSummaries() throws {
        var record = try record()
        record.skipped = [SkippedItem(path: "/x", reason: "no")]
        record.skippedTotal = 9_000
        Store.save(record)
        var found = Store.loadSummaries()
        XCTAssertEqual(found.ready, [ScanSummary(record)])
        XCTAssertEqual(found.ready[0].skipped, 9_000)
        XCTAssertEqual(found.ready[0].reclaimable, 8_000)

        // Saved by 0.5.1: no summary, no skippedTotal, no usedCache.
        remove("support/scans/\(record.id.uuidString).summary")
        var json = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: p("support/scans/\(record.id.uuidString).json")))) as! [String: Any]
        json["skippedTotal"] = nil; json["usedCache"] = nil
        try JSONSerialization.data(withJSONObject: json).write(to: URL(fileURLWithPath: p("support/scans/\(record.id.uuidString).json")))
        found = Store.loadSummaries()
        XCTAssertTrue(found.ready.isEmpty); XCTAssertEqual(found.rest, [record.id])
        XCTAssertEqual(Store.summarize(record.id)?.skipped, 1)
        XCTAssertEqual(Store.loadSummaries().ready.count, 1)

        // The older version changes the record later: its summary is out of date and is made again.
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: p("support/scans/\(record.id.uuidString).json"))
        XCTAssertEqual(Store.loadSummaries().rest, [record.id])

        Store.deleteAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: p("support/scans")), [])
    }

    func testLaterSavesWin() throws {
        var record = try record()
        for i in 0..<50 {
            record.moves = [Move(from: "/\(i)", to: "/t")]
            Store.saveLater(record)
        }
        XCTAssertEqual(Store.load(record.id)?.moves.first?.from, "/49")
    }

    /// Audit 8: same size and date, other content, as after a cached fingerprint went stale.
    func testDeletingComparesContentWhenFingerprintsMayBeOld() throws {
        var record = try record()
        let changed = record.groups[0].files[1], same = record.groups[0].files[2]
        var blob = Data(repeating: 5, count: 4000)
        blob[2000] = 6
        try blob.write(to: URL(fileURLWithPath: changed.path))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: TimeInterval(changed.modified))], ofItemAtPath: changed.path)

        let report = Processor.check(record)
        XCTAssertEqual(report.items.count, 2, "size and date alone show nothing")
        XCTAssertTrue(report.comparesBeforeDeleting)
        let outcome = Processor.execute(.delete, items: report.items, kept: report.kept, comparing: report.comparesBeforeDeleting)
        XCTAssertEqual(outcome.done.map(\.path), [same.path])
        XCTAssertEqual(outcome.failures.map(\.path), [changed.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: changed.path))

        record.usedCache = false
        XCTAssertFalse(Processor.check(record).comparesBeforeDeleting, "every file was read in this scan")
    }

    func testStoppingLeavesTheRest() throws {
        let record = try record(copies: 5)
        let report = Processor.check(record)
        var seen = 0
        let outcome = Processor.execute(.delete, items: report.items, kept: report.kept, comparing: true,
                                        isCancelled: { seen >= 2 }, progress: { seen = $0 })
        XCTAssertTrue(outcome.stopped)
        XCTAssertEqual(outcome.done.count, 2)
        XCTAssertTrue(outcome.failures.isEmpty)
        XCTAssertTrue(exists("data/3/x.bin")); XCTAssertTrue(exists("data/4/x.bin"))
    }

    func testSameContentReadsToTheEnd() {
        var blob = Data(repeating: 1, count: (9 << 20) + 5)
        let a = write("big/a", blob), b = write("big/b", blob)
        XCTAssertTrue(Processor.sameContent(a, b))
        blob[blob.count - 1] = 2
        XCTAssertFalse(Processor.sameContent(a, write("big/c", blob)))
        XCTAssertFalse(Processor.sameContent(a, p("big/none")))
    }
}

final class WalkTests: TemporaryFolderTestCase {
    /// Audit 2, second half: other volumes below a location are left out unless they are locations themselves.
    func testQuickScanStaysOffOtherVolumes() {
        let blob = Data(count: 20_000)
        for f in ["a/clip.mp4", "b/clip.mp4", "mnt/clip.mp4", "mnt/deep/clip.mp4"] { write(f, blob) }
        func paths(_ locations: [String]) -> Set<String> {
            let config = ScanConfig(locations: locations.map { Location(path: p($0)) }, tools: [.duplicates], method: .sizeName)
            return Set(QuickScan.duplicates(config, mounts: [p("mnt")]).groups.flatMap(\.files).map { String($0.path.dropFirst(root.path.count + 1)) })
        }
        XCTAssertEqual(paths([""]), ["a/clip.mp4", "b/clip.mp4"])
        XCTAssertEqual(paths(["mnt"]), ["mnt/clip.mp4", "mnt/deep/clip.mp4"], "a chosen volume is scanned as usual")
        XCTAssertEqual(paths(["", "mnt"]).count, 4, "and so it is beside the location above it")
        XCTAssertEqual(paths(["mnt/deep", "a"]), ["mnt/deep/clip.mp4", "a/clip.mp4"], "a folder inside a volume, too")
    }

    /// Audit 9: a drive that goes away halfway through a folder.
    func testCutShortListingCountsAsUnreadable() {
        for i in 0..<2_000 { write("d/【x】 a rather long file name number \(i).txt") }
        let real = FastWalk.bulk
        defer { FastWalk.bulk = real }
        let lock = NSLock()
        nonisolated(unsafe) var calls = 0
        FastWalk.bulk = { fd, request, buf, size in
            let n = lock.withLock { () -> Int in calls += 1; return calls }
            if n == 1 { return real(fd, request, buf, size) }
            errno = EIO
            return -1
        }
        func missed(_ body: (@escaping @Sendable (String) -> Void) -> Int) -> [String] {
            calls = 0
            nonisolated(unsafe) var out: [String] = []
            XCTAssertEqual(body { dir in lock.withLock { out.append(dir) } }, 0, "a partial list must not pass for a result")
            return out
        }
        let d = p("d")
        XCTAssertEqual(missed { FileSearch.index(roots: [d], unreadable: $0).count }, [d])
        XCTAssertEqual(missed { Renamer.plan(roots: [d], texts: ["【x】"], unreadable: $0).count }, [d])
        XCTAssertEqual(missed { Unnester.plan(roots: [d], maxFiles: 9, unreadable: $0).count }, [d])
        calls = 0
        let quick = QuickScan.duplicates(ScanConfig(locations: [Location(path: d)], method: .sizeName))
        XCTAssertEqual(quick.skipped.map(\.path), [d])
        calls = 0
        XCTAssertEqual(DiskUsage.scan([d])?.unreadable, [d])
    }

    /// Audit 11.
    func testOnlyTheNewestRequestCounts() {
        var turns = Turns()
        let old = turns.next()
        XCTAssertTrue(turns.isLatest(old))
        let new = turns.next()
        XCTAssertFalse(turns.isLatest(old))
        XCTAssertTrue(turns.isLatest(new))
    }

    /// Audit 12: groups are cut out of the file one by one, so names must not be mistaken for its structure.
    func testResultsWithBracketsInNames() throws {
        let names = [#"a]}[{.txt"#, #"quote".txt"#, #"back\"#, "中文 [1].txt"]
        let config = ScanConfig(locations: [Location(path: "/v")])
        func group(_ name: String) -> [[String: Any]] {
            ["x", "y"].map { ["path": "/v/\($0)/\(name)", "size": 7, "modified_date": 3, "hash": "00"] }
        }
        for options in [JSONSerialization.WritingOptions.prettyPrinted, []] {
            let bySize = try JSONSerialization.data(withJSONObject: ["7": names.map(group), "8": []], options: options)
            let plain = try JSONSerialization.data(withJSONObject: names.map(group), options: options)
            for data in [bySize, plain] {
                let groups = try ResultParser.duplicates(data, config: config)
                XCTAssertEqual(groups.map { $0.files.map(\.path) }, names.map { ["/v/x/\($0)", "/v/y/\($0)"] })
                XCTAssertEqual(groups[0].files[0].size, 7); XCTAssertEqual(groups[0].files[0].modified, 3)
                XCTAssertThrowsError(try ResultParser.duplicates(data.dropLast(20), config: config), "a file cut short is an error")
            }
        }
        XCTAssertTrue(try ResultParser.duplicates(Data("{}".utf8), config: config).isEmpty)
    }

    /// Audit 13.
    func testWarningsAreCapped() {
        var parser = ProgressParser()
        parser.feed("-----WARNINGS-----\n")
        for i in 0..<(ProgressParser.skippedLimit + 250) { parser.feed("Cannot open dir /x/\(i), reason no\n") }
        XCTAssertEqual(parser.skipped.count, ProgressParser.skippedLimit)
        XCTAssertEqual(parser.skippedMore, 250)
    }

    /// Audit 13: Stop pressed after the scan was set up but before the engine runs.
    func testStopJustBeforeTheEngineStarts() async throws {
        try XCTSkipIf(ScanRunner.locateCLI() == nil, "czkawka_cli not installed")
        write("d/a.bin", Data(count: 20_000)); write("d/b.bin", Data(count: 20_000))
        let runner = ScanRunner()
        nonisolated(unsafe) var progressed = false
        runner.beforeLaunch = { runner.cancel() }
        do {
            _ = try await runner.run(ScanConfig(locations: [Location(path: p("d"))])) { _ in progressed = true }
            XCTFail("the scan ran although it was stopped")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertFalse(progressed, "the engine never started")
    }
}
