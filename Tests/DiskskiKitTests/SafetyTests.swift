import Foundation
import Testing
@testable import DiskskiKit

@Suite("Safety rules")
struct SafetyTests {
    @Test("macOS itself is never deletable", arguments: [
        "/", "/System/Library/Frameworks", "/usr/bin", "/bin/ls", "/private/var/db/dslocal", "/private/var/vm/swapfile0",
        "/private/var/folders/ab/xyz", "/System/Volumes/Data/private/var/db", "/private/etc/hosts", "/System/Library/AssetsV2",
        "/Users/test/Library/Keychains", "/Users/test/Library/Preferences/com.foo.plist",
    ])
    func systemPaths(_ p: String) {
        let v = verdict(p)
        #expect(v.safety == .system)
        #expect(!v.canTrash)
        #expect(classifier.isHardProtected(p))
    }

    @Test func usrLocalIsNotMacOS() {
        #expect(verdict("/usr/local/bin").safety != .system)
    }

    struct Row: Sendable, CustomTestStringConvertible {
        var path: String
        var dir = true
        var safety: Safety
        var action: CleanAction
        var suggest: CleanupRule? = nil
        var testDescription: String { path }
    }

    /// One row per rule branch: path → rating and action.
    @Test("rule table", arguments: [
        Row(path: "/Users/test/Library/Caches", safety: .safe, action: .trashContents, suggest: .appCache),
        Row(path: "/Users/test/Library/Caches/com.installed.app", safety: .safe, action: .trash),
        Row(path: "/Users/test/Library/Logs", safety: .safe, action: .trashContents, suggest: .logs),
        Row(path: "/Users/test/Library/Developer/Xcode/DerivedData", safety: .safe, action: .trashContents, suggest: .buildData),
        Row(path: "/Users/test/Library/Developer/Xcode/DerivedData/MyApp-abc", safety: .safe, action: .trash),
        Row(path: "/Users/test/Library/Developer/Xcode/iOS DeviceSupport", safety: .safe, action: .trashContents, suggest: .deviceSupport),
        Row(path: "/Users/test/Library/Developer/Xcode/iOS DeviceSupport/18.2", safety: .safe, action: .trash),
        Row(path: "/Users/test/Library/Developer/Xcode/Archives/2024-01-01/App.xcarchive", safety: .review, action: .trash, suggest: .xcodeArchive),
        Row(path: "/Users/test/Library/Developer/CoreSimulator/Devices", safety: .review, action: .command("xcrun simctl delete unavailable")),
        Row(path: "/Users/test/code/web/node_modules", safety: .safe, action: .trash, suggest: .nodeModules),
        Row(path: "/Users/test/code/web/node_modules/react/node_modules", safety: .safe, action: .none),
        Row(path: "/Users/test/.nvm/versions/node/v20.1.0/lib/node_modules", safety: .review, action: .none),
        Row(path: "/Users/test/.vscode/extensions/x/node_modules", safety: .review, action: .none),
        Row(path: "/Users/test/Library/pnpm/global/5/node_modules", safety: .review, action: .none),
        Row(path: "/Users/test/.npm-global/lib/node_modules", safety: .review, action: .none),
        Row(path: "/Users/test/x/ios/DerivedData", safety: .safe, action: .trashContents, suggest: .buildData),
        Row(path: "/Users/test/proj/a/.build", safety: .review, action: .trash, suggest: .buildFolder),
        Row(path: "/Users/test/proj/a/target", safety: .review, action: .trash, suggest: .buildFolder),
        Row(path: "/Users/test/proj/a/build", safety: .review, action: .trash), // plain "build" is never assumed generated
        Row(path: "/Users/test/.npm", safety: .safe, action: .trashContents, suggest: .packageCache),
        Row(path: "/Users/test/.gradle/wrapper/dists/gradle-8", safety: .safe, action: .trash, suggest: .packageCache),
        Row(path: "/Users/test/.ollama/models/blobs", safety: .review, action: .trash),
        Row(path: "/Users/test/.rustup/toolchains", safety: .review, action: .command("rustup toolchain list")),
        Row(path: "/Users/test/.docker", safety: .keep, action: .none),
        Row(path: "/Users/test/Downloads/Installer.dmg", dir: false, safety: .safe, action: .trash, suggest: .installer),
        Row(path: "/Users/test/Downloads/INSTALLER.DMG", dir: false, safety: .safe, action: .trash, suggest: .installer),
        Row(path: "/Users/test/Downloads/a.zip", dir: false, safety: .review, action: .trash, suggest: .archive),
        Row(path: "/Users/test/Pictures", safety: .review, action: .none),
        Row(path: "/Users/test/Music/Music/Media.localized", safety: .keep,
            action: .open(URL(fileURLWithPath: "/System/Applications/Music.app"), label: "Open Music")),
        Row(path: "/Users/test/Movies/TV", safety: .keep,
            action: .open(URL(fileURLWithPath: "/System/Applications/TV.app"), label: "Open TV")),
        Row(path: "/Users/test/.Trash", safety: .safe, action: .emptyTrash),
        Row(path: "/Users/test/.Trash/old.txt", dir: false, safety: .safe, action: .none),
        Row(path: "/Users/test/.Trash/proj/node_modules", safety: .safe, action: .none),
        Row(path: "/Users/test/.Trash/x/DerivedData", safety: .safe, action: .none),
        Row(path: "/Users/test/.Trash/a/b/.build", safety: .safe, action: .none),
        Row(path: "/Users/test/Library/Application Support/Google/Chrome/Default/Cache", safety: .safe, action: .trash, suggest: .appCache),
        Row(path: "/Users/test/Library/Application Support/Steam/steamapps", safety: .review, action: .none),
        Row(path: "/Users/test/Library/Application Support/MobileSync/Backup/ABC", safety: .review, action: .trash),
        Row(path: "/Users/test/Library/Containers/com.installed.app/Data/Library/Caches", safety: .safe, action: .trashContents, suggest: .appCache),
        Row(path: "/Users/test/Library/Containers/com.apple.mail/Data/Library/Mail Downloads", safety: .safe, action: .trashContents, suggest: .attachmentCopies),
        Row(path: "/Users/test/Library/Containers/com.docker.docker/Data/vms", safety: .review, action: .command("docker system df")),
        Row(path: "/cores", safety: .safe, action: .trashContents, suggest: .coreDump),
        Row(path: "/Library/Logs", safety: .safe, action: .trashContents, suggest: .logs),
        Row(path: "/Library/Caches/com.apple.iconservices.store", safety: .safe, action: .trash, suggest: .appCache),
        Row(path: "/macOS Install Data", safety: .review, action: .trash, suggest: .upgradeLeftover),
        Row(path: "/Users/Shared/thing", safety: .review, action: .trash),
        Row(path: "/Volumes/X", safety: .review, action: .none),
        Row(path: "/opt/homebrew/Cellar", safety: .keep, action: .command("brew cleanup --prune=all")),
        Row(path: "/Applications/Install macOS Sequoia.app", safety: .safe, action: .trash, suggest: .installer),
        Row(path: "/Applications/Slack.app", safety: .review, action: .trash),
    ])
    func ruleTable(_ row: Row) {
        let v = verdict(row.path, dir: row.dir)
        #expect(v.safety == row.safety)
        #expect(v.action == row.action)
        #expect(v.suggest == row.suggest)
    }

