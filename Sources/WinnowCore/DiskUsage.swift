import Darwin
import Foundation

/// Measures how much disk space each folder takes, for the Space Used page.
/// Sizes are what the files occupy on disk (allocated size), hidden files included,
/// and the walk does not cross into other mounted volumes.
public enum DiskUsage {
    /// A folder, a file, or the leftover small files of one folder gathered into one item.
    public final class Node: Identifiable, @unchecked Sendable {
        public let name: String
        /// Set only on the nodes a scan starts from; the rest work out their path from their parent,
        /// which saves a full path string per file on a disk with millions of them.
        private let storedPath: String?
        public let isFolder: Bool
        /// Set on the item standing for a folder's smaller files; `files` says how many.
        public let isOther: Bool
        public internal(set) var size: UInt64
        /// Files inside, counted all the way down.
        public internal(set) var files: Int
        /// Largest first.
        public internal(set) var children: [Node]
        public internal(set) weak var parent: Node?

        public init(name: String, path: String?, isFolder: Bool, isOther: Bool = false,
                    size: UInt64 = 0, files: Int = 1, children: [Node] = []) {
            self.name = name
            self.storedPath = path
            self.isFolder = isFolder
            self.isOther = isOther
            self.children = children.sorted { $0.size > $1.size }
            if isFolder {
                self.size = children.reduce(0) { $0 + $1.size }
                self.files = children.reduce(0) { $0 + $1.files }
            } else {
                self.size = size
                self.files = files
            }
            for child in children { child.parent = self }
        }

        public var path: String {
            if let storedPath { return storedPath }
            guard let parent else { return name }
            let up = parent.path
            if isOther { return up }
            return up == "/" ? "/" + name : up + "/" + name
        }

        /// From the outermost node down to this one.
        public var lineage: [Node] {
            var out: [Node] = [self]
            while let up = out.last?.parent { out.append(up) }
            return out.reversed()
        }
    }

    /// Shared between the walk and the page: counts so far, and a flag to stop.
    public final class Progress: @unchecked Sendable {
        private let lock = NSLock()
        private var _folders = 0, _bytes: UInt64 = 0, _cancelled = false
        private var _unreadable: [String] = []

        public init() {}
        public var folders: Int { lock.withLock { _folders } }
        public var bytes: UInt64 { lock.withLock { _bytes } }
        public var cancelled: Bool { lock.withLock { _cancelled } }
        public func cancel() { lock.withLock { _cancelled = true } }
        func add(bytes: UInt64) { lock.withLock { _folders += 1; _bytes += bytes } }
        func failed(_ dir: String) { lock.withLock { _unreadable.append(dir) } }
        var unreadable: [String] { lock.withLock { _unreadable } }
    }

    public struct Result: Sendable {
        public let root: Node
        /// Folders that could not be listed, usually for lack of permission.
        public let unreadable: [String]

        public init(root: Node, unreadable: [String]) {
            self.root = root
            self.unreadable = unreadable
        }
    }

    /// A folder keeps this many of its largest files as their own items; the rest become one item.
    public static let filesKept = 100

