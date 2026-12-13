import Foundation

/// How safe it is to delete something, from safest to most dangerous.
public enum Safety: Int, Comparable, CaseIterable, Sendable {
    /// Rebuilt or re-downloaded automatically (caches, logs, build products, installers). Deleting loses nothing.
    case safe
    /// Your own files or app data you may still want. Fine to delete if you know you don't need it.
    case review
    /// Needed by an app or holds data you can't get back this way. Manage it from the owning app instead.
    case keep
    /// Part of macOS or managed by it. Never delete by hand.
    case system

    public static func < (a: Safety, b: Safety) -> Bool { a.rawValue < b.rawValue }

    public var label: String {
        switch self {
        case .safe: "Safe to remove"
        case .review: "Review first"
        case .keep: "Keep"
        case .system: "System — don't touch"
        }
    }

    public var shortLabel: String {
        switch self {
        case .safe: "Safe"
        case .review: "Review"
        case .keep: "Keep"
        case .system: "System"
        }
    }
}

/// What Diskski offers to do with an item.
public enum CleanAction: Equatable, Sendable {
    /// Move the item itself to the Trash.
    case trash
    /// Move everything inside to the Trash but keep the folder (apps expect folders like Caches to exist).
    case trashContents
    /// The Trash itself: only "Empty Trash…" (a permanent delete, always confirmed) applies.
    case emptyTrash
    /// A command the user runs in Terminal (tools that clean up properly, e.g. `xcrun simctl delete unavailable`).
    case command(String)
    /// Open an app or a System Settings pane that manages this data.
    case open(URL, label: String)
    /// Nothing to do: restart, wait, or leave it alone.
    case none
}

/// Why an item is worth listing in Clean Up. Typed, so renaming a display string can't drop items from the list.
public enum CleanupRule: String, Sendable, CaseIterable {
    case nodeModules, buildData, buildFolder, installer, archive, leftover, deviceSupport, xcodeArchive
    case packageCache, appCache, logs, coreDump, testDevices, simulatorCache, upgradeLeftover, attachmentCopies
}

public struct Verdict: Equatable, Sendable {
    public var safety: Safety
    /// Short name for what this is ("App cache", "Xcode build data").
    public var kind: String
    /// Why it has this rating, in plain words.
    public var reason: String
    public var action: CleanAction
    /// True when a rule matched this item specifically, false for the generic fallback.
    public var isSpecific: Bool
    /// Set when Clean Up should suggest this item (and why).
    public var suggest: CleanupRule?

    public init(_ safety: Safety, _ kind: String, _ reason: String, action: CleanAction = .none,
                specific: Bool = true, suggest: CleanupRule? = nil) {
        self.safety = safety
        self.kind = kind
        self.reason = reason
        self.action = action
        self.isSpecific = specific
        self.suggest = suggest
    }

    /// Whether Diskski may move this to the Trash. Never true for System items or the Trash itself.
    public var canTrash: Bool {
        switch action {
        case .trash, .trashContents: safety != .system
        default: false
        }
    }
}

/// Tells the classifier whether an app with a bundle identifier is still installed (for leftover detection).
public protocol AppCatalog: Sendable {
    func isInstalled(bundleID: String) -> Bool
}

/// Decides how safe a path is to delete. Paths are user-facing absolute paths (as Finder shows them).
public struct SafetyClassifier: Sendable {
    public let home: String
    public let apps: AppCatalog?

    public init(home: String = NSHomeDirectory(), apps: AppCatalog? = nil) {
        self.home = home.hasSuffix("/") ? String(home.dropLast()) : home
        self.apps = apps
    }

    /// `path` is `prefix` or inside it.
    public static func isUnder(_ path: String, _ prefix: String) -> Bool {
        path == prefix || path.hasPrefix(prefix.hasSuffix("/") ? prefix : prefix + "/")
    }

    // MARK: - Public

    public func classify(_ rawPath: String, isDirectory: Bool) -> Verdict {
        let path = DiskScanner.displayPath(rawPath)
        // Home rules first: no system root lies inside a home folder (/Users/…), and a home folder never
        // contains one, so this only matters for homes in unusual places (tests use a temporary folder).
        if Self.isUnder(path, home) {
            let rel = path == home ? "" : String(path.dropFirst(home.count + 1))
            return homeVerdict(rel, isDirectory: isDirectory)
        }
        if let v = protectedRoots(path) { return v }
        return systemWideVerdict(path, isDirectory: isDirectory)
    }

