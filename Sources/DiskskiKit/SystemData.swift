import Foundation

/// A well-known place that makes up macOS's "System Data" storage category, with what it is and what to do.
public struct SystemLocation: Identifiable, Sendable {
    public var id: String
    public var title: String
    public var group: Group
    /// Paths that make up this location (`~` already expanded).
    public var paths: [String]
    public var verdict: Verdict

    public enum Group: String, CaseIterable, Sendable {
        case caches = "Caches and logs"
        case developer = "Developer files"
        case apps = "App data"
        case backups = "Backups and installers"
        case macOS = "Managed by macOS"
    }
}

public enum SystemDataCatalog {
    public static func locations(home: String = NSHomeDirectory()) -> [SystemLocation] {
        func h(_ p: String) -> String { home + "/" + p }
        let c = SafetyClassifier(home: home)
        func loc(_ id: String, _ title: String, _ group: SystemLocation.Group, _ paths: [String], verdict: Verdict? = nil) -> SystemLocation {
            SystemLocation(id: id, title: title, group: group, paths: paths, verdict: verdict ?? c.classify(paths[0], isDirectory: true))
        }
        return [
            loc("user-caches", "App caches", .caches, [h("Library/Caches")]),
            loc("system-caches", "System-wide caches", .caches, ["/Library/Caches"]),
            loc("user-logs", "Logs and crash reports", .caches, [h("Library/Logs")]),
            loc("system-logs", "System-wide logs", .caches, ["/Library/Logs"]),
            loc("mail-downloads", "Mail attachment copies", .caches, [h("Library/Containers/com.apple.mail/Data/Library/Mail Downloads")]),
            loc("trash", "Trash", .caches, [h(".Trash")]),

            loc("derived-data", "Xcode build data (DerivedData)", .developer, [h("Library/Developer/Xcode/DerivedData")]),
            loc("device-support", "Xcode device support", .developer, ["iOS", "watchOS", "tvOS", "visionOS"].map { h("Library/Developer/Xcode/\($0) DeviceSupport") }),
            loc("archives", "Xcode archives", .developer, [h("Library/Developer/Xcode/Archives")]),
            loc("simulators", "Simulators", .developer, [h("Library/Developer/CoreSimulator/Devices")]),
            loc("sim-caches", "Simulator caches", .developer, [h("Library/Developer/CoreSimulator/Caches")]),
            loc("sim-runtimes", "Simulator runtimes", .developer, ["/Library/Developer/CoreSimulator"]),
            loc("pkg-caches", "Package manager caches (npm, Gradle, Cargo, Go…)", .developer,
                [h(".npm"), h(".cache"), h(".gradle/caches"), h(".m2/repository"), h(".cargo/registry"), h("go/pkg/mod"),
                 h(".cocoapods/repos"), h(".pnpm-store"), h(".bun/install/cache"), h(".yarn/berry/cache")]),
            loc("docker", "Docker disk image", .developer, [h("Library/Containers/com.docker.docker")]),
            loc("homebrew", "Homebrew", .developer, ["/opt/homebrew", "/usr/local/Cellar"]),

            loc("containers", "Sandboxed app data", .apps, [h("Library/Containers")]),
            loc("group-containers", "Shared app data", .apps, [h("Library/Group Containers")]),
            loc("app-support", "App support files", .apps, [h("Library/Application Support")]),
            loc("mail", "Mail", .apps, [h("Library/Mail")]),
            loc("messages", "Messages attachments", .apps, [h("Library/Messages/Attachments")]),
            loc("icloud", "iCloud Drive (downloaded files)", .apps, [h("Library/Mobile Documents")]),
            loc("cloud-storage", "Dropbox, Google Drive, OneDrive", .apps, [h("Library/CloudStorage")]),

            loc("ios-backups", "iPhone and iPad backups", .backups, [h("Library/Application Support/MobileSync/Backup")]),
            loc("updates", "Downloaded macOS updates", .backups, ["/Library/Updates"]),
            loc("install-data", "Leftover macOS upgrade files", .backups, ["/macOS Install Data"]),

            loc("temp", "Temporary files", .macOS, ["/private/var/folders", "/private/tmp", "/private/var/tmp"]),
            loc("sys-logs", "System logs and diagnostics", .macOS, ["/private/var/db/diagnostics", "/private/var/db/uuidtext", "/private/var/log"]),
            loc("var-db", "System databases", .macOS, ["/private/var/db"]),
            loc("spotlight", "Spotlight index", .macOS, ["/.Spotlight-V100"]),
            loc("doc-versions", "Document versions", .macOS, ["/.DocumentRevisions-V100"]),
            loc("assets", "macOS downloadable assets (voices, Apple Intelligence, fonts)", .macOS, ["/System/Library/AssetsV2", "/System/Library/Assets"],
                verdict: Verdict(.system, "macOS assets", "Language models, voices, dictionaries and fonts macOS downloads on demand. Turning features off (for example Apple Intelligence or extra Siri voices) lets macOS remove them.")),
        ]
    }
}
