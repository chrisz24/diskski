import Foundation
import AppKit
import Observation
import os
import DiskskiKit

enum SidebarSection: String, Hashable, CaseIterable, Identifiable {
    case overview, cleanup, systemData, browse, largeFiles
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .cleanup: "Clean Up"
        case .systemData: "System Data"
        case .browse: "Browse"
        case .largeFiles: "Large Files"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "internaldrive"
        case .cleanup: "sparkles"
        case .systemData: "gearshape.2"
        case .browse: "folder"
        case .largeFiles: "doc.badge.ellipsis"
        }
    }
}

/// Large Files' safety filter.
enum SafetyFilter: String, CaseIterable, Identifiable {
    case all = "All", removable = "Safe & Review", safe = "Safe", review = "Review", keep = "Keep"
    var id: String { rawValue }

    func matches(_ s: Safety) -> Bool {
        switch self {
        case .all: true
        case .removable: s <= .review
        case .safe: s == .safe
        case .review: s == .review
        case .keep: s == .keep
        }
    }
}

@Observable
@MainActor
final class AppModel {
    var section: SidebarSection = .overview
    private(set) var disk: DiskInfo?
    private(set) var snapshots: [String] = []
    var hasFullDiskAccess = FullDiskAccess.isGranted

    // Scan
    private(set) var root: FileNode?
    private(set) var scanning = false
    private(set) var progress: ScanProgress?
    private(set) var lastScan: Date?
    private(set) var scanDuration: TimeInterval?
    /// The results on screen come from the saved last scan (a fresh one may be running).
    private(set) var showingCachedResults = false

    // Results derived from the tree
    private(set) var recommendations: [Recommendation] = []
    private(set) var largestFiles: [FileNode] = []
    private(set) var breakdown: UsageBreakdown?
    /// Bumped whenever the tree changes, so views showing node sizes refresh.
    private(set) var treeVersion = 0

    // Actions
    /// A move, empty or undo is running. Other changes wait.
    private(set) var busy = false
    private(set) var busyText = ""
    var banner: Banner?
    /// What the last move put in the Trash, for Undo (kept after the banner goes away; cleared by Empty Trash).
    private(set) var lastMove: [Cleaner.Outcome.Moved] = []

    // Per-screen view state lives here so the capture mode (and later, state restoration) can set it.
    var cleanupSelection = Set<String>()
    var expandedLocation: String?
    var browseFolder: FileNode? { didSet { refreshBrowseChildren() } }
    /// The current folder's children, republished whenever the folder or the tree changes (FileNode isn't observable).
    private(set) var browseChildren: [FileNode] = []
    var browseSelection = Set<FileNode.ID>()
    private(set) var backStack: [FileNode] = []
    private(set) var forwardStack: [FileNode] = []
    var largeFileSelection = Set<FileNode.ID>()
    var largeFilesFilter: SafetyFilter = .removable