    /// Folders that must never be moved to the Trash themselves, whatever the rule table says.
    public var protectedFolders: Set<String> {
        let h = home
        return ["/", h, h + "/Library", h + "/Documents", h + "/Desktop", h + "/Downloads",
                h + "/Pictures", h + "/Movies", h + "/Music", h + "/Applications",
                h + "/Library/Caches", h + "/Library/Logs", h + "/Library/Containers",
                h + "/Library/Application Support", h + "/Library/Group Containers",
                h + "/.Trash", "/Users", "/Applications", "/Library", "/private", "/opt", "/usr", "/System",
                "/Library/Caches", "/Library/Logs", "/Volumes"]
    }

    /// Paths that must never be moved to the Trash: protected folders and anything rated System.
    public func isHardProtected(_ rawPath: String) -> Bool {
        let path = DiskScanner.displayPath(rawPath)
        let lowered = path.lowercased()
        // APFS is case-insensitive: /users/x/library is ~/Library.
        if protectedFolders.contains(where: { $0.lowercased() == lowered }) { return true }
        return classify(path, isDirectory: true).safety == .system
    }

    // MARK: - Tables

    private static let sipRoots = ["/System", "/bin", "/sbin", "/private/etc", "/Library/Apple"]
    private static let systemAddOnRoots = ["/Library/Audio", "/Library/Fonts", "/Library/Frameworks", "/Library/Extensions",
                                           "/Library/LaunchAgents", "/Library/LaunchDaemons", "/Library/PrivilegedHelperTools",
                                           "/Library/Preferences", "/Library/Keychains", "/Library/Security", "/Library/Printers",
                                           "/Library/SystemExtensions", "/Library/Filesystems"]
    /// ~/Library folders macOS itself owns (relative to home).
    private static let macOSUserDataFolders = ["Library/Preferences", "Library/Keychains", "Library/Accounts", "Library/Cookies",
                                               "Library/Calendars", "Library/Safari", "Library/Photos", "Library/Biome",
                                               "Library/Sharing", "Library/Suggestions", "Library/Metadata", "Library/Daemon Containers",
                                               "Library/IdentityServices", "Library/Assistant", "Library/Passes", "Library/Trial",
                                               "Library/com.apple.aiml.instrumentation", "Library/Weather", "Library/Shortcuts",
                                               "Library/Keyboard", "Library/Accessibility"]
    private static let deviceSupportFolders = ["iOS", "watchOS", "tvOS", "visionOS", "macOS"].map { "Library/Developer/Xcode/\($0) DeviceSupport" }
    /// Formats that are almost always app/OS installers. Not .iso/.img: those are often game or OS images kept on purpose.
    private static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg", "ipsw", "xip"]
    private static let archiveExtensions: Set<String> = ["zip", "tar", "gz", "tgz", "rar", "7z", "bz2", "xz"]
    /// App Support vendors that keep big caches (browsers, Electron) — their *Cache* folders are rebuilt.
    private static let cacheHeavyVendors: Set<String> = ["Google", "Chrome", "Firefox", "Microsoft Edge", "BraveSoftware", "Arc"]
    private static let cacheFolderNames: Set<String> = ["Cache", "Caches", "Code Cache", "GPUCache", "CachedData", "ShaderCache", "GrShaderCache", "DawnCache"]

    /// Build-output folder names inside projects, with what they are. (Not plain "build": too often a real folder.)
    private static let buildFolderKinds = [".build": "Swift build folder", "target": "Rust/Maven build folder", ".next": "Next.js build cache",
                                           ".gradle": "Gradle project cache", "Pods": "CocoaPods dependencies"]

    private struct DotCache {
        let prefix: String
        let kind: String
    }
    /// Package-manager caches in dot-folders: re-downloaded on demand.
    private static let dotCaches: [DotCache] = [
        .init(prefix: ".npm", kind: "npm cache"), .init(prefix: ".cache", kind: "Tool caches"),
        .init(prefix: ".gradle/caches", kind: "Gradle cache"), .init(prefix: ".gradle/wrapper/dists", kind: "Gradle downloads"),
        .init(prefix: ".m2/repository", kind: "Maven repository"), .init(prefix: ".cargo/registry", kind: "Rust crate cache"),
        .init(prefix: "go/pkg/mod", kind: "Go module cache"), .init(prefix: ".cocoapods/repos", kind: "CocoaPods specs"),
        .init(prefix: ".pnpm-store", kind: "pnpm store"), .init(prefix: ".yarn/berry/cache", kind: "Yarn cache"),
        .init(prefix: ".bun/install/cache", kind: "Bun cache"), .init(prefix: ".nuget/packages", kind: "NuGet packages"),
    ]

