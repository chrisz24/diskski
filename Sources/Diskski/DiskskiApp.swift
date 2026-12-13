import SwiftUI
import AppKit
import DiskskiKit

@main
struct DiskskiApp: App {
    @StateObject private var updates = AppUpdater()
    @State private var model = AppModel()

    init() {
        #if DEBUG || DISKSKI_DIAGNOSTICS
        _ = CaptureRunner.launchedAt
        // `Diskski --report [path]` prints the Clean Up list as text and exits (for auditing the rules).
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--report") {
            let path = args.count > i + 1 ? args[i + 1] : DiskScanner.dataVolume
            let started = Date()
            let root = DiskScanner.scan(path: path)
            let classifier = SafetyClassifier(apps: InstalledApps(fallback: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }))
            FileHandle.standardError.write(Data(String(format: "# scanned %@ in %.1f s: %d files, %@, %d unreadable, Full Disk Access %@\n",
                                                       path, Date().timeIntervalSince(started), root.fileCount, root.size.formattedBytes,
                                                       root.unreadableCount, FullDiskAccess.isGranted ? "on" : "off").utf8))
            for r in Recommender.recommendations(root: root, classifier: classifier) {
                print("\(r.verdict.safety.shortLabel)\t\(r.size.formattedBytes)\t\(r.verdict.kind)\t\(r.path)\(r.needsPassword ? "\t(needs password)" : "")")
            }
            exit(0)
        }
        #endif
    }

    var body: some Scene {
        Window("Diskski", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 600)
                .task {
                    WindowPlacement.bringOnScreen()
                    #if DEBUG || DISKSKI_DIAGNOSTICS
                    if CaptureRunner.directory != nil { await CaptureRunner.run(model: model); return }
                    #endif
                    updates.start(model: model)
                    await model.launch()
                }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.refreshFullDiskAccess()
                }
        }
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updates.check() }
                    .disabled(!updates.canCheck || model.busy)
            }
            CommandGroup(replacing: .undoRedo) {
                Button(model.lastMove.isEmpty ? "Undo" : "Undo Move to Trash") { Task { await model.undoLastMove() } }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(model.lastMove.isEmpty || model.actionBlocker != nil)
            }
            CommandGroup(after: .newItem) {
                Button("Scan Mac") { model.startScan() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(!model.canScan)
            }
            CommandGroup(replacing: .sidebar) {
                ForEach(Array(SidebarSection.allCases.enumerated()), id: \.element) { i, s in
                    Button(s.title) { model.section = s }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: .command)
                }
            }
        }
        Settings { UpdateSettings(updates: updates) }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(selection: $model.section) {
                ForEach(SidebarSection.allCases) { s in
                    Label(s.title, systemImage: s.symbol)
                        .badge(badge(for: s))
                        .tag(s)
                        .accessibilityLabel(badgeLabel(for: s))
                }
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 210)
            .safeAreaInset(edge: .bottom) { sidebarFooter }
        } detail: {
            // The banner floats over the content. Anything that changes the detail's height while the lists update
            // (a stack row, a safe-area inset) pushed the whole window content under the title bar, so it doesn't.
            // Success banners leave by themselves after 15 s; Undo stays in the Edit menu.
            VStack(spacing: 0) {
                RescanStrip()
                detail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .top) {
                if let banner = model.banner {
                    BannerView(banner: banner)
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                        .task(id: banner.id) {
                            guard banner.kind == .success || banner.kind == .info else { return }
                            try? await Task.sleep(for: .seconds(15))
                            if model.banner?.id == banner.id { model.banner = nil }
                        }
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if model.scanning {
                    Button { model.cancelScan() } label: { Label("Stop Scan", systemImage: "stop.circle") }
                        .help("Stop scanning")
                } else {
                    Button { model.startScan() } label: { Label(model.root == nil ? "Scan" : "Rescan", systemImage: "arrow.clockwise") }
                        .help(model.busy ? "Wait for the current action to finish" : "Scan the whole disk again (⌘R)")
                        .disabled(!model.canScan)
                }
            }
        }
    }

    private func badge(for s: SidebarSection) -> Text? {
        guard s == .cleanup, model.reclaimableSafe > 0 else { return nil }
        return Text(model.reclaimableSafe.formattedBytes)
    }

    private func badgeLabel(for s: SidebarSection) -> String {
        guard s == .cleanup, model.reclaimableSafe > 0 else { return s.title }
        return "\(s.title), \(model.reclaimableSafe.formattedBytes) safe to free"
    }

    @ViewBuilder
    private var detail: some View {
        switch model.section {
        case .overview: OverviewView()
        case .cleanup: CleanUpView()
        case .systemData: SystemDataView()
        case .browse: BrowseView()
        case .largeFiles: LargeFilesView()
        }
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let d = model.disk {
                ProgressView(value: Double(d.used), total: Double(max(d.total, 1)))
                    .tint(Double(d.available) / Double(max(d.total, 1)) < 0.1 ? .red : .accentColor)
                    .accessibilityLabel("Disk used")
                Text("\(d.available.formattedBytes) free").font(.caption).foregroundStyle(.secondary)
            }
            if model.scanning, let p = model.progress {
                Text("Scanning… \(p.bytes.formattedBytes)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            if !model.hasFullDiskAccess {
                Button { model.openFullDiskAccessSettings() } label: {
                    Label("Full Disk Access off", systemImage: "exclamationmark.lock").font(.caption)
                }
                .buttonStyle(.link)
            }
        }
        .padding(12)
    }
}

/// A restored window can sit off every screen after a display change (common on a headless Mac mini).
@MainActor
enum WindowPlacement {
    static func bringOnScreen() {
        for window in NSApp.windows where window.canBecomeMain {
            let visible = NSScreen.screens.contains { $0.visibleFrame.intersects(window.frame) }
            if !visible { window.center() }
        }
    }
}
