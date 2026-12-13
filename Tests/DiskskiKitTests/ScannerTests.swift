import Foundation
import Testing
@testable import DiskskiKit

@Suite("Scanner")
struct ScannerTests {
    /// Independent total: every regular file's st_blocks × 512, each inode once.
    static func independentTotal(_ root: String) -> (bytes: Int64, files: Int) {
        var seen = Set<String>()
        var bytes: Int64 = 0
        var files = 0
        let e = FileManager.default.enumerator(atPath: root)!
        for case let rel as String in e {
            var st = stat()
            guard lstat(root + "/" + rel, &st) == 0, (st.st_mode & S_IFMT) != S_IFDIR else { continue }
            files += 1
            if seen.insert("\(st.st_dev):\(st.st_ino)").inserted { bytes += Int64(st.st_blocks) * 512 }
        }
        return (bytes, files)
    }

    func sampleTree() -> TempDir {
        let t = TempDir()
        t.write("a/big.bin", bytes: 3_000_000)
        t.write("a/small.txt", bytes: 10)
        t.write("a/deep/x/y/z/also-big.bin", bytes: 2_000_000)
        t.write("b/tiny", bytes: 1)
        t.write("rootfile", bytes: 1_500_000)
        // Hard links in another job's folder, in a skeleton level and at the same level.
        link(t, "a/deep/x/y/z/also-big.bin", "b/link-in-other-job.bin")
        link(t, "a/deep/x/y/z/also-big.bin", "link-at-root.bin")
        link(t, "a/deep/x/y/z/also-big.bin", "a/deep/x/y/z/same-folder.bin")
        return t
    }

    func link(_ t: TempDir, _ from: String, _ to: String) {
        try! FileManager.default.linkItem(atPath: t.path + "/" + from, toPath: t.path + "/" + to)
    }

    @Test("totals match an independent count exactly", arguments: [1, 2, 3, 6])
    func reconcilesWithIndependentTotal(splitDepth: Int) throws {
        let t = sampleTree()
        let root = DiskScanner.scan(path: t.path, options: ScanOptions(minFileSize: 1_000_000, splitDepth: splitDepth))
        let expected = Self.independentTotal(t.path)
        #expect(root.size == expected.bytes, "hard links counted once across every job")
        #expect(root.fileCount == expected.files, "every name counts as a file")
        var sum = root.smallFilesSize
        for c in root.children { sum += c.size }
        #expect(root.size == sum, "parent = sum of children")
    }

    @Test func sizesAreExactAllocatedBytes() throws {
        let t = sampleTree()
        let root = DiskScanner.scan(path: t.path)
        let big = try #require(root.node(at: t.path + "/a/big.bin"))
        #expect(big.size == allocated(t.path + "/a/big.bin"))
        #expect(root.children.first?.name == "a", "children sorted biggest first")
        let a = try #require(root.node(at: t.path + "/a"))
        #expect(!a.children.contains { $0.name == "small.txt" }, "small file folded")
        #expect(a.smallFilesCount == 1)
    }

    @Test func foldBoundaryIsDecimal() {
        let t = TempDir()
        t.write("f/under", bytes: 900_000)
        t.write("f/over", bytes: 1_100_000)
        let root = DiskScanner.scan(path: t.path)
        #expect(root.node(at: t.path + "/f/over") != nil)
        #expect(root.node(at: t.path + "/f/under") == nil)
    }

    @Test func emptyAndMissingFolders() {
        let t = TempDir()
        let empty = DiskScanner.scan(path: t.path)
        #expect(empty.size == 0 && empty.fileCount == 0 && !empty.isIncomplete)
        let missing = DiskScanner.scan(path: t.path + "/nope")
        #expect(missing.size == 0 && missing.unreadable && missing.isIncomplete)
    }

    @Test func unreadableFolderIsFlaggedNotFatal() {
        let t = TempDir()
        t.mkdir("locked")
        chmod(t.path + "/locked", 0)
        let root = DiskScanner.scan(path: t.path, options: ScanOptions(splitDepth: 1))
        #expect(root.node(at: t.path + "/locked")?.unreadable == true)
        #expect(root.unreadableCount == 1)
    }

    /// Regression: fts reports a folder it entered but couldn't list a second time (FTS_DNR instead of FTS_DP).
    @Test("a nested unreadable folder doesn't misplace later folders", arguments: [1, 2])
    func nestedUnreadable(splitDepth: Int) throws {
        let t = TempDir()
        for name in ["a-locked", "b", "c-locked", "d"] { t.mkdir("nest/x/\(name)/inner") }
        t.write("nest/x/d/inner/big.bin", bytes: 2_000_000)
        for name in ["a-locked", "c-locked"] { chmod(t.path + "/nest/x/\(name)", 0) }
        let root = DiskScanner.scan(path: t.path, options: ScanOptions(splitDepth: splitDepth))
        var bad: [String] = []
        root.walk { n in
            if !FileManager.default.fileExists(atPath: n.path) { bad.append(n.path) }
            return true
        }
        #expect(bad.isEmpty, "every scanned path exists on disk: \(bad.prefix(3))")
        #expect(root.node(at: t.path + "/nest/x/d/inner/big.bin") != nil)
        #expect(root.node(at: t.path + "/nest/x")?.unreadableCount == 2)
    }

