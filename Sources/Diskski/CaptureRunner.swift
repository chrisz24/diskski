import AppKit
import SwiftUI
import DiskskiKit
import ScreenCaptureKit

/// `Diskski --capture DIR`: scans once, then steps through every screen in light and dark mode, saving the
/// window as `mac-<screen>-<mode>.png`, writes `feel.md` with measured timings, and quits. Used by the UI
/// council so every round captures the same screens the same way, without Screen Recording permission
/// (the app renders its own window).
@MainActor
enum CaptureRunner {
    static var directory: URL? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--capture"), args.count > i + 1 else { return nil }
        return URL(fileURLWithPath: args[i + 1])
    }()

    static let launchedAt = Date()

    static func run(model: AppModel) async {
        guard let dir = directory else { return }
        NSSetUncaughtExceptionHandler { e in
            FileHandle.standardError.write(Data("capture: uncaught \(e.name.rawValue): \(e.reason ?? "")\n\(e.callStackSymbols.prefix(25).joined(separator: "\n"))\n".utf8))
        }
        signal(SIGTRAP) { _ in
            FileHandle.standardError.write(Data(("capture: SIGTRAP\n" + Thread.callStackSymbols.prefix(40).joined(separator: "\n") + "\n").utf8))
            exit(133)
        }
        signal(SIGABRT) { _ in
            FileHandle.standardError.write(Data(("capture: SIGABRT\n" + Thread.callStackSymbols.prefix(40).joined(separator: "\n") + "\n").utf8))
            exit(134)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var feel: [String] = ["# Feel (measured by `Diskski --capture`)", "", "Device: Mac mini (Apple silicon), release build, window 1200×780.", ""]
        try? await Task.sleep(for: .milliseconds(600))
        guard let window = NSApp.windows.first(where: { $0.contentView != nil && $0.canBecomeMain }) else {
            FileHandle.standardError.write(Data("capture: no window\n".utf8))
            NSApp.terminate(nil)
            return
        }
        window.makeKeyAndOrderFront(nil)
        feel.append("- Launch to first window: \(ms(Date().timeIntervalSince(launchedAt))) ms")
        window.setContentSize(NSSize(width: 1200, height: 780))
        window.center()

        // A sample installer so the capture can show a real move and Undo without touching the owner's files.
        let sample = model.home + "/Downloads/diskski-capture-sample.dmg"
        if !FileManager.default.fileExists(atPath: sample) {
            var bytes = [UInt8](repeating: 0, count: 60_000_000)
            for i in stride(from: 0, to: bytes.count, by: 4096) { bytes[i] = UInt8.random(in: 0...255) }
            FileManager.default.createFile(atPath: sample, contents: Data(bytes))
        }

        // First-run state (nothing on screen yet), then wait for the scan.
        let scanStart = Date()
        if !model.scanning { model.startScan() }
        try? await Task.sleep(for: .seconds(2))
        NSApp.appearance = NSAppearance(named: .aqua)
        await snap(window, dir, "scanning", "light")
        while model.scanning { try? await Task.sleep(for: .milliseconds(250)) }
        feel.append("- First full-disk scan (\(model.root?.fileCount.formatted() ?? "?") files): \(String(format: "%.1f", Date().timeIntervalSince(scanStart))) s, with a live counter (files, bytes, current path, Stop) from the first frame, updating every 200 ms")
        try? await Task.sleep(for: .seconds(1))

        // Later launches: the saved scan loads before the first frame, then a rescan runs behind it.
        if let root = model.root {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("diskski-capture-cache.bin")
            try? ScanCache.save(root, scannedAt: Date(), to: tmp)
            let clock = ContinuousClock()
            var loaded: ScanCache.Snapshot?
            let t = clock.measure { loaded = ScanCache.load(from: tmp) }
            feel.append("- Later launches: the last scan (\(root.fileCount.formatted()) files) loads from disk in \(t.formatted(.units(allowed: [.milliseconds], width: .abbreviated))) and is on screen at once; the rescan runs behind it with a strip “Showing results from … Checking again…” and Stop\(loaded == nil ? " (cache load FAILED)" : "")")
            try? FileManager.default.removeItem(at: tmp)
        }

        let clock = ContinuousClock()
        model.section = .cleanup
        var t = await clock.measure { await Task.yield() }
        feel.append("- Sidebar section switch (Overview → Clean Up): \(t.formatted(.units(allowed: [.milliseconds], width: .abbreviated))) to the next frame")
        model.section = .browse
        if let lib = model.root?.node(at: model.home + "/Library") {
            t = await clock.measure { model.show(folder: lib); await Task.yield() }
            feel.append("- Browse: opening ~/Library (\(lib.children.count) folders, sorted table): \(t.formatted(.units(allowed: [.milliseconds], width: .abbreviated))) to the next frame; back (⌘[) the same")
            model.goBack()
        }
        feel.append("- Move to Trash runs off the main thread with a “Moving 1 of N…” state in the bottom bar; the list animates rows out, the banner slides in with Undo and Empty Trash, and every total is re-measured (the Trash too).")
        feel.append("- Keyboard: ⌘1–5 sections, ⌘R rescan, ⌘[ ⌘] ⌘↑ in Browse, Return/double-click opens a folder, ⌘⌫ Move to Trash in Clean Up, ⌘A Select All Safe, ⌘Z Undo after a move.")

        for mode in ["light", "dark"] {
            NSApp.appearance = NSAppearance(named: mode == "light" ? .aqua : .darkAqua)
            reset(model)
            model.section = .overview
            await snap(window, dir, "overview", mode)

            reset(model)
            model.section = .cleanup
            await snap(window, dir, "cleanup", mode)
            let safe = model.recommendations.filter { $0.verdict.safety == .safe && !$0.needsPassword }.prefix(2).map(\.id)
            let review = model.recommendations.filter { $0.verdict.safety == .review }.prefix(1).map(\.id)
            model.cleanupSelection = Set(safe + review)
            await snap(window, dir, "cleanup-selected", mode)

            reset(model)
            model.section = .systemData
            await snap(window, dir, "systemdata", mode)
            model.expandedLocation = "user-caches"
            await snap(window, dir, "systemdata-expanded", mode)

            reset(model)
            model.section = .browse
            if let home = model.root?.node(at: model.home) { model.show(folder: home) }
            if let lib = model.browseFolder?.children.first(where: { $0.name == "Library" }) { model.browseSelection = [lib.id] }
            await snap(window, dir, "browse", mode)
            if let lib = model.root?.node(at: model.home + "/Library") {
                model.show(folder: lib)
                if let caches = lib.children.first(where: { $0.name == "Caches" }) { model.browseSelection = [caches.id] }
                await snap(window, dir, "browse-library", mode)
            }

            reset(model)
            model.section = .largeFiles
            model.largeFileSelection = Set(model.largestFiles.prefix(1).map(\.id))
            await snap(window, dir, "largefiles", mode)

            // A real move of the sample file, then Undo.
            reset(model)
            model.section = .cleanup
            if let node = model.root?.node(at: sample) {
                await model.trash([node])
                await snap(window, dir, "cleanup-banner", mode)
                await model.undoLastMove()
                await snap(window, dir, "cleanup-undone", mode)
            }
            if mode == "light" {
                // What a partly failed move looks like (illustrative failures).
                reset(model)
                model.banner = AppModel.Banner(kind: .partial, headline: "3.2 GB moved to the Trash", detail: "2 items couldn't be moved.",
                                               details: ["com.apple.iconservices: No permission — it's owned by the system or another user. Use Show in Finder and delete it there (Finder asks for your password).",
                                                         "Slack cache: In use by an app. Quit the app and try again."],
                                               failureCount: 2, undo: [.init(from: "/tmp/example", to: "/tmp/.Trash/example")], offerEmptyTrash: true)
                await snap(window, dir, "cleanup-banner-partial", mode)
            }
        }

        // Narrow window: what collapses first.
        NSApp.appearance = NSAppearance(named: .aqua)
        reset(model)
        window.setContentSize(NSSize(width: 900, height: 640))
        model.section = .browse
        await snap(window, dir, "browse-narrow", "light")
        for (screen, section) in [("overview-narrow", SidebarSection.overview), ("cleanup-narrow", .cleanup), ("systemdata-narrow", .systemData)] {
            model.section = section
            await snap(window, dir, screen, "light")
        }

        reset(model)
        try? FileManager.default.removeItem(atPath: sample) // terminate() below skips any defer
        try? feel.joined(separator: "\n").appending("\n").write(to: dir.appendingPathComponent("feel.md"), atomically: true, encoding: .utf8)
        NSApp.terminate(nil)
    }

    private static func reset(_ model: AppModel) {
        model.banner = nil
        model.cleanupSelection = []
        model.expandedLocation = nil
        model.browseSelection = []
        model.largeFileSelection = []
    }

    private static func snap(_ window: NSWindow, _ dir: URL, _ screen: String, _ mode: String) async {
        FileHandle.standardError.write(Data("capture: \(screen)-\(mode)\n".utf8))
        try? await Task.sleep(for: .milliseconds(900)) // let SwiftUI lay out and icons load
        let url = dir.appendingPathComponent("mac-\(screen)-\(mode).png")
        // ScreenCaptureKit's own-process content needs no Screen Recording permission and, unlike
        // cacheDisplay, renders materials (sidebar, inspector, toolbar) the way they look on screen.
        if let content = try? await SCShareableContent.currentProcess,
           let scWindow = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) {
            let filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let config = SCStreamConfiguration()
            let w = filter.contentRect.width * CGFloat(filter.pointPixelScale)
            let h = filter.contentRect.height * CGFloat(filter.pointPixelScale)
            guard w.isFinite, h.isFinite, w >= 1, h >= 1 else {
                FileHandle.standardError.write(Data("capture: bad window size \(w)x\(h)\n".utf8))
                return
            }
            config.width = Int(w)
            config.height = Int(h)
            config.showsCursor = false
            if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) {
                let rep = NSBitmapImageRep(cgImage: image)
                try? rep.representation(using: .png, properties: [:])?.write(to: url)
                FileHandle.standardError.write(Data("capture: saved \(screen)-\(mode)\n".utf8))
                return
            }
        }
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }

    private static func ms(_ t: TimeInterval) -> Int { Int(t * 1000) }
}
