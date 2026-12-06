import Foundation
import Synchronization

/// Installed apps, gathered from the usual app folders, for leftover detection.
///
/// Apps elsewhere (other disks, Setapp, ~/Downloads) are found through `fallback`, which the app wires to
/// Launch Services; tests leave it off so results don't depend on the machine.
public final class InstalledApps: AppCatalog, Sendable {
    private let ids: Set<String>
    private let cache = Mutex([String: Bool]())
    private let fallback: @Sendable (String) -> Bool

    public static let defaultRoots = ["/Applications", NSHomeDirectory() + "/Applications", "/System/Applications",
                                      "/System/Library/CoreServices", "/Library/Application Support", "/opt/homebrew/Caskroom"]

    /// Scans `searchRoots` for app bundles and the helpers and extensions inside them.
    public convenience init(searchRoots: [String] = InstalledApps.defaultRoots, fallback: @escaping @Sendable (String) -> Bool = { _ in false }) {
        self.init(bundleIDs: Self.collectBundleIDs(searchRoots), fallback: fallback)
    }

    public init(bundleIDs: Set<String>, fallback: @escaping @Sendable (String) -> Bool = { _ in false }) {
        ids = Set(bundleIDs.map { $0.lowercased() })
        self.fallback = fallback
    }

    public func isInstalled(bundleID: String) -> Bool {
        let key = bundleID.lowercased()
        if let hit = cache.withLock({ $0[key] }) { return hit }
        var result = ids.contains(key)
        // com.vendor.app.ShareExtension / com.vendor.app.helper belong to com.vendor.app.
        var parts = key.split(separator: ".")
        while !result && parts.count > 3 {
            parts.removeLast()
            result = ids.contains(parts.joined(separator: "."))
        }
        if !result { result = fallback(bundleID) }
        cache.withLock { $0[key] = result }
        return result
    }

    /// Looks the names up now (off the main thread), so later lookups from the UI hit the cache.
    public func prewarm(_ bundleIDs: some Sequence<String>) {
        for id in bundleIDs where SafetyClassifier.looksLikeBundleID(id) { _ = isInstalled(bundleID: id) }
    }

    private static func collectBundleIDs(_ roots: [String]) -> Set<String> {
        var found = Set<String>()
        let fm = FileManager.default
        let bundleExtensions: Set<String> = ["app", "appex", "framework", "xpc", "prefPane", "plugin", "bundle"]
        for root in roots {
            guard let e = fm.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil,
                                        options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in e {
                if e.level > 4 { e.skipDescendants(); continue }
                let ext = url.pathExtension
                guard bundleExtensions.contains(ext) else { continue }
                if let id = Bundle(url: url)?.bundleIdentifier { found.insert(id.lowercased()) }
                guard ext == "app" else { continue }
                // Helpers and extensions inside the app (their containers are named after them).
                for sub in ["Contents/PlugIns", "Contents/Library/LoginItems", "Contents/XPCServices", "Contents/Library/LaunchServices", "Contents/Helpers", "Contents/Frameworks"] {
                    for item in (try? fm.contentsOfDirectory(at: url.appendingPathComponent(sub), includingPropertiesForKeys: nil)) ?? [] {
                        if let id = Bundle(url: item)?.bundleIdentifier { found.insert(id.lowercased()) }
                    }
                }
                e.skipDescendants()
            }
        }
        return found
    }
}
