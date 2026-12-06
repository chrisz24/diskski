import Foundation
import os

/// One APFS volume in the startup disk's container.
public struct APFSVolume: Equatable, Sendable, Identifiable {
    public var id: String { device }
    public var name: String
    public var device: String
    public var roles: [String]
    public var used: Int64

    public init(name: String, device: String, roles: [String], used: Int64) {
        self.name = name
        self.device = device
        self.roles = roles
        self.used = used
    }

    /// Roles of the hidden volumes macOS itself needs (they count as System Data).
    static let helperRoles: Set<String> = ["VM", "Preboot", "Recovery", "Update", "xART", "Hardware"]

    /// A hidden macOS volume (Preboot, Recovery, VM, Update, firmware).
    public var isMacOSHelper: Bool { !Set(roles).isDisjoint(with: Self.helperRoles) }

    /// Plain-language name for a volume role.
    public var friendlyName: String {
        if roles.contains("System") { return "macOS (sealed system volume)" }
        if roles.contains("Data") { return "Your data (\(name))" }
        if roles.contains("VM") { return "Virtual memory (swap)" }
        if roles.contains("Preboot") { return "Preboot (startup files)" }
        if roles.contains("Recovery") { return "Recovery" }
        if roles.contains("Update") { return "macOS update staging" }
        if roles.contains("xART") || roles.contains("Hardware") { return "Firmware and security data" }
        return name
    }
}

/// Startup disk capacity and the volumes that share it.
public struct DiskInfo: Equatable, Sendable {
    public var total: Int64
    /// Free right now.
    public var available: Int64
    /// Free once macOS purges what it can on demand (caches, iCloud files marked for removal).
    public var availableForImportantUsage: Int64
    /// Empty when `diskutil` couldn't be read: per-volume figures are then unknown, not zero.
    public var volumes: [APFSVolume]

    public init(total: Int64, available: Int64, availableForImportantUsage: Int64, volumes: [APFSVolume]) {
        self.total = total
        self.available = available
        self.availableForImportantUsage = availableForImportantUsage
        self.volumes = volumes
    }

    public var used: Int64 { max(0, total - available) }
    public var purgeable: Int64 { max(0, availableForImportantUsage - available) }

    public var dataVolume: APFSVolume? { volumes.first { $0.roles.contains("Data") } }
    public var systemVolume: APFSVolume? { volumes.first { $0.roles.contains("System") } }
    /// Preboot, Recovery, VM, Update… — hidden volumes macOS needs.
    public var helperVolumes: [APFSVolume] { volumes.filter(\.isMacOSHelper) }
    /// Other volumes you made in the same container (no macOS role).
    public var userVolumes: [APFSVolume] {
        volumes.filter { !$0.isMacOSHelper && !$0.roles.contains("Data") && !$0.roles.contains("System") }
    }

    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "diskski", category: "disk")

    /// Reads capacity and volumes. Nil when even the capacity of / can't be read.
    public static func load() -> DiskInfo? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = v.volumeTotalCapacity, total > 0, let avail = v.volumeAvailableCapacity else {
            log.error("couldn't read the startup disk's capacity")
            return nil
        }
        let important = v.volumeAvailableCapacityForImportantUsage ?? Int64(avail)
        let result = Shell.run("/usr/sbin/diskutil", ["apfs", "list", "-plist"])
        let vols = parseVolumes(plist: Data(result.output.utf8), containing: dataVolumeDevice())
        if vols.isEmpty { log.error("diskutil apfs list gave no volumes (status \(result.status))") }
        return DiskInfo(total: Int64(total), available: Int64(avail), availableForImportantUsage: important, volumes: vols)
    }

    /// The device of the data volume (e.g. disk3s5), used to pick the right APFS container.
    static func dataVolumeDevice() -> String? {
        var s = statfs()
        guard statfs(DiskScanner.dataVolume, &s) == 0 else { return nil }
        let from = withUnsafePointer(to: s.f_mntfromname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return from.replacingOccurrences(of: "/dev/", with: "")
    }

    private struct APFSList: Decodable {
        var containers: [Container]
        enum CodingKeys: String, CodingKey { case containers = "Containers" }
        struct Container: Decodable {
            var volumes: [Volume]?
            enum CodingKeys: String, CodingKey { case volumes = "Volumes" }
        }
        struct Volume: Decodable {
            var name: String?
            var device: String?
            var roles: [String]?
            var capacityInUse: Int64?
            enum CodingKeys: String, CodingKey {
                case name = "Name", device = "DeviceIdentifier", roles = "Roles", capacityInUse = "CapacityInUse"
            }
        }
    }

    /// Parses `diskutil apfs list -plist`, returning the volumes of the container holding `device`
    /// (or of the first container when `device` is nil or not found). Garbage gives [].
    public static func parseVolumes(plist: Data, containing device: String?) -> [APFSVolume] {
        guard let list = try? PropertyListDecoder().decode(APFSList.self, from: plist) else { return [] }
        let containers = list.containers.map { c in
            (c.volumes ?? []).map {
                APFSVolume(name: $0.name ?? "?", device: $0.device ?? "?", roles: $0.roles ?? [], used: $0.capacityInUse ?? 0)
            }
        }
        if let device, let match = containers.first(where: { $0.contains { $0.device == device } }) { return match }
        return containers.first ?? []
    }
}

/// Time Machine's local snapshots on the startup disk.
public enum LocalSnapshots {
    public static func list() -> [String] {
        parse(Shell.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"]).output)
    }

    /// Parses `tmutil listlocalsnapshots /` output ("Snapshots for disk /:" then one name per line).
    public static func parse(_ text: String) -> [String] {
        text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("com.apple.") }
    }
}

/// Whether this app has Full Disk Access. Without it, Mail, Messages, Safari and other apps' data can't be measured.
public enum FullDiskAccess {
    public static var isGranted: Bool {
        // The system TCC database is readable only with Full Disk Access, and always exists.
        let probes = ["/Library/Application Support/com.apple.TCC/TCC.db", NSHomeDirectory() + "/Library/Safari"]
        for p in probes {
            let fd = open(p, O_RDONLY)
            if fd >= 0 { close(fd); return true }
        }
        return false
    }

    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!
}

public enum Shell {
    /// Runs a tool and returns its stdout. stderr is discarded (an unread pipe could block the child), and a
    /// tool that runs past `timeout` is terminated and reported as status -1.
    public static func run(_ tool: String, _ args: [String], timeout: TimeInterval = 15) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return (-1, "") }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        killer.cancel()
        if p.terminationReason == .uncaughtSignal {
            DiskInfo.log.error("\(tool, privacy: .public) timed out after \(timeout) s")
            return (-1, "")
        }
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
