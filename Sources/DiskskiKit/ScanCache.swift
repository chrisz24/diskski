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
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try w.data.write(to: url, options: .atomic)
    }

    public static func load(from url: URL = defaultURL) -> Snapshot? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        var r = Reader(data: data)
        guard r.u32() == magic, let t = r.f64(), let root = read(&r, parent: nil), r.ok else { return nil }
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

    private static func read(_ r: inout Reader, parent: FileNode?) -> FileNode? {
        guard let name = r.string(), let flags = r.u8(), let size = r.i64(), let files = r.i64(),
              let small = r.i64(), let smallCount = r.i64(), let unread = r.i64() else { return nil }
        var modified: Date?
        if flags & 4 != 0 {
            guard let m = r.f64() else { return nil }
            modified = Date(timeIntervalSince1970: m)
        }
        let n = FileNode(name: name, isDirectory: flags & 1 != 0, size: size, modified: modified)
        n.fileCount = Int(files)
        n.smallFilesSize = small
        n.smallFilesCount = Int(smallCount)
        n.unreadable = flags & 2 != 0
        n.unreadableCount = Int(unread)
        n.totalsFinal = true
        guard let count = r.u32() else { return nil }
        n.children.reserveCapacity(Int(count))
        for _ in 0..<count {
            guard let c = read(&r, parent: n) else { return nil }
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
