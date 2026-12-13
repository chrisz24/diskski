import Foundation

/// Saves the last scan so the app can show it instantly on the next launch while a fresh scan runs.
///
/// A compact binary, pre-order: each node is its name, flags, totals and child count, then its children.
/// Only sizes and names are stored — nothing is read from these files later except for display.
public enum ScanCache {
    static let magic: UInt32 = 0x4453_4B31 // "DSK1"

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Diskski/last-scan.bin")
    }

    public struct Snapshot: Sendable {
        public var root: FileNode
        public var scannedAt: Date
    }

    public static func save(_ root: FileNode, scannedAt: Date, to url: URL = defaultURL) throws {
        var w = Writer()
        w.u32(magic)
        w.f64(scannedAt.timeIntervalSince1970)
        write(root, &w)
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Keep the inventory private even while writing or replacing an older cache.
        let tmp = folder.appendingPathComponent(UUID().uuidString).path
        let fd = open(tmp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: w.data)
            try handle.close()
            guard rename(tmp, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(tmp)
            throw error
        }
    }

    public static func load(from url: URL = defaultURL) -> Snapshot? {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG,
              st.st_uid == getuid(), st.st_nlink == 1,
              st.st_mode & 0o077 == 0 || fchmod(fd, 0o600) == 0,
              let data = try? handle.readToEnd() else { return nil }
        var r = Reader(data: data)
        guard r.u32() == magic, let t = r.f64(), t.isFinite, let root = read(&r, depth: 0), r.offset == data.count else { return nil }
        return Snapshot(root: root, scannedAt: Date(timeIntervalSince1970: t))
    }

    // MARK: - Encoding

    private static func write(_ n: FileNode, _ w: inout Writer) {
        w.string(n.name)
        w.u8((n.isDirectory ? 1 : 0) | (n.unreadable ? 2 : 0) | (n.modified != nil ? 4 : 0))
        w.i64(n.size)
        w.i64(Int64(n.fileCount))
        w.i64(n.smallFilesSize)
        w.i64(Int64(n.smallFilesCount))
        w.i64(Int64(n.unreadableCount))
        if let m = n.modified { w.f64(m.timeIntervalSince1970) }
        w.u32(UInt32(n.children.count))
        for c in n.children { write(c, &w) }
    }

    private static func read(_ r: inout Reader, depth: Int) -> FileNode? {
        guard depth <= 512, let name = r.string(), !name.isEmpty, !name.utf8.contains(0),
              depth == 0 || (!name.contains("/") && name != "." && name != ".."), let flags = r.u8(), let size = r.i64(), let files = r.i64(),
              let small = r.i64(), let smallCount = r.i64(), let unread = r.i64(),
              size >= 0, files >= 0, small >= 0, smallCount >= 0, unread >= 0 else { return nil }
        var modified: Date?
        if flags & 4 != 0 {
            guard let m = r.f64(), m.isFinite else { return nil }
            modified = Date(timeIntervalSince1970: m)
        }
        let n = FileNode(name: name, isDirectory: flags & 1 != 0, size: size, modified: modified)
        n.fileCount = Int(files)
        n.smallFilesSize = small
        n.smallFilesCount = Int(smallCount)
        n.unreadable = flags & 2 != 0
        n.unreadableCount = Int(unread)
        n.totalsFinal = true
        // Even a node with an empty name needs 49 bytes of fixed fields.
        guard let count = r.u32(), Int(count) <= (r.data.count - r.offset) / 49 else { return nil }
        n.children.reserveCapacity(Int(count))
        for _ in 0..<count {
            guard let c = read(&r, depth: depth + 1) else { return nil }
            n.add(child: c)
        }
        return n
    }

    private struct Writer {
        var data = Data()
        mutating func u8(_ v: UInt8) { data.append(v) }
        mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        mutating func i64(_ v: Int64) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        mutating func f64(_ v: Double) { withUnsafeBytes(of: v.bitPattern.littleEndian) { data.append(contentsOf: $0) } }
        mutating func string(_ s: String) {
            let bytes = Array(s.utf8)
            u32(UInt32(bytes.count))
            data.append(contentsOf: bytes)
        }
    }

    private struct Reader {
        let data: Data
        var offset = 0
        var ok = true
        init(data: Data) { self.data = data }

        mutating func take(_ n: Int) -> Data? {
            guard ok, offset + n <= data.count else { ok = false; return nil }
            defer { offset += n }
            return data[data.startIndex + offset ..< data.startIndex + offset + n]
        }
        mutating func u8() -> UInt8? { take(1)?.first }
        mutating func u32() -> UInt32? { take(4).map { UInt32(littleEndian: $0.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }) } }
        mutating func i64() -> Int64? { take(8).map { Int64(littleEndian: $0.withUnsafeBytes { $0.loadUnaligned(as: Int64.self) }) } }
        mutating func f64() -> Double? {
            take(8).map { Double(bitPattern: UInt64(littleEndian: $0.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) })) }
        }
        mutating func string() -> String? {
            guard let len = u32(), len < 1 << 20, let bytes = take(Int(len)) else { return nil }
            return String(decoding: bytes, as: UTF8.self)
        }
    }
}
