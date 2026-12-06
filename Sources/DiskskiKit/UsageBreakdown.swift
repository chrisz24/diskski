import Foundation

/// The Overview categories, in the order they're listed.
public enum CategoryID: String, CaseIterable, Sendable {
    case macOS, apps, documents, downloads, media, icloud, mail, developer, home, trash, systemData, otherVolumes, notMeasured
}

/// One slice of the disk on the Overview.
public struct UsageCategory: Identifiable, Sendable, Equatable {
    public var id: CategoryID
    public var name: String
    public var detail: String
    /// Bytes, or nil when it couldn't be determined (e.g. diskutil unreadable).
    public var size: Int64?
    /// Part of it couldn't be read, so the size is a lower bound.
    public var incomplete: Bool
    /// Folder to open in Browse, if there is one.
    public var browsePath: String?
}

/// A System Data catalog row with its measured size.
public struct MeasuredLocation: Identifiable, Sendable {
    public var location: SystemLocation
    /// Bytes, with locations nested inside other catalog rows subtracted (Docker isn't also counted in Containers).
    public var size: Int64
    public var parts: [Part]
    /// The Overview category that already counts these bytes, or nil when they're part of System Data.
    public var countedIn: CategoryID?
    public var id: String { location.id }
    public var incomplete: Bool { parts.contains(where: \.incomplete) }

    public struct Part: Sendable, Identifiable {
        public var path: String
        public var size: Int64
        public var incomplete: Bool
        public var node: FileNode
        public var id: String { path }
    }
}

/// Turns a scan plus the disk's own figures into the numbers every screen shows, so they always reconcile:
///
///     macOS + Σ(categories counted from the scan) + System Data + other volumes + not measured
///       = system volume + data volume + helper volumes + user volumes          (when the scan ≤ data volume)
///     System Data = Σ(System Data rows) + everything else + helper volumes
public struct UsageBreakdown: Sendable {
    public var categories: [UsageCategory]
    public var locations: [MeasuredLocation]
    /// Scanned bytes outside every category: the scanned part of System Data.
    public var systemDataScanned: Int64
    /// Scanned System Data not covered by any catalog row (other users, /Library, app settings…).
    public var everythingElse: Int64
    /// Hidden macOS volumes (Preboot, Recovery, VM, Update).
    public var helperVolumes: [APFSVolume]
    /// Data volume used minus what the scan saw (snapshots, purgeable, unreadable folders). Signed: negative
    /// means the scan counted more than the disk reports (APFS clones are counted once per copy). Nil if unknown.
    public var unmeasured: Int64?
    /// Whether per-volume figures (diskutil) were available.
    public var volumesKnown: Bool

    public var systemData: Int64 { systemDataScanned + helperVolumes.reduce(0) { $0 + $1.used } }
    public var inSystemData: [MeasuredLocation] { locations.filter { $0.countedIn == nil } }
    public var countedElsewhere: [MeasuredLocation] { locations.filter { $0.countedIn != nil } }
    /// How much more the scan counted than the data volume holds (0 when it didn't).
    public var overcount: Int64 { max(0, -(unmeasured ?? 0)) }

    public func category(_ id: CategoryID) -> UsageCategory? { categories.first { $0.id == id } }

    /// The home folder this breakdown was computed for.
    public var home: String

    /// Bytes of Safe items that fall inside System Data (not under another Overview category). Safe caches often
    /// sit inside rows rated Keep (an app's Caches inside its container), so the rating chips alone hide them.
    public func safeInSystemData(_ items: [(path: String, size: Int64, safety: Safety)]) -> Int64 {
        items.filter { $0.safety == .safe && Self.countedIn($0.path, home: home) == nil }.reduce(0) { $0 + $1.size }
    }

    /// The Overview category that already counts `path`, or nil when it's part of System Data.
    public static func countedIn(_ path: String, home: String) -> CategoryID? {
        for (id, paths) in categoryPaths(home: home) where paths.contains(where: { SafetyClassifier.isUnder(path, $0) }) { return id }
        if SafetyClassifier.isUnder(path, home) && !SafetyClassifier.isUnder(path, home + "/Library") { return .home }
        return nil
    }

    /// Paths that make up each category counted from the scan. `.home` is computed as the rest of the home folder.
    public static func categoryPaths(home: String) -> [(CategoryID, [String])] {
        func h(_ p: String) -> String { home + "/" + p }
        return [
            (.apps, ["/Applications", h("Applications")]),
            (.documents, [h("Documents"), h("Desktop")]),
            (.downloads, [h("Downloads")]),
            (.media, [h("Pictures"), h("Movies"), h("Music")]),
            (.icloud, [h("Library/Mobile Documents"), h("Library/CloudStorage")]),
            (.mail, [h("Library/Mail"), h("Library/Messages"), h("Library/Containers/com.apple.mail")]),
            (.developer, [h("Library/Developer"), "/Library/Developer"]),
            (.trash, [h(".Trash")]),
        ]
    }

