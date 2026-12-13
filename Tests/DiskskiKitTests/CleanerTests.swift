import Foundation
import Testing
@testable import DiskskiKit

@Suite("Cleaner refuses")
struct CleanerRefusalTests {
    let cleaner = Cleaner(classifier: classifier)

    /// Refusals are proved through check() and a recording FileManager, so a broken guard can never move a real folder.
    @Test("protected or untrashable paths", arguments: [
        "/", "/Users/test", "/Users/test/Library", "/Users/test/Documents", "/System/Library", "/Applications",
        "/private/var/vm", "/Users/test/Library/Mail/V10", "/Users/test/Library/Mobile Documents/com~apple~CloudDocs",
        "/Users/test/Library/Containers/com.installed.app", "/Volumes/Ext/file", "/Applications/Safari.app/Contents",
        "/Users/test/Pictures/Photos Library.photoslibrary", "/users/TEST/library", "/Users/test/.Trash",
        "/Users/test/.Trash/old.txt", "/Users/test/Library/Caches",
    ])
    func refused(_ p: String) {
        #expect(throws: Cleaner.Refusal.self) { try cleaner.check(p, contentsOnly: false) }
        let fm = RecordingFileManager()
        let out = cleaner.trash(p, fileManager: fm)
        #expect(fm.trashed.isEmpty && out.failures.count == 1)
    }

    @Test("non-canonical paths", arguments: ["/Users/test/Downloads/../Library", "Users/test/x", "/Users/test//Library", "/Users/test/./Library", "/Users/test/Downloads/a\0.dmg"])
    func notCanonical(_ p: String) {
        #expect(throws: Cleaner.Refusal.notCanonical(p)) { try cleaner.check(p, contentsOnly: false) }
    }

    @Test func emptyingANonCacheFolderIsRefused() {
        #expect(throws: Cleaner.Refusal.self) { try cleaner.check("/Users/test/Documents", contentsOnly: true) }
    }

    @Test("emptying a folder inside the Trash is refused", arguments: ["/Users/test/.Trash/old/DerivedData", "/Users/test/.Trash/old/Library/Caches"])
    func emptyingInsideTheTrash(_ p: String) {
        #expect(throws: Cleaner.Refusal.useEmptyTrash) { try cleaner.check(p, contentsOnly: true) }
        let fm = RecordingFileManager()
        let out = cleaner.trashContents(of: p, fileManager: fm)
        #expect(fm.trashed.isEmpty && out.failures.count == 1)
    }

    @Test func emptyingTheTrashGoesThroughEmptyTrashOnly() {
        #expect(throws: Cleaner.Refusal.useEmptyTrash) { try cleaner.check("/Users/test/.Trash", contentsOnly: true) }
    }

    @Test("Build names cannot override protected data", arguments: [
        "Library/Mail/DerivedData", "Library/Mobile Documents/project/node_modules",
        "Library/CloudStorage/provider/DerivedData", "Library/Keychains/DerivedData",
        "Pictures/Album.photoslibrary/node_modules", "Applications/Editor.app/DerivedData",
        "Music/Collection.musiclibrary/node_modules", "Movies/Project.fcpbundle/DerivedData",
    ])
    func protectedBuildNames(_ relative: String) {
        let v = verdict(testHome + "/" + relative)
        #expect(!v.canTrash)
        #expect(v.suggest == nil)
    }

    @Test func unresolvedParentIsRefused() {
        let t = TempDir()
        let cleaner = Cleaner(classifier: SafetyClassifier(home: t.path))
        #expect(throws: Cleaner.Refusal.self) { try cleaner.check(t.path + "/missing/node_modules", contentsOnly: false) }
    }

    @Test func stillAcceptsBuildProducts() throws {
        let t = TempDir()
        t.mkdir("code/web/node_modules")
        try Cleaner(classifier: SafetyClassifier(home: t.path)).check(t.path + "/code/web/node_modules", contentsOnly: false)
    }
}