    /// Walks `roots` and returns their tree; nil when cancelled. With several roots,
    /// the tree's top is an unnamed node holding one per root.
    public static func scan(_ roots: [String], progress: Progress = Progress()) -> Result? {
        let roots = roots.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
        // Other volumes mounted below a root (on / that includes /System/Volumes/Data) are left out.
        let mounts = mountPoints().subtracting(roots)

        // Only a folder's largest files are kept by name, already during the walk:
        // the rest is a count and a size, so millions of small files do not stay in memory.
        struct Folder: Sendable {
            let path: String
            let files: [(String, UInt64)]
            let restCount: Int
            let restSize: UInt64
            let folders: [String]
        }
        var found: [Folder] = FastWalk.walk(roots, list: { list($0) }, skipping: [], unreadable: { progress.failed($0) }) { dir, entries in
            if progress.cancelled { return ([], []) }
            var files: [(String, UInt64)] = [], folders: [String] = []
            for e in entries {
                if e.isFolder {
                    let path = dir == "/" ? "/" + e.name : dir + "/" + e.name
                    if !mounts.contains(path) { folders.append(path) }
                } else {
                    files.append((e.name, e.size))
                }
            }
            progress.add(bytes: files.reduce(0) { $0 + $1.1 })
            var restCount = 0, restSize: UInt64 = 0
            if files.count > filesKept {
                files.sort { $0.1 > $1.1 }
                for f in files[filesKept...] { restCount += 1; restSize += f.1 }
                files.removeSubrange(filesKept...)
            }
            return ([Folder(path: dir, files: files, restCount: restCount, restSize: restSize, folders: folders)], folders)
        }
        if progress.cancelled { return nil }

        var byPath = Dictionary(found.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        found = []
        // Each folder's record is dropped once its node is made, so the two do not peak together.
        func build(_ path: String) -> Node {
            let folder = byPath.removeValue(forKey: path)
            var children = folder?.folders.map(build) ?? []
            children += (folder?.files ?? []).map { Node(name: $0.0, path: nil, isFolder: false, size: $0.1) }
            if let folder, folder.restCount > 0 {
                children.append(Node(name: "", path: nil, isFolder: false, isOther: true,
                                     size: folder.restSize, files: folder.restCount))
            }
            return Node(name: Paths.displayName(path), path: roots.contains(path) ? path : nil, isFolder: true, children: children)
        }
        let tops = roots.map(build)
        let root = tops.count == 1 ? tops[0] : Node(name: "", path: "", isFolder: true, children: tops)
        return Result(root: root, unreadable: progress.unreadable.sorted())
    }

    /// Every mount point, hidden system volumes and network shares included. MNT_NOWAIT reads the kernel's
    /// list without asking any file system, so an unreachable NAS does not hold this up.
    public static func mountPoints() -> Set<String> {
        var list: UnsafeMutablePointer<statfs>?
        let n = getmntinfo(&list, MNT_NOWAIT)
        guard n > 0, let list else { return [] }
        var out = Set<String>()
        for i in 0..<Int(n) {
            var info = list[i]
            let path = withUnsafePointer(to: &info.f_mntonname) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            if path != "/" { out.insert(path) }
        }
        return out
    }

    /// Takes a node out of the tree after it was moved to the Trash, so the sizes above it shrink.
    public static func remove(_ node: Node) {
        guard let parent = node.parent else { return }
        parent.children.removeAll { $0 === node }
        node.parent = nil
        for up in parent.lineage.reversed() {
            up.size -= min(up.size, node.size)
            up.files -= min(up.files, node.files)
        }
    }

    // MARK: Listing

    struct Entry: Sendable {
        let name: String
        let isFolder: Bool
        let size: UInt64
    }

    /// Every entry of one folder, hidden ones too, with each file's allocated size from the same call.
    /// Packages such as .app are folders here, so what is inside them is counted.
    static func list(_ dir: String) -> [Entry]? {
        let fd = open(dir, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(UInt32(bitPattern: Int32(bitPattern: UInt32(ATTR_CMN_RETURNED_ATTRS)) | ATTR_CMN_NAME | ATTR_CMN_OBJTYPE))
        request.fileattr = attrgroup_t(ATTR_FILE_ALLOCSIZE)
        let size = 256 * 1024
        let buf = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { buf.deallocate() }
        var out: [Entry] = []
        while true {
            let n = FastWalk.bulk(fd, &request, buf, size)
            if n < 0 { return nil } // Cut short: the part already read must not pass for the whole folder.
            if n == 0 { break }
            var p = buf
            for _ in 0..<n {
                let length = Int(p.loadUnaligned(as: UInt32.self))
                defer { p += length }
                let common = (p + 4).loadUnaligned(as: UInt32.self)
                let file = (p + 4 + 12).loadUnaligned(as: UInt32.self)
                var at = p + 4 + MemoryLayout<attribute_set_t>.size
                var name = ""
                if common & UInt32(ATTR_CMN_NAME) != 0 {
                    let offset = Int(at.loadUnaligned(as: Int32.self))
                    name = String(cString: (at + offset).assumingMemoryBound(to: CChar.self))
                    at += 8
                }
                var type: UInt32 = 0
                if common & UInt32(ATTR_CMN_OBJTYPE) != 0 {
                    type = at.loadUnaligned(as: UInt32.self)
                    at += 4
                }
                var bytes: UInt64 = 0
                if file & UInt32(ATTR_FILE_ALLOCSIZE) != 0 {
                    bytes = UInt64(max(at.loadUnaligned(as: Int64.self), 0))
                }
                guard !name.isEmpty else { continue }
                let folder = type == VDIR.rawValue
                out.append(Entry(name: name, isFolder: folder, size: folder ? 0 : bytes))
            }
        }
        return out
    }
}