    public static func compute(root: FileNode, disk: DiskInfo?, home: String) -> UsageBreakdown {
        func measure(_ paths: [String]) -> (size: Int64, incomplete: Bool) {
            var size: Int64 = 0
            var incomplete = false
            for p in paths {
                guard let n = root.node(at: p) else { continue }
                size += n.size
                incomplete = incomplete || n.isIncomplete
            }
            return (size, incomplete)
        }
        let defs = categoryPaths(home: home)
        var sizes: [CategoryID: (size: Int64, incomplete: Bool)] = [:]
        for (id, paths) in defs { sizes[id] = measure(paths) }

        // The rest of the home folder outside Library and the folders above.
        let homeNode = root.node(at: home)
        let homeOwned = [home + "/Documents", home + "/Desktop", home + "/Downloads", home + "/Pictures", home + "/Movies",
                         home + "/Music", home + "/.Trash", home + "/Applications", home + "/Library"]
        let homeRest = max(0, (homeNode?.size ?? 0) - measure(homeOwned).size)
        let homeRestIncomplete = homeNode?.children.contains { !homeOwned.contains($0.path) && $0.isIncomplete } ?? false
        sizes[.home] = (homeRest, homeRestIncomplete)

        let accounted = sizes.values.reduce(0) { $0 + $1.size }
        let systemDataScanned = max(0, root.size - accounted)

        // System Data catalog rows, nested rows subtracted, each tagged with the category that already counts it.
        let catalog = SystemDataCatalog.locations(home: home)
        let allPaths = catalog.flatMap { loc in loc.paths.map { (loc.id, $0) } }
        func countedIn(_ path: String) -> CategoryID? { Self.countedIn(path, home: home) }
        let locations: [MeasuredLocation] = catalog.compactMap { loc in
            var parts: [MeasuredLocation.Part] = []
            for p in loc.paths {
                guard let n = root.node(at: p) else { continue }
                var size = n.size
                for (otherID, q) in allPaths where otherID != loc.id && q.hasPrefix(p + "/") {
                    size -= root.node(at: q)?.size ?? 0
                }
                parts.append(.init(path: p, size: max(0, size), incomplete: n.isIncomplete, node: n))
            }
            guard !parts.isEmpty else { return nil }
            return MeasuredLocation(location: loc, size: parts.reduce(0) { $0 + $1.size }, parts: parts, countedIn: countedIn(loc.paths[0]))
        }
        let inScope = locations.filter { $0.countedIn == nil }.reduce(0) { $0 + $1.size }
        let everythingElse = max(0, systemDataScanned - inScope)

        let volumesKnown = disk?.dataVolume != nil
        let helpers = volumesKnown ? disk!.helperVolumes : []
        let unmeasured = disk?.dataVolume.map { $0.used - root.size }
        let userVolumes = disk?.userVolumes.reduce(0) { $0 + $1.used } ?? 0

        func cat(_ id: CategoryID, _ name: String, _ detail: String, browse: String?) -> UsageCategory {
            UsageCategory(id: id, name: name, detail: detail, size: sizes[id]?.size, incomplete: sizes[id]?.incomplete ?? false, browsePath: browse)
        }
        let categories = [
            UsageCategory(id: .macOS, name: "macOS", detail: "The sealed, read-only system. It can't be shrunk.",
                          size: disk?.systemVolume?.used, incomplete: false, browsePath: nil),
            cat(.apps, "Applications", "Apps in /Applications and ~/Applications.", browse: "/Applications"),
            cat(.documents, "Documents & Desktop", "Your documents.", browse: home + "/Documents"),
            cat(.downloads, "Downloads", "Installers and files you downloaded.", browse: home + "/Downloads"),
            cat(.media, "Photos, Movies & Music", "Pictures, Movies and Music folders.", browse: home + "/Pictures"),
            cat(.icloud, "iCloud & cloud drives", "Downloaded copies of iCloud Drive, Dropbox and Google Drive files.", browse: home + "/Library/Mobile Documents"),
            cat(.mail, "Mail & Messages", "Mail and Messages databases and attachments.", browse: home + "/Library/Messages"),
            cat(.developer, "Developer", "Xcode, simulators and build data.", browse: home + "/Library/Developer"),
            cat(.home, "Projects & hidden folders in Home", "Everything else in your home folder outside Library: code, tool caches, hidden folders.", browse: home),
            cat(.trash, "Trash", "Space you get back by emptying the Trash.", browse: home + "/.Trash"),
            UsageCategory(id: .systemData, name: "System Data", detail: "Caches, logs, app data and settings, and macOS's hidden volumes.",
                          size: systemDataScanned + helpers.reduce(0) { $0 + $1.used }, incomplete: root.isIncomplete, browsePath: nil),
            UsageCategory(id: .otherVolumes, name: "Other volumes", detail: "Volumes you added that share this disk.",
                          size: volumesKnown ? userVolumes : nil, incomplete: false, browsePath: "/Volumes"),
            UsageCategory(id: .notMeasured, name: "Not measured", detail: "Time Machine snapshots, purgeable space and folders Diskski can't read.",
                          size: unmeasured.map { max(0, $0) }, incomplete: false, browsePath: nil),
        ]
        return UsageBreakdown(categories: categories, locations: locations, systemDataScanned: systemDataScanned,
                              everythingElse: everythingElse, helperVolumes: helpers, unmeasured: unmeasured, volumesKnown: volumesKnown, home: home)
    }
}
