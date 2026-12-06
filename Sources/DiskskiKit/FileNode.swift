import Foundation

/// One folder or (large) file in a scan.
///
/// To keep a whole-disk scan in memory, files smaller than `ScanOptions.minFileSize` are not kept as
/// nodes: their bytes and count are folded into the parent's `smallFiles…` totals. Folders are always kept.
///
/// Ownership: while `DiskScanner.scan` runs, each worker owns the disjoint subtree it builds. Once the scan
/// returns, the tree may be *read* from any thread, and only the main actor changes it (the mutating
/// helpers below are `@MainActor`). Readers on other threads must finish before the next mutation;
/// `AppModel` serialises this.
public final class FileNode: Identifiable, Hashable, @unchecked Sendable {
    public var id: ObjectIdentifier { ObjectIdentifier(self) }

    /// Last path component, or the full path for a root node.
    public internal(set) var name: String
    public internal(set) weak var parent: FileNode?
    public let isDirectory: Bool
    /// Bytes allocated on disk (st_blocks × 512), children included. See `DiskScanner` for what that counts.
    public internal(set) var size: Int64 = 0
    /// Number of files inside, recursively (1 for a file).
    public internal(set) var fileCount: Int = 0
    public internal(set) var children: [FileNode] = []
    /// Bytes and count of files below the size cut-off that were folded into this folder.
    public internal(set) var smallFilesSize: Int64 = 0
    public internal(set) var smallFilesCount: Int = 0
    public internal(set) var modified: Date?
    /// The folder could not be read (usually missing Full Disk Access or root-only).
    public internal(set) var unreadable = false
    /// Number of unreadable entries anywhere below this one (this one included).
    public internal(set) var unreadableCount = 0
    /// Entries directly inside this skeleton folder that couldn't even be stat'ed (counted by `rollUp`).
    var ownUnreadable = 0
    /// Totals are final (set by a finished fts subtree), so `rollUp` needn't recurse into it.
    var totalsFinal = false

    public init(name: String, isDirectory: Bool, size: Int64 = 0, modified: Date? = nil) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modified = modified
        self.fileCount = isDirectory ? 0 : 1
        self.totalsFinal = !isDirectory
    }

    public var path: String {
        guard let parent else { return name }
        let base = parent.path
        return base.hasSuffix("/") ? base + name : base + "/" + name
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: isDirectory) }

    /// Ancestors from the root down to (and including) this node.
    public var lineage: [FileNode] {
        var out: [FileNode] = []
        var n: FileNode? = self
        while let cur = n { out.append(cur); n = cur.parent }
        return out.reversed()
    }

    /// The measured size is a lower bound: something inside couldn't be read.
    public var isIncomplete: Bool { unreadableCount > 0 }

    public func add(child: FileNode) {
        child.parent = self
        children.append(child)
    }

    /// Finds the node for an absolute path below (or at) this node, if the scan reached it.
    public func node(at target: String) -> FileNode? {
        let mine = path
        if target == mine { return self }
        let prefix = mine.hasSuffix("/") ? mine : mine + "/"
        guard target.hasPrefix(prefix) else { return nil }
        var cur: FileNode = self
        for comp in target.dropFirst(prefix.count).split(separator: "/") {
            guard let next = cur.children.first(where: { $0.name == comp }) else { return nil }
            cur = next
        }
        return cur
    }

    /// Visits every node depth-first. Return false from `body` to skip a node's children.
    public func walk(_ body: (FileNode) -> Bool) {
        guard body(self) else { return }
        for c in children { c.walk(body) }
    }

    /// Recomputes totals from the children, recursively (for trees built by hand).
    public func recomputeTotals() {
        walk { $0.totalsFinal = !$0.isDirectory; return true }
        rollUp()
    }

    /// Recomputes this folder's totals from its children. Subtrees finished by fts keep their totals.
    func rollUp() {
        guard isDirectory, !totalsFinal else { return }
        var s = smallFilesSize
        var count = smallFilesCount
        var unread = ownUnreadable + (unreadable ? 1 : 0)
        for c in children {
            c.rollUp()
            s += c.size
            count += c.fileCount
            unread += c.unreadableCount
        }
        size = s
        fileCount = count
        unreadableCount = unread
        children.sort { $0.size > $1.size }
    }

    /// Takes over a finished subtree (a skeleton placeholder receives what its fts job scanned).
    func adopt(_ other: FileNode) {
        children = other.children
        for c in children { c.parent = self }
        smallFilesSize = other.smallFilesSize
        smallFilesCount = other.smallFilesCount
        unreadable = other.unreadable
        unreadableCount = other.unreadableCount
        size = other.size
        fileCount = other.fileCount
        totalsFinal = true
    }

    // MARK: - Edits after a scan (main actor only)

    /// Adds a delta to every ancestor (and to this node when `includingSelf`).
    private func propagate(size dSize: Int64, files dFiles: Int, unreadable dUnread: Int, includingSelf: Bool) {
        var n: FileNode? = includingSelf ? self : parent
        while let cur = n {
            cur.size += dSize
            cur.fileCount += dFiles
            cur.unreadableCount += dUnread
            n = cur.parent
        }
    }

    /// Removes a child after it was moved to the Trash, and subtracts its totals up the chain.
    @MainActor
    public func removeChild(_ child: FileNode) {
        guard let i = children.firstIndex(where: { $0 === child }) else { return }
        children.remove(at: i)
        child.parent = nil
        propagate(size: -child.size, files: -child.fileCount, unreadable: -child.unreadableCount, includingSelf: true)
    }

    /// Replaces this folder's contents with a fresh scan of it, adjusting every ancestor's totals.
    @MainActor
    public func replaceContents(with fresh: FileNode) {
        let dSize = fresh.size - size
        let dFiles = fresh.fileCount - fileCount
        let dUnread = fresh.unreadableCount - unreadableCount
        adopt(fresh)
        propagate(size: dSize, files: dFiles, unreadable: dUnread, includingSelf: false)
    }

    public static func == (a: FileNode, b: FileNode) -> Bool { a === b }
    public func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(self)) }
}