    // MARK: - Rules outside the home folder

    private func protectedRoots(_ path: String) -> Verdict? {
        func under(_ p: String) -> Bool { Self.isUnder(path, p) }
        if path == "/" { return Verdict(.system, "Startup disk", "The whole startup disk.") }
        if Self.sipRoots.contains(where: under) || (under("/usr") && !under("/usr/local")) {
            return Verdict(.system, "macOS", "Part of macOS itself. It is protected by System Integrity Protection and is restored by macOS updates; deleting anything here can stop the Mac from starting.")
        }
        if under("/private/var/vm") {
            return Verdict(.system, "Swap and sleep image", "Virtual memory swap files and the sleep image. macOS sizes these as it needs; quitting memory-hungry apps or restarting shrinks them.")
        }
        if under("/private/var/folders") || under("/private/tmp") || under("/private/var/tmp") {
            return Verdict(.system, "Temporary files", "Per-user temporary files and caches managed by macOS. Apps may be using them right now; macOS clears them itself, and restarting clears most of them.")
        }
        if under("/private/var/db/diagnostics") || under("/private/var/db/uuidtext") || under("/private/var/log") {
            return Verdict(.system, "System logs", "Unified system logs. macOS rotates and trims these automatically.")
        }
        if under("/private") {
            return Verdict(.system, "System database", "Databases and state macOS uses to run (accounts, Bluetooth, software updates, security). Never delete by hand.")
        }
        if under("/.Spotlight-V100") {
            return Verdict(.system, "Spotlight index", "The search index for this disk. To rebuild it, remove and re-add the disk under System Settings › Spotlight › Search Privacy.",
                           action: .open(URL(string: "x-apple.systempreferences:com.apple.Spotlight-Settings.extension")!, label: "Open Spotlight Settings"))
        }
        if under("/.DocumentRevisions-V100") {
            return Verdict(.system, "Document versions", "Saved versions of documents (File › Revert To). macOS manages and trims this.")
        }
        if under("/.fseventsd") || under("/.MobileBackups") || under("/.vol") {
            return Verdict(.system, "File system data", "Bookkeeping data the file system and Time Machine use.")
        }
        if under("/cores") {
            return Verdict(.safe, "Crash core dumps", "Memory dumps from crashed processes, only useful for debugging that crash.",
                           action: path == "/cores" ? .trashContents : .trash, suggest: .coreDump)
        }
        return nil
    }