@Suite("Cleaner in a temporary home")
struct CleanerTempHomeTests {
    @Test func trashContentsKeepsTheFolderAndReportsFailures() throws {
        let t = TempDir()
        t.write("Library/Caches/com.x.y/file", bytes: 100)
        t.write("Library/Caches/com.a.b/file", bytes: 100)
        let cleaner = Cleaner(classifier: SafetyClassifier(home: t.path, apps: InstalledApps(bundleIDs: ["com.x.y", "com.a.b"])))
        let fm = RecordingFileManager()
        fm.failPaths = [t.path + "/Library/Caches/com.a.b"]
        let out = cleaner.trashContents(of: t.path + "/Library/Caches", fileManager: fm)
        #expect(out.trashed == [t.path + "/Library/Caches/com.x.y"])
        #expect(out.failures.map(\.path) == [t.path + "/Library/Caches/com.a.b"])
        #expect(out.failures.first?.reason.contains("No permission") == true)
        #expect(fm.removed.isEmpty, "trashContents never deletes permanently")
        #expect(FileManager.default.fileExists(atPath: t.path + "/Library/Caches"))
    }

    @Test func trashMovesExactlyThatItemAndUndoPutsItBack() throws {
        let t = TempDir()
        t.write("code/web/node_modules/pkg/index.js", bytes: 100)
        let cleaner = Cleaner(classifier: SafetyClassifier(home: t.path))
        let fm = RecordingFileManager()
        fm.passThrough = true
        let target = t.path + "/code/web/node_modules"
        let out = cleaner.trash(target, fileManager: fm)
        #expect(out.trashed == [target])
        #expect(!FileManager.default.fileExists(atPath: target))
        let back = cleaner.putBack(out.moved, fileManager: fm)
        #expect(back.failures.isEmpty)
        #expect(FileManager.default.fileExists(atPath: target + "/pkg/index.js"))
    }

    @Test func emptyTrashIsTheOnlyPermanentDelete() {
        let t = TempDir()
        t.write(".Trash/a", bytes: 10)
        t.write(".Trash/b", bytes: 10)
        let cleaner = Cleaner(classifier: SafetyClassifier(home: t.path))
        let fm = RecordingFileManager()
        let out = cleaner.emptyTrash(fileManager: fm)
        #expect(Set(fm.removed) == [t.path + "/.Trash/a", t.path + "/.Trash/b"])
        #expect(fm.trashed.isEmpty)
        #expect(out.moved.allSatisfy { $0.to == nil })
    }

    @Test func symlinkedCachesFolderIsRefused() throws {
        let t = TempDir()
        t.write("Documents/precious.txt", bytes: 10)
        t.mkdir("Library")
        try FileManager.default.createSymbolicLink(atPath: t.path + "/Library/Caches", withDestinationPath: t.path + "/Documents")
        let cleaner = Cleaner(classifier: SafetyClassifier(home: t.path))
        let fm = RecordingFileManager()
        let out = cleaner.trashContents(of: t.path + "/Library/Caches", fileManager: fm)
        #expect(fm.trashed.isEmpty && out.failures.count == 1)
        #expect(FileManager.default.fileExists(atPath: t.path + "/Documents/precious.txt"))
    }

    @Test func itemUnderASymlinkedFolderIsRefused() throws {
        let t = TempDir()
        t.write("real/node_modules/x", bytes: 10)
        try FileManager.default.createSymbolicLink(atPath: t.path + "/code", withDestinationPath: t.path + "/real")
        let cleaner = Cleaner(classifier: SafetyClassifier(home: t.path))
        #expect(throws: Cleaner.Refusal.symlinkedFolder(t.path + "/code/node_modules")) {
            try cleaner.check(t.path + "/code/node_modules", contentsOnly: false)
        }
    }

    @Test func undoRefusesRedirectedParent() throws {
        let t = TempDir()
        let source = t.write(".Trash/a.dmg", bytes: 10)
        t.mkdir("Documents")
        try FileManager.default.createSymbolicLink(atPath: t.path + "/Downloads", withDestinationPath: t.path + "/Documents")
        let out = Cleaner(classifier: SafetyClassifier(home: t.path)).putBack([.init(from: t.path + "/Downloads/a.dmg", to: source)])
        #expect(out.failures.count == 1)
        #expect(FileManager.default.fileExists(atPath: source))
    }

    @Test func putBackSkipsATakenPlace() {
        let t = TempDir()
        let original = t.write("Downloads/a.dmg", bytes: 10)
        let inTrash = t.write("trash/a.dmg", bytes: 10)
        let out = Cleaner(classifier: SafetyClassifier(home: t.path)).putBack([.init(from: original, to: inTrash)])
        #expect(out.failures.count == 1)
        #expect(FileManager.default.fileExists(atPath: inTrash))
    }
}
