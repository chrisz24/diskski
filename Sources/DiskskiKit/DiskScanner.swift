import Foundation
import Darwin
import Synchronization

public struct ScanOptions: Sendable {
    /// Files smaller than this are folded into their folder's totals instead of becoming nodes.
    /// Decimal (1 MB as Finder shows it), like every size Diskski displays.
    public var minFileSize: Int64 = 1_000_000
    /// Folder levels split into parallel jobs before handing each subtree to fts.
    public var splitDepth = 3
    /// Absolute paths never descended into.
    public var excluded: Set<String> = []
    public var workers = max(2, ProcessInfo.processInfo.activeProcessorCount)

    public init(minFileSize: Int64 = 1_000_000, splitDepth: Int = 3, excluded: Set<String> = []) {
        self.minFileSize = minFileSize
        self.splitDepth = splitDepth
        self.excluded = excluded
    }
}

public struct ScanProgress: Sendable {
    public var files: Int
    public var bytes: Int64
    public var currentPath: String
}

/// Cancel flag + progress counters shared by the scan workers.
public final class ScanControl: Sendable {
    private let cancelled = Atomic<Bool>(false)
    private let state = Mutex(ScanProgress(files: 0, bytes: 0, currentPath: ""))

    public init() {}

    /// Lock-free: checked once per folder by every worker.
    public var isCancelled: Bool { cancelled.load(ordering: .relaxed) }
    public func cancel() { cancelled.store(true, ordering: .relaxed) }

    public var progress: ScanProgress { state.withLock { $0 } }

    func report(files: Int, bytes: Int64, path: String) {
        state.withLock {
            $0.files += files
            $0.bytes += bytes
            $0.currentPath = path
        }
    }
}

/// Remembers multiply-linked files across every worker of one scan, so a hard link is counted once.
/// Only files with st_nlink > 1 touch it, so the lock is rarely contended.
final class HardLinkRegistry: Sendable {
    private let seen = Mutex(Set<HardLinkKey>())
    /// True the first time an inode is seen.
    func firstSighting(_ st: stat) -> Bool {
        let key = HardLinkKey(dev: Int64(st.st_dev), ino: UInt64(st.st_ino))
        return seen.withLock { $0.insert(key).inserted }
    }
}

/// Measures disk usage with fts(3), on one device only (so it never wanders onto other volumes).
///
/// Sizes are allocated blocks (st_blocks × 512), the same figure Finder's "on disk" size uses:
/// - evicted (cloud-only) iCloud files take no blocks, so they count as 0;
/// - hard links are counted once per scan;
/// - APFS clones are counted in full for every copy, because st_blocks can't tell shared blocks apart.
///   Deleting one clone frees less than its size, and a scan can add up to more than the volume reports.
public enum DiskScanner {
    /// The writable "Macintosh HD - Data" volume. Everything that can be deleted lives here; the system
    /// volume mounted at / is sealed and read-only. Paths below it are shown without this prefix
    /// (/System/Volumes/Data/Users → /Users), matching what Finder shows through firmlinks.
    public static let dataVolume = "/System/Volumes/Data"

    /// Maps a path under the data volume to the path users see.
    public static func displayPath(_ path: String) -> String {
        if path == dataVolume { return "/" }
        if path.hasPrefix(dataVolume + "/") { return String(path.dropFirst(dataVolume.count)) }
        return path
    }

    /// Scans `path`. The returned root is named with the *display* path, so `node.path` of every node is a
    /// usable, user-facing absolute path.
    public static func scan(path: String, options: ScanOptions = ScanOptions(), control: ScanControl = ScanControl()) -> FileNode {
        var rootStat = stat()
        guard lstat(path, &rootStat) == 0 else {
            let n = FileNode(name: displayPath(path), isDirectory: true)
            n.unreadable = true
            n.unreadableCount = 1
            return n
        }
        guard (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            let size = Int64(rootStat.st_blocks) * 512
            return FileNode(name: displayPath(path), isDirectory: false, size: size, modified: date(rootStat.st_mtimespec))
        }

        let links = HardLinkRegistry()
        // Build the top of the tree by hand, so the subtrees below `splitDepth` can be scanned in parallel.
        let root = FileNode(name: displayPath(path), isDirectory: true)
        var jobs: [Job] = []
        buildSkeleton(node: root, realPath: path, device: rootStat.st_dev, depth: 0, options: options,
                      control: control, links: links, jobs: &jobs)

        // Job sizes can't be known up front; a shared work queue keeps every worker busy instead.
        let queue = Mutex(0)
        let jobList = jobs
        DispatchQueue.concurrentPerform(iterations: min(options.workers, max(jobList.count, 1))) { _ in
            while true {
                let index: Int? = queue.withLock { next in
                    guard next < jobList.count else { return nil }
                    defer { next += 1 }
                    return next
                }
                guard let index, !control.isCancelled else { return }
                let job = jobList[index]
                // Each job owns its placeholder and the subtree it builds until the scan returns.
                let sub = scanSubtree(realPath: job.realPath, options: options, control: control, links: links)
                job.placeholder.adopt(sub)
            }
        }
        root.rollUp()
        return root
    }

    private struct Job: @unchecked Sendable {
        let placeholder: FileNode
        let realPath: String
    }

    // MARK: - Skeleton (top levels, readdir + lstat)

