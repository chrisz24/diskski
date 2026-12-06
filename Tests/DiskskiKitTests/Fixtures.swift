import Foundation
@testable import DiskskiKit

/// A classifier for a fake home, with two "installed" apps and no Launch Services lookup.
let testHome = "/Users/test"
let testApps = InstalledApps(bundleIDs: ["com.installed.app", "com.vendor.editor"])
let classifier = SafetyClassifier(home: testHome, apps: testApps)

func verdict(_ path: String, dir: Bool = true) -> Verdict { classifier.classify(path, isDirectory: dir) }

/// A real temporary folder (symlinks resolved, so realpath-based checks see it as itself), removed on deinit.
final class TempDir {
    let path: String
    init() {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("diskski-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let real = realpath(base.path, nil)!
        path = String(cString: real)
        free(real)
    }
    deinit {
        // Unlock anything a test chmod'ed so the folder can be removed.
        if let e = FileManager.default.enumerator(atPath: path) {
            for case let rel as String in e { chmod(path + "/" + rel, 0o755) }
        }
        try? FileManager.default.removeItem(atPath: path)
    }

    @discardableResult
    func write(_ rel: String, bytes: Int) -> String {
        let p = path + "/" + rel
        try! FileManager.default.createDirectory(atPath: (p as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: p, contents: Data(repeating: 7, count: bytes))
        return p
    }

    func mkdir(_ rel: String) {
        try! FileManager.default.createDirectory(atPath: path + "/" + rel, withIntermediateDirectories: true)
    }
}

/// Allocated bytes of one file, straight from lstat (the scanner's unit).
func allocated(_ path: String) -> Int64 {
    var st = stat()
    lstat(path, &st)
    return Int64(st.st_blocks) * 512
}

/// A FileManager that records trash/remove/move calls instead of touching the disk (unless `passThrough`).
final class RecordingFileManager: FileManager, @unchecked Sendable {
    var trashed: [String] = []
    var removed: [String] = []
    var failPaths: Set<String> = []
    var passThrough = false

    override func trashItem(at url: URL, resultingItemURL outResultingURL: AutoreleasingUnsafeMutablePointer<NSURL?>?) throws {
        if failPaths.contains(url.path) { throw CocoaError(.fileWriteNoPermission) }
        trashed.append(url.path)
        if passThrough {
            // Move into a sibling "trash" folder rather than the user's real Trash.
            let dest = URL(fileURLWithPath: (url.path as NSString).deletingLastPathComponent + "/.test-trash-" + url.lastPathComponent)
            try moveItem(at: url, to: dest)
            outResultingURL?.pointee = dest as NSURL
        } else {
            outResultingURL?.pointee = URL(fileURLWithPath: "/trash/" + url.lastPathComponent) as NSURL
        }
    }

    override func removeItem(at url: URL) throws {
        if failPaths.contains(url.path) { throw CocoaError(.fileWriteNoPermission) }
        removed.append(url.path)
        if passThrough { try super.removeItem(at: url) }
    }
}

/// Builds a hand-made tree: `node("Users/test/Library/Caches", mb: 200)` adds a folder holding one 200 MB file.
final class TreeBuilder {
    let root = FileNode(name: "/", isDirectory: true)

    @discardableResult
    func folder(_ path: String, mb: Int64 = 0, file: String = "blob") -> FileNode {
        var cur = root
        for comp in path.split(separator: "/") {
            if let next = cur.children.first(where: { $0.name == comp }) { cur = next; continue }
            let n = FileNode(name: String(comp), isDirectory: true)
            cur.add(child: n)
            cur = n
        }
        if mb > 0 { cur.add(child: FileNode(name: file, isDirectory: false, size: mb * 1_000_000)) }
        return cur
    }

    func build() -> FileNode {
        root.recomputeTotals()
        return root
    }
}