    private func systemWideVerdict(_ path: String, isDirectory: Bool) -> Verdict {
        func under(_ p: String) -> Bool { Self.isUnder(path, p) }
        let name = (path as NSString).lastPathComponent

        if under("/Applications") {
            if path == "/Applications" { return Verdict(.keep, "Applications", "All installed apps.") }
            let relParts = path.dropFirst("/Applications/".count).split(separator: "/")
            if relParts.count == 1 || (relParts.count == 2 && relParts[0] == "Utilities") {
                if name.hasPrefix("Install macOS") && name.hasSuffix(".app") {
                    return Verdict(.safe, "macOS installer", "A full macOS installer left behind after an upgrade. It can be downloaded again from the App Store or Software Update.",
                                   action: .trash, suggest: .installer)
                }
                if name.hasSuffix(".app") {
                    return Verdict(.review, "App", "An installed app. Remove it if you no longer use it — moving it to the Trash uninstalls it. Its settings and data in ~/Library stay behind until you remove them too.", action: .trash)
                }
            }
            return Verdict(.keep, "Inside an app", "Part of an app bundle. Deleting pieces breaks the app and its code signature; remove the whole app instead.")
        }
        if under("/Library/Caches") {
            return Verdict(.safe, "System-wide cache", "Caches shared by all users. Apps rebuild them as needed. Owned by the system, so some items need your password in Finder.",
                           action: path == "/Library/Caches" ? .trashContents : .trash, suggest: .appCache)
        }
        if under("/Library/Logs") {
            return Verdict(.safe, "Logs", "Log files and crash reports. Only useful for troubleshooting.",
                           action: path == "/Library/Logs" ? .trashContents : .trash, suggest: .logs)
        }
        if under("/Library/Updates") {
            return Verdict(.review, "Downloaded macOS updates", "Software updates waiting to be installed. Install or skip them in Software Update; macOS removes them afterwards.",
                           action: .open(URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension")!, label: "Open Software Update"))
        }
        if under("/macOS Install Data") {
            return Verdict(.review, "Leftover upgrade files", "Files from a macOS upgrade. If the upgrade finished long ago they are leftovers and safe to remove; never during an upgrade.",
                           action: .trash, suggest: .upgradeLeftover)
        }
        if under("/Library/Developer/CoreSimulator") {
            return Verdict(.review, "Simulator runtimes", "iOS/watchOS/tvOS simulator runtimes for Xcode. Remove old ones in Xcode › Settings › Components, or with the command below.",
                           action: .command("xcrun simctl runtime delete --notUsedSinceDays 30"))
        }
        if under("/Library/Developer/CommandLineTools") {
            return Verdict(.keep, "Command Line Tools", "Compilers and developer tools (git, clang, swift). Needed for development and Homebrew.")
        }
        if under("/Library/Application Support/com.apple") || under("/Library/Application Support/Apple") {
            return Verdict(.system, "Apple system support files", "Data used by macOS components.")
        }
        if under("/Library/Application Support") {
            let depth = path.dropFirst("/Library/Application Support/".count).split(separator: "/").count
            return Verdict(.review, "App support files (all users)", "Data shared by an app for all users. Safe to remove only if the app is uninstalled.",
                           action: depth == 1 && isDirectory ? .trash : .none)
        }
        if Self.systemAddOnRoots.contains(where: under) {
            return Verdict(.keep, "System add-ons", "Drivers, fonts, background helpers and settings installed by apps. Remove them with the app's own uninstaller.")
        }
        if under("/opt/homebrew") || under("/usr/local") {
            let packages = under("/opt/homebrew/Caskroom") || under("/opt/homebrew/Cellar") || under("/usr/local/Cellar")
            return Verdict(.keep, packages ? "Homebrew packages" : "Command-line software",
                           packages ? "Software installed with Homebrew. Old versions and downloads can be cleaned with the command below."
                                    : "Software installed with Homebrew or installers. Remove packages with `brew uninstall`.",
                           action: .command("brew cleanup --prune=all"))
        }
        if under("/Users") {
            if path == "/Users" { return Verdict(.keep, "User folders", "Home folders of everyone on this Mac.") }
            if under("/Users/Shared") { return Verdict(.review, "Shared files", "Files shared between users. Some apps keep data here.", action: path == "/Users/Shared" ? .none : .trash) }
            return Verdict(.keep, "Another user's files", "Belongs to another account on this Mac.")
        }
        if under("/Volumes") {
            return Verdict(.review, "Other disk", "A different disk or mounted image.")
        }
        if under("/Library") {
            return Verdict(.keep, "System library", "Settings and components installed for all users.", specific: false)
        }
        return Verdict(.keep, "Other", "Not something Diskski recognizes. Leave it unless you know what it is.", specific: false)
    }

    // MARK: - Rules inside the home folder

    private func homeVerdict(_ rel: String, isDirectory: Bool) -> Verdict {
        func under(_ p: String) -> Bool { Self.isUnder(rel, p) }
        let parts = rel.split(separator: "/").map(String.init)
        let name = parts.last ?? ""
        let ext = (name as NSString).pathExtension.lowercased()

        if rel.isEmpty { return Verdict(.keep, "Home folder", "Your home folder.") }

        // The Trash first: nothing inside it is offered on its own (only Empty Trash removes it), whatever it is.
        if under(".Trash") {
            return Verdict(.safe, "Trash", "Already in the Trash. Use Empty Trash to free this space for good — that can't be undone.",
                           action: rel == ".Trash" ? .emptyTrash : .none)
        }

        // A build-like name must never override the rules for synced data, app bundles or media.
        if under("Library") {
            let v = libraryVerdict(rel, parts: parts, name: name, isDirectory: isDirectory)
            if !v.isSpecific, v.safety == .keep, parts.contains("node_modules"),
               let packages = developerVerdict(rel, parts: parts) { return packages }
            return v
        }
        if !["Pictures", "Music", "Movies", "Applications"].contains(parts[0]),
           let v = developerVerdict(rel, parts: parts) { return v }
        if let v = dotFolderVerdict(rel) { return v }

        if under("Downloads") {
            if rel == "Downloads" { return Verdict(.review, "Downloads", "Files you downloaded. Often full of installers and archives you no longer need.") }
            if Self.installerExtensions.contains(ext) {
                return Verdict(.safe, "Installer / disk image", "An installer or disk image. Once the app is installed this copy isn't needed, and it can be downloaded again.",
                               action: .trash, suggest: .installer)
            }
            if Self.archiveExtensions.contains(ext) {
                return Verdict(.review, "Downloaded archive", "A compressed archive. If you already unpacked it, the archive is usually redundant.",
                               action: .trash, suggest: .archive)
            }
            return Verdict(.review, "Download", "A file you downloaded. Delete it if you don't need it anymore.", action: .trash)
        }
        if under("Pictures") {
            if parts.count >= 2, parts[1].hasSuffix(".photoslibrary") {
                return Verdict(.keep, "Photos library", "Your Photos library. Never delete files inside it — that corrupts the library. Delete photos in the Photos app, or turn on Photos › Settings › iCloud › Optimize Mac Storage.",
                               action: .open(URL(fileURLWithPath: "/System/Applications/Photos.app"), label: "Open Photos"))
            }
            return Verdict(.review, "Your pictures", "Your own files. Only you know if you still need them.", action: parts.count > 1 ? .trash : .none)
        }
        if under("Music") {
            if rel.contains(".musiclibrary") || under("Music/Music/Media.localized") || under("Music/iTunes") {
                return Verdict(.keep, "Music library", "Your Music library. Remove songs and downloads from inside the Music app so the library stays consistent.",
                               action: .open(URL(fileURLWithPath: "/System/Applications/Music.app"), label: "Open Music"))
            }
            return Verdict(.review, "Your music", "Your own files.", action: parts.count > 1 ? .trash : .none)
        }
        if under("Movies") {
            if rel.contains(".fcpbundle") || rel.contains(".imovielibrary") {
                return Verdict(.review, "Video project library", "A Final Cut Pro or iMovie library. Delete render and proxy files from inside the app (File › Delete Generated Library Files) rather than here.")
            }
            if under("Movies/TV") {
                return Verdict(.keep, "TV app downloads", "Downloaded shows and movies. Remove downloads from the TV app.",
                               action: .open(URL(fileURLWithPath: "/System/Applications/TV.app"), label: "Open TV"))
            }
            return Verdict(.review, "Your videos", "Your own files. Videos are often the biggest files on a Mac.", action: parts.count > 1 ? .trash : .none)
        }
        if under("Documents") || under("Desktop") {
            return Verdict(.review, "Your documents", "Your own files. If iCloud Desktop & Documents is on, deleting here deletes them on all your devices too.",
                           action: parts.count > 1 ? .trash : .none)
        }
        if under("Applications") {
            if name.hasSuffix(".app") && parts.count == 2 {
                return Verdict(.review, "App", "An app installed just for you. Moving it to the Trash uninstalls it.", action: .trash)
            }
            return Verdict(.keep, "Your apps", "Apps installed for your account only.")
        }
        if parts.count == 1 && name.hasPrefix(".") {
            return Verdict(.keep, "Hidden settings", "Hidden configuration for command-line tools. Usually small and needed.", specific: false)
        }
        // Outside Downloads a disk image may be kept on purpose (game images, VM disks, archives of old software).
        if Self.installerExtensions.contains(ext) {
            return Verdict(.review, "Installer / disk image", "Looks like an installer or disk image. If it's an app installer you already used, it can go; if you keep it on purpose (an archive, a VM or game image), keep it.",
                           action: .trash, suggest: .installer)
        }
        return Verdict(.review, "Your files", "Your own files. Only you know if you still need them.",
                       action: parts.count > 1 || !isDirectory ? .trash : .none, specific: false)
    }

    private func dotFolderVerdict(_ rel: String) -> Verdict? {
        func under(_ p: String) -> Bool { Self.isUnder(rel, p) }
        if let cache = Self.dotCaches.first(where: { under($0.prefix) }) {
            return Verdict(.safe, cache.kind, "Packages a developer tool downloaded. They are fetched again automatically the next time a project needs them.",
                           action: rel == cache.prefix ? .trashContents : .trash, suggest: .packageCache)
        }
        if under(".docker") {
            return Verdict(.keep, "Docker settings", "Docker configuration. Docker's disk image lives in ~/Library/Containers/com.docker.docker.")
        }
        if under(".rustup/toolchains") {
            return Verdict(.review, "Rust toolchains", "Installed Rust compilers. Remove unused ones with `rustup toolchain uninstall`.", action: .command("rustup toolchain list"))
        }
        if under(".android/avd") {
            return Verdict(.review, "Android emulators", "Android emulator images and their data. Delete unused ones in Android Studio's Device Manager.")
        }
        for (prefix, kind) in [(".ollama/models", "Ollama models"), (".lmstudio/models", "LM Studio models")] where under(prefix) {
            return Verdict(.review, kind, "Downloaded AI models. Remove ones you no longer use from the app (or `ollama rm <model>`); they can be downloaded again.",
                           action: rel == prefix ? .none : .trash)
        }
        return nil
    }

    /// Developer build products that can appear anywhere in the home folder.
    private func developerVerdict(_ rel: String, parts: [String]) -> Verdict? {
        // The outermost node_modules in the path is offered; folders inside it are covered by it.
        if let i = parts.firstIndex(of: "node_modules") {
            // Global installs and tools keep their packages in node_modules too (nvm/npm-global `lib/node_modules`,
            // editor extensions under ~/.vscode, app bundles under ~/Library). Those aren't one `npm install` away.
            let isGlobal = (i > 0 && parts[i - 1] == "lib") || parts[0].hasPrefix(".") || parts[0] == "Library"
            if isGlobal {
                return Verdict(.review, "Installed tool packages", "Packages installed globally or by a tool or editor extension. Removing them uninstalls those tools; reinstall them the way you installed them.",
                               action: .none)
            }
            let isTop = i == parts.count - 1
            return Verdict(.safe, "node_modules", "JavaScript packages for a project. `npm install` (or pnpm/yarn) brings them back in a minute.",
                           action: isTop ? .trash : .none, suggest: isTop ? .nodeModules : nil)
        }
        if let i = parts.firstIndex(of: "DerivedData"), !rel.hasPrefix("Library/Developer/Xcode/DerivedData") {
            let isTop = i == parts.count - 1
            return Verdict(.safe, "Xcode build data", "Build products and indexes. Xcode rebuilds them on the next build.",
                           action: isTop ? .trashContents : .trash, suggest: isTop ? .buildData : nil)
        }
        // Build folders inside a project. Siblings (Package.swift, Cargo.toml) aren't checked, so these need review.
        if parts.count >= 3, let last = parts.last, !rel.hasPrefix("Library/"),
           let kind = Self.buildFolderKinds[last] {
            return Verdict(.review, kind, "Generated by a build tool inside a project. Rebuilt automatically the next time you build — check it is a build folder, not your own folder with that name.",
                           action: .trash, suggest: .buildFolder)
        }
        return nil
    }

    private func libraryVerdict(_ rel: String, parts: [String], name: String, isDirectory: Bool) -> Verdict {
        if rel == "Library" { return Verdict(.keep, "Your Library", "Settings, caches and data for every app you use. Diskski rates each folder inside separately.") }
        if let v = developerLibraryVerdict(rel, name: name) { return v }
        if let v = cacheAndLogVerdict(rel, parts: parts, name: name) { return v }
        return appDataVerdict(rel, parts: parts, name: name)
    }

    private func depth(_ rel: String, below p: String) -> Int {
        rel == p ? 0 : rel.dropFirst(p.count + 1).split(separator: "/").count
    }

    private func developerLibraryVerdict(_ rel: String, name: String) -> Verdict? {
        func under(_ p: String) -> Bool { Self.isUnder(rel, p) }
        guard under("Library/Developer") else { return nil }
        if under("Library/Developer/Xcode/DerivedData") {
            let top = depth(rel, below: "Library/Developer/Xcode/DerivedData") == 0
            return Verdict(.safe, "Xcode build data", "Intermediate build files and indexes. Xcode rebuilds them on the next build.",
                           action: top ? .trashContents : .trash, suggest: top ? .buildData : nil)
        }
        if under("Library/Developer/Xcode/Archives") {
            let d = depth(rel, below: "Library/Developer/Xcode/Archives")
            return Verdict(.review, "Xcode archives", "Builds you archived for the App Store or TestFlight. Keep the ones for versions you still support — they are needed to read crash reports — and delete old ones.",
                           action: d == 0 ? .none : .trash, suggest: d == 2 ? .xcodeArchive : nil)
        }
        if let folder = Self.deviceSupportFolders.first(where: { under($0) }) {
            let top = rel == folder
            return Verdict(.safe, "Device support files", "Debug symbols Xcode copies from each device you connect. Copied again automatically next time you plug the device in.",
                           action: top ? .trashContents : .trash, suggest: top ? .deviceSupport : nil)
        }
        if under("Library/Developer/Xcode/iOS Device Logs") || under("Library/Developer/Xcode/Products") {
            return Verdict(.safe, "Xcode logs and products", "Logs and exported products. Recreated when needed.", action: .trash, suggest: .logs)
        }
        if under("Library/Developer/CoreSimulator/Caches") {
            let top = rel == "Library/Developer/CoreSimulator/Caches"
            return Verdict(.safe, "Simulator caches", "Caches for the iOS Simulator. Rebuilt automatically.",
                           action: top ? .trashContents : .trash, suggest: top ? .simulatorCache : nil)
        }
        if under("Library/Developer/CoreSimulator/Devices") {
            return Verdict(.review, "Simulators", "Simulated devices and the apps and data inside them. Remove simulators for runtimes you no longer have with the command below, or erase them in Xcode › Window › Devices and Simulators.",
                           action: .command("xcrun simctl delete unavailable"))
        }
        if under("Library/Developer/XCPGDevices") || under("Library/Developer/XCTestDevices") {
            return Verdict(.safe, "Test devices", "Simulator clones made for Playgrounds and parallel testing. Recreated when needed.", action: .trash, suggest: .testDevices)
        }
        return Verdict(.review, "Developer data", "Data from developer tools such as Xcode.", specific: false)
    }

    private func cacheAndLogVerdict(_ rel: String, parts: [String], name: String) -> Verdict? {
        func under(_ p: String) -> Bool { Self.isUnder(rel, p) }
        if under("Library/Caches") {
            if rel == "Library/Caches" {
                return Verdict(.safe, "App caches", "Temporary data apps keep to run faster. Apps rebuild what they need, so emptying this is safe; quit apps first and expect them to be a little slower on their next launch.",
                               action: .trashContents, suggest: .appCache)
            }
            if let v = leftover(name, in: "Library/Caches", rel: rel) { return v }
            return Verdict(.safe, "App cache", "Temporary data an app can rebuild. Quit the app first.",
                           action: depth(rel, below: "Library/Caches") == 1 ? .trash : .none)
        }
        if under("Library/Logs") {
            return Verdict(.safe, "Logs", "Log files and crash reports. Only useful when troubleshooting.",
                           action: rel == "Library/Logs" ? .trashContents : .trash, suggest: rel == "Library/Logs" ? .logs : nil)
        }
        if under("Library/HTTPStorages") || under("Library/WebKit") || under("Library/Saved Application State") {
            let bare = name.replacingOccurrences(of: ".savedState", with: "").replacingOccurrences(of: ".binarycookies", with: "")
            if parts.count == 3, let v = leftover(bare, in: parts.prefix(2).joined(separator: "/"), rel: rel, isTop: true) { return v }
            return Verdict(.safe, "Web and window state", "Cookies, web storage or reopened-window state for an app. Deleting signs you out of some web content inside that app.",
                           action: parts.count == 3 ? .trash : .none)
        }
        if under("Library/Containers/com.apple.mail/Data/Library/Mail Downloads") {
            let top = name == "Mail Downloads"
            return Verdict(.safe, "Mail attachment copies", "Copies of attachments you opened from Mail. The originals stay in your mail.",
                           action: top ? .trashContents : .trash, suggest: top ? .attachmentCopies : nil)
        }
        // A sandboxed app's own Caches folder: ~/Library/Containers/<id>/Data/Library/Caches
        if under("Library/Containers"), parts.count >= 6, parts[3] == "Data", parts[4] == "Library", parts[5] == "Caches",
           !(parts[2] == "com.docker.docker") {
            let top = parts.count == 6
            return Verdict(.safe, "App cache", "Cache of a sandboxed app. Rebuilt as needed; quit the app first.",
                           action: top ? .trashContents : .none, suggest: top ? .appCache : nil)
        }
        // Browser and Electron caches inside Application Support.
        if under("Library/Application Support"), parts.count >= 4, Self.cacheFolderNames.contains(name) || Self.cacheHeavyVendors.contains(parts[2]) && name.contains("Cache") {
            return Verdict(.safe, "App cache", "A cache folder inside an app's support files. Rebuilt automatically; quit the app first.",
                           action: .trash, suggest: .appCache)
        }
        return nil
    }

    private func appDataVerdict(_ rel: String, parts: [String], name: String) -> Verdict {
        func under(_ p: String) -> Bool { Self.isUnder(rel, p) }
        if under("Library/Mail") {
            return Verdict(.keep, "Mail", "Your email database and attachments. Deleting files here corrupts Mail; delete messages in Mail, or remove accounts you no longer use.",
                           action: .open(URL(fileURLWithPath: "/System/Applications/Mail.app"), label: "Open Mail"))
        }
        if under("Library/Messages/Attachments") {
            return Verdict(.review, "Messages attachments", "Photos, videos and files from your conversations. Remove them in Messages (Settings › General › Keep Messages, or Manage storage) so the conversations stay intact.",
                           action: .open(URL(fileURLWithPath: "/System/Applications/Messages.app"), label: "Open Messages"))
        }
        if under("Library/Messages") { return Verdict(.keep, "Messages", "Your message history database.") }
        if under("Library/Mobile Documents") {
            return Verdict(.keep, "iCloud Drive", "Files synced with iCloud Drive. Deleting here deletes them on every device. To free space but keep them in iCloud, right-click › Remove Download in Finder, or turn on Optimize Mac Storage.")
        }
        if under("Library/CloudStorage") {
            return Verdict(.keep, "Cloud storage (Dropbox, Google Drive, OneDrive…)", "Synced cloud files. Deleting here deletes them in the cloud too. Use the provider's \"online-only\" option to free space instead.")
        }
        if under("Library/Application Support/MobileSync/Backup") {
            return Verdict(.review, "iPhone and iPad backups", "Local backups of your devices. Delete old ones for devices you no longer own — keep the latest backup of any device you still use (unless it is backed up to iCloud).",
                           action: depth(rel, below: "Library/Application Support/MobileSync/Backup") == 1 ? .trash : .none)
        }
        if under("Library/Containers/com.docker.docker") || under("Library/Group Containers/group.com.docker") {
            return Verdict(.review, "Docker disk image", "Docker images, containers and volumes, all in one big disk file. Clean it from inside Docker — deleting the file erases everything in Docker. The command below shows what uses the space; `docker image prune -a` and `docker builder prune` then remove unused images and build cache without touching volumes (databases).",
                           action: .command("docker system df"))
        }
        if under("Library/Containers") {
            if rel == "Library/Containers" { return Verdict(.keep, "App containers", "Private data of sandboxed apps (documents, settings, caches).") }
            if parts.count >= 3, let v = leftover(parts[2], in: "Library/Containers", rel: rel) { return v }
            return Verdict(.keep, "App data", "Private data of a sandboxed app: its documents, settings and caches. Remove the app instead, or delete content from inside it.")
        }
        if under("Library/Group Containers") {
            return Verdict(.keep, "Shared app data", "Data shared between an app and its extensions or widgets (for example Office, Notes or WhatsApp).")
        }
        if under("Library/Application Support") {
            if rel == "Library/Application Support" { return Verdict(.keep, "App support files", "Data apps keep for themselves.") }
            if parts.count >= 3 {
                if let v = leftover(parts[2], in: "Library/Application Support", rel: rel) { return v }
                if parts[2] == "Steam" && parts.count >= 4 && parts[3] == "steamapps" {
                    return Verdict(.review, "Steam games", "Installed Steam games. Uninstall games from Steam's library to free space.")
                }
            }
            return Verdict(.review, "App support files", "Data an app keeps for itself: databases, downloads, plug-ins, settings. Remove it only if the app is uninstalled or you're sure the app can download it again.",
                           action: parts.count == 3 ? .trash : .none)
        }
        if Self.macOSUserDataFolders.contains(where: under) {
            return Verdict(.system, "macOS user data", "Settings, passwords or databases macOS and its apps use for your account. Deleting can lose data or sign you out of things.")
        }
        if under("Library/Fonts") || under("Library/LaunchAgents") || under("Library/Services") || under("Library/Input Methods") {
            return Verdict(.keep, "Add-ons", "Fonts and helpers that apps installed for you. Remove with the app's uninstaller.")
        }
        return Verdict(.keep, "Library data", "Settings and data used by apps or macOS.", specific: false)
    }

    /// Flags folders named after an app's bundle identifier when that app is no longer installed.
    private func leftover(_ folder: String, in parent: String, rel: String, isTop top: Bool? = nil) -> Verdict? {
        guard let apps, Self.looksLikeBundleID(folder), !folder.lowercased().hasPrefix("com.apple.") else { return nil }
        guard !apps.isInstalled(bundleID: folder) else { return nil }
        let isTop = top ?? (rel == parent + "/" + folder)
        return Verdict(.review, "Leftover from a removed app", "Named after \(folder), an app that doesn't seem to be installed any more. Usually safe to remove — unless the app lives on another disk or is a command-line tool.",
                       action: isTop ? .trash : .none, suggest: isTop ? .leftover : nil)
    }

    public static func looksLikeBundleID(_ s: String) -> Bool {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3 else { return false }
        if s.first?.isNumber == true { return false } // team-ID prefixed group containers
        return parts.allSatisfy { p in !p.isEmpty && p.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }
    }
}