    /// The owner's top rule: personal files and app data are never rated Safe.
    @Test("personal files are never Safe", arguments: [
        "/Users/test/Games/roms/ps2/Final Fantasy X (USA).iso", "/Users/test/Downloads/ubuntu.iso", "/Users/test/Downloads/disk.img",
        "/Users/test/VMs/old-installer.dmg", "/Users/test/Movies/holiday.mov", "/Users/test/Documents/Thesis.pdf",
        "/Users/test/Pictures/Photos Library.photoslibrary/originals/A/1.heic", "/Users/test/Library/Application Support/App/db.sqlite",
        "/Users/test/Library/Mail/V10/x.emlx", "/Users/test/Library/Mobile Documents/com~apple~CloudDocs/a.pages",
        "/Users/test/Desktop/notes.txt", "/Users/test/code/project/main.swift", "/Users/test/proj/a/build",
    ])
    func personalNeverSafe(_ p: String) {
        #expect(verdict(p, dir: false).safety != .safe)
    }

    @Test("data managed by an app is kept", arguments: [
        "/Users/test/Library/Mail/V10", "/Users/test/Library/Mobile Documents/com~apple~CloudDocs",
        "/Users/test/Pictures/Photos Library.photoslibrary/originals", "/Users/test/Library/CloudStorage/Dropbox",
        "/Users/test/Library/Containers/com.installed.app/Data", "/Applications/Safari.app/Contents/MacOS",
    ])
    func keptData(_ p: String) {
        #expect(verdict(p).safety == .keep)
    }

