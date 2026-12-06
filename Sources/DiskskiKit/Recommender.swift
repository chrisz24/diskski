import Foundation

/// Something the Clean Up list suggests removing.
public struct Recommendation: Identifiable, Sendable {
    public var id: String { path }
    public var path: String
    public var title: String
    public var size: Int64
    public var verdict: Verdict
    public var node: FileNode?
    /// Owned by root or another user: moving it needs a password in Finder, so Diskski can't do it alone.
    public var needsPassword: Bool
}

public enum Recommender {
    /// Smallest item Clean Up lists when it is found anywhere on disk (decimal, like the sizes shown).
    public static let minFindingSize: Int64 = 50_000_000
    /// Smallest known location (caches, logs…) Clean Up lists.
    public static let minLocationSize: Int64 = 1_000_000

    /// Walks a finished scan for things that are safe or worth reviewing, safest and then biggest first.
    /// Known catalog locations (caches, logs, DerivedData…) come first, then findings anywhere in the tree
    /// (node_modules, installers, leftovers…). Never lists the Trash, a System item, or something inside
    /// another listed item.
    public static func recommendations(root: FileNode, classifier: SafetyClassifier) -> [Recommendation] {
        var out: [String: Recommendation] = [:]

        for loc in SystemDataCatalog.locations(home: classifier.home) {
            for p in loc.paths {
                guard let n = root.node(at: p), n.size >= minLocationSize else { continue }
                let v = classifier.classify(p, isDirectory: true)
                guard v.canTrash, v.safety <= .review else { continue }
                out[p] = make(path: p, title: loc.paths.count > 1 ? "\(loc.title): \(n.name)" : loc.title, node: n, verdict: v)
            }
        }

        // Stop descending into a match so a folder isn't listed together with its own contents.
        root.walk { n in
            if n.size < minFindingSize { return false }
            let p = n.path
            if out[p] != nil { return false }
            if SafetyClassifier.isUnder(p, classifier.home + "/.Trash") { return false } // only Empty Trash removes these
            if n === root { return true }
            let v = classifier.classify(p, isDirectory: n.isDirectory)
            if v.safety == .system { return false }
            let suggested = v.canTrash && (v.suggest != nil || (v.safety == .safe && v.isSpecific && !n.isDirectory))
            if suggested {
                out[p] = make(path: p, title: title(for: p, name: n.name), node: n, verdict: v)
                return false
            }
            return true
        }

        // Drop anything inside another listed item (one pass over sorted paths).
        var kept: [Recommendation] = []
        var lastKept: String?
        for key in out.keys.sorted() {
            if let last = lastKept, SafetyClassifier.isUnder(key, last) { continue }
            kept.append(out[key]!)
            lastKept = key
        }
        return kept.sorted { ($0.verdict.safety, -$0.size) < ($1.verdict.safety, -$1.size) }
    }

    private static let genericNames: Set<String> = ["Cache", "Caches", "CacheStorage", "Code Cache", "GPUCache", "CachedData",
                                                    "ShaderCache", "GrShaderCache", "DawnCache", "DerivedData", "node_modules",
                                                    ".build", "target", ".next", ".gradle", "Pods", "Library"]

    /// "Caches" says nothing on its own: name the app or project that owns it ("Notion cache", "web · node_modules").
    static func title(for path: String, name: String) -> String {
        guard genericNames.contains(name) else { return name }
        let parts = path.split(separator: "/").map(String.init)
        for anchor in ["Containers", "Application Support", "Group Containers"] {
            if let i = parts.firstIndex(of: anchor), i + 1 < parts.count - 1 {
                var owner = parts[i + 1]
                if ["Google", "Microsoft", "BraveSoftware", "Mozilla"].contains(owner), i + 2 < parts.count - 1 { owner += " " + parts[i + 2] }
                if i + 3 < parts.count, parts[i + 2] == "Default" || parts[i + 3].hasPrefix("Profile") { owner += " (\(parts[i + 3]))" }
                return "\(owner) \(name.lowercased().contains("cache") ? "cache" : name)"
            }
        }
        // Inside a project: name the project folder.
        let project = parts.dropLast().last ?? name
        return "\(project) · \(name)"
    }

    private static func make(path: String, title: String, node: FileNode, verdict: Verdict) -> Recommendation {
        // Emptying a folder needs write access to it; moving an item needs write access to its parent.
        let target = verdict.action == .trashContents ? path : (path as NSString).deletingLastPathComponent
        return Recommendation(path: path, title: title, size: node.size, verdict: verdict, node: node,
                              needsPassword: access(target, W_OK) != 0)
    }

    /// The largest individual files in the scan, biggest first.
    public static func largestFiles(root: FileNode, limit: Int = 300) -> [FileNode] {
        var files: [FileNode] = []
        var floor: Int64 = 0
        root.walk { n in
            if n.size < floor { return false } // nothing below can beat the current cut-off
            if !n.isDirectory {
                files.append(n)
                if files.count >= limit * 2 {
                    files.sort { $0.size > $1.size }
                    files.removeLast(files.count - limit)
                    floor = files.last?.size ?? 0
                }
            }
            return true
        }
        files.sort { $0.size > $1.size }
        return Array(files.prefix(limit))
    }
}