    @Test func cancelReturnsQuickly() async {
        let t = TempDir()
        for i in 0..<400 { t.write("d\(i % 40)/f\(i)", bytes: 10) }
        let control = ScanControl()
        control.cancel()
        let clock = ContinuousClock()
        let elapsed = clock.measure { _ = DiskScanner.scan(path: t.path, control: control) }
        #expect(elapsed < .milliseconds(500))
    }
}

@Suite("Tree edits")
@MainActor
struct TreeEditTests {
    @Test func removeChildSubtractsUpTheChain() throws {
        let b = TreeBuilder()
        b.folder("a/b", mb: 5)
        let locked = b.folder("a/locked")
        locked.unreadable = true
        let root = b.build()
        let a = try #require(root.node(at: "/a"))
        #expect(root.unreadableCount == 1)
        a.removeChild(locked)
        #expect(root.unreadableCount == 0)
        let bNode = try #require(root.node(at: "/a/b"))
        a.removeChild(bNode)
        #expect(root.size == 0 && root.fileCount == 0)
        #expect(bNode.parent == nil)
    }

    @Test func replaceContentsAdjustsEveryAncestor() throws {
        let b = TreeBuilder()
        b.folder("x/y/z", mb: 10)
        b.folder("x/other", mb: 3)
        let root = b.build()
        let z = try #require(root.node(at: "/x/y/z"))
        let fresh = FileNode(name: "z", isDirectory: true)
        fresh.add(child: FileNode(name: "left", isDirectory: false, size: 4_000_000))
        let locked = FileNode(name: "locked", isDirectory: true)
        locked.unreadable = true
        fresh.add(child: locked)
        fresh.recomputeTotals()
        z.replaceContents(with: fresh)
        #expect(root.size == 7_000_000)
        #expect(root.node(at: "/x/y")?.size == 4_000_000)
        #expect(root.unreadableCount == 1)
        #expect(root.fileCount == 2)
    }

    @Test func recomputeTotalsIsIdempotent() {
        let b = TreeBuilder()
        b.folder("a", mb: 2).unreadable = true
        let root = b.build()
        let first = (root.size, root.unreadableCount)
        root.recomputeTotals()
        #expect(first == (root.size, root.unreadableCount))
    }
}

@Suite("Scan cache")
struct ScanCacheTests {
    @Test func roundTripsATree() throws {
        let t = TempDir()
        t.write("a/big.bin", bytes: 3_000_000)
        t.write("a/small.txt", bytes: 10)
        t.mkdir("locked")
        chmod(t.path + "/locked", 0)
        let root = DiskScanner.scan(path: t.path)
        let file = URL(fileURLWithPath: t.path + "/cache.bin")
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        try ScanCache.save(root, scannedAt: when, to: file)
        let back = try #require(ScanCache.load(from: file))
        #expect(back.scannedAt == when)
        #expect(back.root.path == root.path)
        #expect(back.root.size == root.size && back.root.fileCount == root.fileCount)
        #expect(back.root.unreadableCount == root.unreadableCount)
        let big = try #require(back.root.node(at: t.path + "/a/big.bin"))
        #expect(big.size == allocated(t.path + "/a/big.bin"))
        #expect(big.modified != nil)
        #expect(back.root.node(at: t.path + "/a")?.smallFilesCount == 1)
    }

    @Test func privateCacheAndLegacyPermissions() throws {
        let t = TempDir()
        let file = URL(fileURLWithPath: t.path + "/new/cache.bin")
        try ScanCache.save(FileNode(name: "/", isDirectory: true), scannedAt: Date(), to: file)
        var st = stat()
        #expect(stat(file.path, &st) == 0 && st.st_mode & 0o777 == 0o600)
        #expect(chmod(file.path, 0o644) == 0)
        #expect(ScanCache.load(from: file) != nil)
        #expect(stat(file.path, &st) == 0 && st.st_mode & 0o777 == 0o600)
        let link = URL(fileURLWithPath: t.path + "/link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(ScanCache.load(from: link) == nil)
    }

    @Test func malformedChildrenAreRejected() throws {
        let t = TempDir()
        let file = URL(fileURLWithPath: t.path + "/cache.bin")
        let root = FileNode(name: "/", isDirectory: true)
        root.add(child: FileNode(name: "../bad", isDirectory: false))
        try ScanCache.save(root, scannedAt: Date(), to: file)
        #expect(ScanCache.load(from: file) == nil)
    }

    @Test func corruptOrMissingCacheIsIgnored() throws {
        let t = TempDir()
        #expect(ScanCache.load(from: URL(fileURLWithPath: t.path + "/none.bin")) == nil)
        let bad = t.write("bad.bin", bytes: 100)
        #expect(ScanCache.load(from: URL(fileURLWithPath: bad)) == nil)
    }
}