    @Test func topLevelPersonalFoldersAreNeverTrashable() {
        for p in ["/Users/test/Documents", "/Users/test/Desktop", "/Users/test/Movies", "/Users/test/Downloads"] {
            #expect(!verdict(p).canTrash, "\(p)")
            #expect(classifier.isHardProtected(p), "\(p)")
        }
    }

    @Test func protectionIsCaseInsensitive() {
        #expect(classifier.isHardProtected("/users/TEST/library"))
        #expect(classifier.isHardProtected("/APPLICATIONS"))
    }

    @Test func dataVolumePathsClassifyLikeFinderPaths() {
        #expect(verdict("/System/Volumes/Data/Users/test/Library/Caches") == verdict("/Users/test/Library/Caches"))
    }

    @Test func theTrashCanNeverBeMovedToTheTrash() {
        #expect(!verdict("/Users/test/.Trash").canTrash)
    }
}

@Suite("Leftovers from removed apps")
struct LeftoverTests {
    @Test("folders named after uninstalled apps are leftovers", arguments: [
        "/Users/test/Library/Containers/com.gone.app",
        "/Users/test/Library/Caches/com.gone.app",
        "/Users/test/Library/Application Support/com.gone.app",
        "/Users/test/Library/Saved Application State/com.gone.app.savedState",
    ])
    func leftover(_ p: String) {
        let v = verdict(p)
        #expect(v.suggest == .leftover)
        #expect(v.safety == .review)
        #expect(v.action == .trash)
    }

    @Test func installedAppsExtensionIsNotALeftover() {
        #expect(verdict("/Users/test/Library/Containers/com.vendor.editor.ShareExtension").safety == .keep)
    }

    @Test func applesOwnFoldersAreNeverLeftovers() {
        #expect(verdict("/Users/test/Library/Containers/com.apple.Notes").suggest != .leftover)
    }

    @Test func prefixTrimmingStopsAtThreeParts() {
        #expect(testApps.isInstalled(bundleID: "com.vendor.editor.helper.x"))
        #expect(!testApps.isInstalled(bundleID: "com.vendor"))
        #expect(!testApps.isInstalled(bundleID: "com.vendor.other"))
    }

    @Test func fallbackIsConsultedOnlyWhenNotFound() {
        let apps = InstalledApps(bundleIDs: [], fallback: { $0 == "com.elsewhere.app" })
        #expect(apps.isInstalled(bundleID: "com.elsewhere.app"))
        #expect(!apps.isInstalled(bundleID: "com.gone.app"))
    }

    @Test func bundleIDShape() {
        #expect(SafetyClassifier.looksLikeBundleID("com.foo.bar"))
        #expect(!SafetyClassifier.looksLikeBundleID("Google"))
        #expect(!SafetyClassifier.looksLikeBundleID("6N9UZU4A8S.com.foo.bar"))
        #expect(!SafetyClassifier.looksLikeBundleID("my folder.v2.old"))
    }

    @Test("every Clean Up rule is produced by some path")
    func everyRuleReachable() {
        let samples: [String: CleanupRule] = [
            "/Users/test/a/node_modules": .nodeModules, "/Users/test/Library/Developer/Xcode/DerivedData": .buildData,
            "/Users/test/p/q/.build": .buildFolder, "/Users/test/Downloads/x.dmg": .installer, "/Users/test/Downloads/x.zip": .archive,
            "/Users/test/Library/Containers/com.gone.app": .leftover, "/Users/test/Library/Developer/Xcode/iOS DeviceSupport": .deviceSupport,
            "/Users/test/Library/Developer/Xcode/Archives/d/A.xcarchive": .xcodeArchive, "/Users/test/.npm": .packageCache,
            "/Users/test/Library/Caches": .appCache, "/Users/test/Library/Logs": .logs, "/cores": .coreDump,
            "/Users/test/Library/Developer/XCTestDevices/x": .testDevices, "/Users/test/Library/Developer/CoreSimulator/Caches": .simulatorCache,
            "/macOS Install Data": .upgradeLeftover, "/Users/test/Library/Containers/com.apple.mail/Data/Library/Mail Downloads": .attachmentCopies,
        ]
        for (path, rule) in samples { #expect(verdict(path).suggest == rule, "\(path)") }
        #expect(Set(samples.values) == Set(CleanupRule.allCases))
    }
}