    private static func buildSkeleton(node: FileNode, realPath: String, device: dev_t, depth: Int,
                                      options: ScanOptions, control: ScanControl, links: HardLinkRegistry,
                                      jobs: inout [Job]) {
        guard let dir = opendir(realPath) else {
            node.unreadable = true
            return
        }
        defer { closedir(dir) }
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            let childPath = realPath.hasSuffix("/") ? realPath + name : realPath + "/" + name
            var st = stat()
            guard lstat(childPath, &st) == 0 else {
                node.ownUnreadable += 1
                continue
            }
            if (st.st_mode & S_IFMT) == S_IFDIR {
                let child = FileNode(name: name, isDirectory: true)
                node.add(child: child)
                if st.st_dev != device || options.excluded.contains(childPath) { continue } // other volume / excluded
                if depth + 1 < options.splitDepth {
                    buildSkeleton(node: child, realPath: childPath, device: device, depth: depth + 1,
                                  options: options, control: control, links: links, jobs: &jobs)
                } else {
                    jobs.append(Job(placeholder: child, realPath: childPath))
                }
            } else {
                // Sizes of skeleton files are summed by rollUp(); only progress is reported here.
                let bytes = addFile(to: node, name: name, st: st, options: options, links: links)
                control.report(files: 1, bytes: bytes, path: childPath)
            }
        }
    }

    // MARK: - Subtree (fts)

    private static func scanSubtree(realPath: String, options: ScanOptions, control: ScanControl, links: HardLinkRegistry) -> FileNode {
        let holder = FileNode(name: "", isDirectory: true)
        guard let cPath = strdup(realPath) else { return holder }
        defer { free(cPath) }
        var argv: [UnsafeMutablePointer<CChar>?] = [cPath, nil]
        guard let fts = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else {
            holder.unreadable = true
            holder.unreadableCount = 1
            return holder
        }
        defer { fts_close(fts) }

        // Invariant: stack[i] is the open folder at fts_level i (the holder is level 0).
        var stack: [FileNode] = []
        var pendingFiles = 0
        var pendingBytes: Int64 = 0

        while let ent = fts_read(fts) {
            let info = Int32(ent.pointee.fts_info)
            let level = Int(ent.pointee.fts_level)
            switch info {
            case FTS_D:
                if level == 0 {
                    stack.append(holder)
                    continue
                }
                let child = FileNode(name: entryName(ent), isDirectory: true)
                stack.last?.add(child: child)
                if control.isCancelled || options.excluded.contains(String(cString: ent.pointee.fts_path)) {
                    fts_set(fts, ent, FTS_SKIP) // a skipped pre-order folder gets no FTS_DP
                    continue
                }
                stack.append(child)
            case FTS_DP:
                guard let done = stack.popLast(), level > 0, let parent = stack.last else { continue }
                done.children.sort { $0.size > $1.size }
                parent.size += done.size
                parent.fileCount += done.fileCount
                parent.unreadableCount += done.unreadableCount
            case FTS_DNR, FTS_ERR:
                // A folder fts already entered (FTS_D) that then can't be listed comes back a second time as
                // FTS_DNR/FTS_ERR *instead of* FTS_DP, so it must be popped here or the stack gets out of step
                // and later folders end up under the wrong parent.
                if level == 0 {
                    holder.unreadable = true
                    holder.unreadableCount = 1
                    stack.removeAll()
                    continue
                }
                if stack.count == level + 1, let entered = stack.popLast() {
                    entered.unreadable = true
                    entered.unreadableCount += 1
                    if let parent = stack.last {
                        parent.size += entered.size
                        parent.fileCount += entered.fileCount
                        parent.unreadableCount += entered.unreadableCount
                    }
                } else if let parent = stack.last {
                    let child = FileNode(name: entryName(ent), isDirectory: true)
                    child.unreadable = true
                    child.unreadableCount = 1
                    parent.add(child: child)
                    parent.unreadableCount += 1
                }
            case FTS_NS:
                stack.last?.unreadableCount += 1 // couldn't even stat it
            case FTS_F, FTS_SL, FTS_SLNONE, FTS_DEFAULT:
                guard let parent = stack.last, let stp = ent.pointee.fts_statp else { continue }
                let bytes = addFile(to: parent, name: entryName(ent), st: stp.pointee, options: options, links: links)
                parent.size += bytes
                parent.fileCount += 1
                pendingFiles += 1
                pendingBytes += bytes
                if pendingFiles >= 2000 {
                    control.report(files: pendingFiles, bytes: pendingBytes, path: String(cString: ent.pointee.fts_path))
                    pendingFiles = 0
                    pendingBytes = 0
                    if control.isCancelled { return holder }
                }
            default:
                break // FTS_DC (a cycle): nothing to measure
            }
        }
        control.report(files: pendingFiles, bytes: pendingBytes, path: realPath)
        holder.children.sort { $0.size > $1.size }
        return holder
    }

    /// Records a file under `node` and returns its allocated bytes (0 for a hard link already counted).
    private static func addFile(to node: FileNode, name: String, st: stat, options: ScanOptions, links: HardLinkRegistry) -> Int64 {
        var bytes = Int64(st.st_blocks) * 512
        if st.st_nlink > 1, (st.st_mode & S_IFMT) == S_IFREG, !links.firstSighting(st) { bytes = 0 }
        if bytes >= options.minFileSize {
            node.add(child: FileNode(name: name, isDirectory: false, size: bytes, modified: date(st.st_mtimespec)))
        } else {
            node.smallFilesSize += bytes
            node.smallFilesCount += 1
        }
        return bytes
    }

    private static func entryName(_ ent: UnsafeMutablePointer<FTSENT>) -> String {
        let len = Int(ent.pointee.fts_namelen)
        return withUnsafePointer(to: &ent.pointee.fts_name) {
            $0.withMemoryRebound(to: CChar.self, capacity: len + 1) { String(cString: $0) }
        }
    }

    private static func date(_ ts: timespec) -> Date {
        Date(timeIntervalSince1970: TimeInterval(ts.tv_sec) + TimeInterval(ts.tv_nsec) / 1e9)
    }
}

struct HardLinkKey: Hashable {
    let dev: Int64
    let ino: UInt64
}