    private(set) var classifier = SafetyClassifier()
    // A lookup cache written while views render: must not be observed, or SwiftUI sees state change mid-update.
    @ObservationIgnored private var verdictCache: [ObjectIdentifier: Verdict] = [:]
    @ObservationIgnored private var control: ScanControl?
    let home = NSHomeDirectory()
    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "diskski", category: "scan")

    struct Banner: Identifiable {
        enum Kind { case success, partial, error, info }
        let id = UUID()
        var kind: Kind
        var headline: String
        /// A quieter second line.
        var detail: String? = nil
        var details: [String] = []
        /// How many items failed (details may list only the first 20).
        var failureCount = 0
        /// What the last move put in the Trash, for Undo.
        var undo: [Cleaner.Outcome.Moved] = []
        var offerEmptyTrash = false
    }

    init() {
        Task { await refreshDisk() }
    }

    func refreshFullDiskAccess() { hasFullDiskAccess = FullDiskAccess.isGranted }

    // MARK: - Disk & scan

    func refreshDisk() async {
        let (info, snaps) = await Task.detached(priority: .userInitiated) { (DiskInfo.load(), LocalSnapshots.list()) }.value
        disk = info
        snapshots = snaps
        rebuildBreakdown()
    }

    /// Shows the last saved scan right away (if any), then scans again in the background.
    func launch() async {
        if root == nil, let cached = await Task.detached(priority: .userInitiated, operation: { ScanCache.load() }).value {
            busy = true
            busyText = "Loading the last scan"
            await install(tree: cached.root, scannedAt: cached.scannedAt, duration: nil, apps: nil)
            busy = false
            showingCachedResults = true
        }
        startScan()
    }

    var canScan: Bool { !scanning && !busy }

    func startScan() {
        guard canScan else { return }
        scanning = true
        progress = nil
        let control = ScanControl()
        self.control = control
        let started = Date()

        Task {
            let poll = Task { @MainActor in
                while !Task.isCancelled {
                    self.progress = control.progress
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            // Installed apps are gathered alongside the scan, not before it.
            async let appsTask = Task.detached(priority: .userInitiated) {
                InstalledApps(fallback: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil })
            }.value
            let tree = await Task.detached(priority: .userInitiated) {
                let tree = DiskScanner.scan(path: DiskScanner.dataVolume, options: ScanOptions(), control: control)
                // Saved here, before the tree reaches the main actor, so no edit can race the save (~100 ms).
                if !control.isCancelled { try? ScanCache.save(tree, scannedAt: Date()) }
                return tree
            }.value
            let apps = await appsTask
            poll.cancel()
            defer { scanning = false }
            guard !control.isCancelled else { return }
            let duration = Date().timeIntervalSince(started)
            Self.log.info("scan: \(String(format: "%.1f", duration)) s, \(tree.fileCount) files, \(tree.size) bytes, \(tree.unreadableCount) unreadable, FDA \(FullDiskAccess.isGranted)")
            await install(tree: tree, scannedAt: Date(), duration: duration, apps: apps)
            showingCachedResults = false
        }
    }

    func cancelScan() { control?.cancel() }

    private func install(tree: FileNode, scannedAt: Date, duration: TimeInterval?, apps: InstalledApps?) async {
        if let apps {
            classifier = SafetyClassifier(home: home, apps: apps)
            // Look up every bundle-id-shaped folder now, off the main thread, so lists never wait on Launch Services.
            let names = [home + "/Library/Containers", home + "/Library/Caches", home + "/Library/Application Support",
                         home + "/Library/HTTPStorages", home + "/Library/WebKit", home + "/Library/Saved Application State"]
                .compactMap { tree.node(at: $0) }
                .flatMap { $0.children.map { $0.name.replacingOccurrences(of: ".savedState", with: "") } }
            await Task.detached(priority: .userInitiated) { apps.prewarm(names) }.value
        }
        let old = OldTree(root: root, folder: browseFolder, files: largestFiles)
        let browsePath = browseFolder?.path ?? home
        root = tree
        lastScan = scannedAt
        scanDuration = duration
        browseFolder = tree.node(at: browsePath) ?? tree.node(at: home) ?? tree
        browseSelection = []
        backStack = []
        forwardStack = []
        largeFileSelection = []
        await rebuildResults()
        // Release the previous tree (possibly a million nodes) off the main thread.
        Task.detached(priority: .background) { old.drop() }
    }

    private struct OldTree: Sendable {
        let root: FileNode?
        let folder: FileNode?
        let files: [FileNode]
        func drop() {}
    }

    /// Recommendations, large files and the breakdown, computed off the main thread from the current tree.
    private func rebuildResults() async {
        guard let root else { return }
        let classifier = classifier
        let home = home
        let disk = disk
        let (recs, files, breakdown) = await Task.detached(priority: .userInitiated) {
            (Recommender.recommendations(root: root, classifier: classifier),
             Recommender.largestFiles(root: root, limit: 300),
             UsageBreakdown.compute(root: root, disk: disk, home: home))
        }.value
        recommendations = recs
        largestFiles = files
        self.breakdown = breakdown
        cleanupSelection.formIntersection(recs.map(\.id))
        verdictCache = [:]
        treeVersion += 1
        refreshBrowseChildren()
    }

    private func rebuildBreakdown() {
        guard let root else { return }
        breakdown = UsageBreakdown.compute(root: root, disk: disk, home: home)
    }

    private func refreshBrowseChildren() { browseChildren = browseFolder?.children ?? [] }

    /// Safe items Diskski can remove now that are part of System Data (not counted under another category).
    var safeInSystemData: Int64 {
        guard let b = breakdown else { return 0 }
        return b.safeInSystemData(recommendations.filter { !$0.needsPassword }.map { ($0.path, $0.size, $0.verdict.safety) })
    }

    // MARK: - Safety

    func verdict(for node: FileNode) -> Verdict {
        let key = ObjectIdentifier(node)
        if let v = verdictCache[key] { return v }
        let v = classifier.classify(node.path, isDirectory: node.isDirectory)
        verdictCache[key] = v
        return v
    }

    /// Safe items Diskski can move on its own (not ones that need a password).
    var reclaimableSafe: Int64 {
        recommendations.filter { $0.verdict.safety == .safe && !$0.needsPassword }.reduce(0) { $0 + $1.size }
    }
    var reviewTotal: Int64 { recommendations.filter { $0.verdict.safety == .review }.reduce(0) { $0 + $1.size } }
    var trashSize: Int64 { breakdown?.category(.trash)?.size ?? 0 }

    /// Why a move can't start right now, or nil when it can.
    var actionBlocker: String? {
        if busy { return "Wait until “\(busyText)” finishes." }
        if scanning { return "Wait for the scan to finish — sizes are being updated." }
        return nil
    }

    // MARK: - Actions

    func trash(_ nodes: [FileNode]) async {
        guard actionBlocker == nil, !nodes.isEmpty else { return }
        busy = true
        busyText = "Moving to Trash"
        defer { busy = false }
        let cleaner = Cleaner(classifier: classifier)
        var moved: [Cleaner.Outcome.Moved] = []
        var failures: [Cleaner.Outcome.Failure] = []
        var bytesBefore: Int64 = 0
        var bytesAfter: Int64 = 0
        for (i, node) in nodes.enumerated() {
            busyText = nodes.count > 1 ? "Moving \(i + 1) of \(nodes.count)" : "Moving to Trash"
            let v = verdict(for: node)
            let path = node.path
            bytesBefore += node.size
            if v.action == .trashContents {
                let out = await Task.detached { cleaner.trashContents(of: path) }.value
                moved += out.moved
                failures += out.failures
                // Some items may have been skipped (in use, root-owned): measure what is left.
                let fresh = await Task.detached { DiskScanner.scan(path: path) }.value
                node.replaceContents(with: fresh)
                bytesAfter += node.size
            } else {
                let out = await Task.detached { cleaner.trash(path) }.value
                moved += out.moved
                failures += out.failures
                if out.moved.isEmpty { bytesAfter += node.size } else { node.parent?.removeChild(node) }
            }
        }
        await remeasure(home + "/.Trash")
        clearSelectionsOfRemovedNodes()
        await rebuildResults()
        await refreshDisk()
        lastMove = moved
        announce(movedBytes: max(0, bytesBefore - bytesAfter), count: moved.count, failures: failures, undo: moved)
    }

    /// Puts the last moved items back.
    func undoLastMove() async {
        let items = lastMove
        guard !items.isEmpty, actionBlocker == nil else { return }
        lastMove = []
        busy = true
        busyText = "Putting back"
        defer { busy = false }
        let cleaner = Cleaner(classifier: classifier)
        let out = await Task.detached { cleaner.putBack(items) }.value
        // Re-measure the folders things went back into, and the Trash.
        for p in Set(items.map { ($0.from as NSString).deletingLastPathComponent }) { await remeasure(p) }
        await remeasure(home + "/.Trash")
        await rebuildResults()
        await refreshDisk()
        let n = out.moved.count
        banner = out.failures.isEmpty
            ? Banner(kind: .success, headline: "Put \(n) item\(n == 1 ? "" : "s") back where \(n == 1 ? "it was" : "they were")")
            : Banner(kind: .partial, headline: "Put \(n) back", detail: "\(out.failures.count) couldn't be put back.",
                     details: failureLines(out.failures), failureCount: out.failures.count)
        post(banner, important: !out.failures.isEmpty)
    }

    func emptyTrash() async {
        guard actionBlocker == nil else { return }
        busy = true
        busyText = "Emptying the Trash"
        defer { busy = false }
        let cleaner = Cleaner(classifier: classifier)
        let freeBefore = disk?.available ?? 0
        let inTrash = trashSize
        let out = await Task.detached { cleaner.emptyTrash() }.value
        lastMove = [] // nothing left in the Trash to put back
        await remeasure(home + "/.Trash")
        await rebuildResults()
        await refreshDisk()
        // Report what the disk actually gained: local snapshots can keep deleted files' blocks for a while.
        let gained = max(0, (disk?.available ?? 0) - freeBefore)
        var detail: String? = nil
        if gained < inTrash * 9 / 10 && !snapshots.isEmpty {
            detail = "Up to \((inTrash - gained).formattedBytes) more is held by \(snapshots.count) Time Machine local snapshot\(snapshots.count == 1 ? "" : "s") until macOS removes them, usually within 24 hours."
        }
        let headline = "Emptied the Trash: \(gained.formattedBytes) more is free now"
        if out.failures.isEmpty {
            banner = Banner(kind: .success, headline: headline, detail: detail)
        } else {
            let n = out.failures.count
            banner = Banner(kind: .partial, headline: headline, detail: "\(n) item\(n == 1 ? "" : "s") couldn't be deleted." + (detail.map { " " + $0 } ?? ""),
                            details: failureLines(out.failures), failureCount: n)
        }
        post(banner, important: !out.failures.isEmpty)
    }

    private func announce(movedBytes: Int64, count: Int, failures: [Cleaner.Outcome.Failure], undo: [Cleaner.Outcome.Moved]) {
        let n = failures.count
        let failed = "\(n) item\(n == 1 ? "" : "s") couldn't be moved."
        if failures.isEmpty {
            banner = Banner(kind: .success, headline: "\(movedBytes.formattedBytes) moved to the Trash",
                            detail: "Empty the Trash to free the space, or Undo to put it back.", undo: undo, offerEmptyTrash: true)
        } else if count > 0 {
            banner = Banner(kind: .partial, headline: "\(movedBytes.formattedBytes) moved to the Trash", detail: failed,
                            details: failureLines(failures), failureCount: n, undo: undo, offerEmptyTrash: true)
        } else {
            banner = Banner(kind: .error, headline: "Nothing was moved", detail: failed, details: failureLines(failures), failureCount: n)
        }
        post(banner, important: !failures.isEmpty)
    }

    private func post(_ banner: Banner?, important: Bool = false) {
        guard let banner else { return }
        var announcement = AttributedString([banner.headline, banner.detail].compactMap { $0 }.joined(separator: ". "))
        if important { announcement.accessibilitySpeechAnnouncementPriority = .high }
        AccessibilityNotification.Announcement(announcement).post()
    }

    /// Rescans one folder and swaps it into the tree.
    private func remeasure(_ path: String) async {
        guard let node = root?.node(at: path), node.isDirectory else { return }
        let fresh = await Task.detached { DiskScanner.scan(path: path) }.value
        node.replaceContents(with: fresh)
    }

    /// Drops selections and the Browse folder if what they point at left the tree.
    private func clearSelectionsOfRemovedNodes() {
        if let folder = browseFolder, folder !== root, !(root.map { folder.lineage.first === $0 } ?? false) {
            browseFolder = root?.node(at: home) ?? root
        }
        backStack.removeAll { $0.lineage.first !== root }
        forwardStack.removeAll { $0.lineage.first !== root }
        browseSelection = []
        largeFileSelection = []
    }

    private func failureLines(_ failures: [Cleaner.Outcome.Failure]) -> [String] {
        failures.prefix(20).map { "\(($0.path as NSString).lastPathComponent): \($0.reason)" }
    }

    // MARK: - Navigation & helpers

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        banner = Banner(kind: .info, headline: "Copied “\(text)”", detail: "Paste it into Terminal to run it.")
    }

    func open(_ url: URL) { NSWorkspace.shared.open(url) }

    func openFullDiskAccessSettings() { NSWorkspace.shared.open(FullDiskAccess.settingsURL) }

    /// Opens Browse at `path` (its folder, with the item selected when it's a file).
    func browse(_ path: String) {
        guard let root, let node = root.node(at: path) else { return }
        if node.isDirectory {
            show(folder: node)
        } else if let parent = node.parent {
            show(folder: parent)
            browseSelection = [node.id]
        }
        section = .browse
    }

    func show(folder: FileNode) {
        guard folder !== browseFolder else { return }
        if let current = browseFolder { backStack.append(current) }
        forwardStack = []
        browseFolder = folder
        browseSelection = []
    }

    func goBack() {
        guard let prev = backStack.popLast() else { return }
        if let current = browseFolder { forwardStack.append(current) }
        browseFolder = prev
        browseSelection = []
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        if let current = browseFolder { backStack.append(current) }
        browseFolder = next
        browseSelection = []
    }

    func goUp() {
        guard let child = browseFolder, let parent = child.parent else { return }
        show(folder: parent)
        browseSelection = [child.id]
    }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    /// `/Users/me/x` → `~/x` (only a leading home folder).
    func tildePath(_ p: String) -> String {
        if p == home { return "~" }
        return p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
    }
}

extension Int64 {
    var formattedBytes: String { self == 0 ? "0 bytes" : formatted(.byteCount(style: .file)) }
}

extension Optional where Wrapped == Int64 {
    var formattedBytes: String { map(\.formattedBytes) ?? "Unknown" }
}
