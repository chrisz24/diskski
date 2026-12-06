import Foundation
import Testing
@testable import DiskskiKit

/// A disk with a 1 GB system volume, a data volume using `dataGB`, a 0.5 GB VM volume and a 2 GB user volume.
func fakeDisk(dataBytes: Int64) -> DiskInfo {
    DiskInfo(total: 100_000_000_000, available: 50_000_000_000, availableForImportantUsage: 60_000_000_000, volumes: [
        APFSVolume(name: "Macintosh HD", device: "disk3s1", roles: ["System"], used: 1_000_000_000),
        APFSVolume(name: "Data", device: "disk3s5", roles: ["Data"], used: dataBytes),
        APFSVolume(name: "VM", device: "disk3s6", roles: ["VM"], used: 500_000_000),
        APFSVolume(name: "Scratch", device: "disk3s7", roles: [], used: 2_000_000_000),
    ])
}

/// A small but complete home: something in every category plus System Data rows, nested rows and a residual.
func sampleTree() -> FileNode {
    let b = TreeBuilder()
    b.folder("Applications/Slack.app", mb: 300)
    b.folder("Users/test/Documents", mb: 100)
    b.folder("Users/test/Downloads", mb: 50)
    b.folder("Users/test/Pictures", mb: 70)
    b.folder("Users/test/Library/Mobile Documents", mb: 40)
    b.folder("Users/test/Library/Messages/Attachments", mb: 30)
    b.folder("Users/test/Library/Developer/Xcode/DerivedData", mb: 200)
    b.folder("Users/test/.Trash", mb: 25)
    b.folder("Users/test/code/node_modules", mb: 60)
    b.folder("Users/test/.npm", mb: 15)
    b.folder("Users/test/Library/Caches", mb: 80)
    b.folder("Users/test/Library/Containers/com.x.y", mb: 20)
    b.folder("Users/test/Library/Containers/com.docker.docker", mb: 500)
    b.folder("Users/test/Library/Application Support/MobileSync/Backup", mb: 90)
    b.folder("Users/test/Library/Application Support/App", mb: 10)
    b.folder("Users/test/Library/Preferences", mb: 5)          // System Data, not in any catalog row
    b.folder("private/var/folders", mb: 35)
    b.folder("opt/homebrew", mb: 45)
    b.folder("Users/other", mb: 12)                          // another user: System Data residual
    return b.build()
}

@Suite("Size accounting")
struct AccountingTests {
    let home = testHome

    @Test func categoriesReconcileWithTheDisk() throws {
        let root = sampleTree()
        let disk = fakeDisk(dataBytes: root.size + 3_000_000_000)
        let b = UsageBreakdown.compute(root: root, disk: disk, home: home)
        let total = b.categories.compactMap(\.size).reduce(0, +)
        let containerUsed = disk.volumes.reduce(0) { $0 + $1.used }
        #expect(total == containerUsed)
        #expect(b.unmeasured == 3_000_000_000)
        #expect(b.category(.notMeasured)?.size == 3_000_000_000)
        #expect(b.category(.otherVolumes)?.size == 2_000_000_000, "user volumes are not System Data")
    }

    @Test func systemDataRowsAddUpToItsHeader() {
        let root = sampleTree()
        let b = UsageBreakdown.compute(root: root, disk: fakeDisk(dataBytes: root.size), home: home)
        let rows = b.inSystemData.reduce(0) { $0 + $1.size }
        let helpers = b.helperVolumes.reduce(0) { $0 + $1.used }
        #expect(rows + b.everythingElse + helpers == b.systemData)
        #expect(b.systemData == b.category(.systemData)?.size)
        #expect(b.everythingElse == 5_000_000 + 12_000_000, "Preferences + other user")
    }

    @Test func safeCachesInsideKeepRowsAreCounted() {
        let tb = TreeBuilder()
        tb.folder("Users/test/Library/Containers/com.x.y/Data/Library/Caches", mb: 70)
        tb.folder("Users/test/Library/Containers/com.x.y/Data/Documents", mb: 30)
        tb.folder("Users/test/code/node_modules", mb: 60)
        let root = tb.build()
        let b = UsageBreakdown.compute(root: root, disk: nil, home: home)
        let recs = Recommender.recommendations(root: root, classifier: SafetyClassifier(home: home, apps: InstalledApps(bundleIDs: ["com.x.y"])))
        let safe = b.safeInSystemData(recs.map { ($0.path, $0.size, $0.verdict.safety) })
        #expect(safe == 70_000_000, "the container cache counts; node_modules is under Projects & hidden folders, not System Data")
        #expect(b.locations.first { $0.id == "containers" }?.location.verdict.safety == .keep)
    }

    @Test func nestedLocationsAreNotDoubleCounted() throws {
        let b = UsageBreakdown.compute(root: sampleTree(), disk: nil, home: home)
        let containers = try #require(b.locations.first { $0.id == "containers" })
        let docker = try #require(b.locations.first { $0.id == "docker" })
        #expect(docker.size == 500_000_000)
        #expect(containers.size == 20_000_000)
        let support = try #require(b.locations.first { $0.id == "app-support" })
        #expect(support.size == 10_000_000, "MobileSync backups are their own row")
    }

    @Test func rowsCountedInOtherCategoriesAreTagged() {
        let b = UsageBreakdown.compute(root: sampleTree(), disk: nil, home: home)
        let tags = Dictionary(uniqueKeysWithValues: b.locations.map { ($0.id, $0.countedIn) })
        #expect(tags["trash"] == .trash)
        #expect(tags["derived-data"] == .developer)
        #expect(tags["messages"] == .mail)
        #expect(tags["icloud"] == .icloud)
        #expect(tags["pkg-caches"] == .home)
        #expect(tags["user-caches"] == .some(nil))
        #expect(tags["temp"] == .some(nil))
    }

    @Test @MainActor func movingToTheTrashLeavesSystemDataUnchanged() throws {
        let root = sampleTree()
        let disk = fakeDisk(dataBytes: root.size)
        let before = UsageBreakdown.compute(root: root, disk: disk, home: home)
        // node_modules (60 MB) moves into the Trash: same volume, so the data volume's used space doesn't change.
        let nm = try #require(root.node(at: "/Users/test/code/node_modules"))
        nm.parent!.removeChild(nm)
        let trash = try #require(root.node(at: "/Users/test/.Trash"))
        let fresh = FileNode(name: ".Trash", isDirectory: true)
        fresh.add(child: FileNode(name: "blob", isDirectory: false, size: 85_000_000))
        fresh.recomputeTotals()
        trash.replaceContents(with: fresh)
        let after = UsageBreakdown.compute(root: root, disk: disk, home: home)
        #expect(after.systemData == before.systemData)
        #expect(after.category(.trash)?.size == 85_000_000)
        #expect(after.category(.home)!.size! == before.category(.home)!.size! - 60_000_000)
    }

    @Test func overcountIsReportedNotHidden() {
        let root = sampleTree()
        let b = UsageBreakdown.compute(root: root, disk: fakeDisk(dataBytes: root.size - 1_000_000), home: home)
        #expect(b.unmeasured == -1_000_000)
        #expect(b.overcount == 1_000_000)
        #expect(b.category(.notMeasured)?.size == 0)
    }

    @Test func unknownDiskInfoIsUnknownNotZero() {
        let b = UsageBreakdown.compute(root: sampleTree(), disk: nil, home: home)
        #expect(b.category(.macOS)?.size == nil)
        #expect(b.category(.notMeasured)?.size == nil)
        #expect(b.unmeasured == nil)
        #expect(!b.volumesKnown)
    }

    @Test func unreadableFoldersMarkTheirCategoryIncomplete() throws {
        let tb = TreeBuilder()
        tb.folder("Users/test/Library/Mail").unreadable = true
        let b = UsageBreakdown.compute(root: tb.build(), disk: nil, home: home)
        #expect(b.category(.mail)?.incomplete == true)
        #expect(b.category(.documents)?.incomplete == false)
    }
}

@Suite("Recommendations")
struct RecommenderTests {
    @Test func suggestsTheRightThingsInSafetyOrder() {
        let tb = TreeBuilder()
        tb.folder("Users/test/Library/Caches/com.installed.app", mb: 200)
        tb.folder("Users/test/code/proj/node_modules", mb: 300)
        tb.folder("Users/test/Downloads", mb: 0).add(child: FileNode(name: "App.dmg", isDirectory: false, size: 120_000_000))
        tb.folder("Users/test/Downloads").add(child: FileNode(name: "game.iso", isDirectory: false, size: 4_000_000_000))
        tb.folder("Users/test/Library/Containers/com.gone.app", mb: 90)
        tb.folder("Users/test/Library/Developer/Xcode/Archives/2026-01-01/A.xcarchive", mb: 80)
        tb.folder("Users/test/Library/Containers/com.installed.app/Data/Library/Caches", mb: 60)
        tb.folder("Users/test/Library/Application Support/Google/Chrome/Default/Cache", mb: 70)
        tb.folder("Users/test/Documents/Big", mb: 900)
        tb.folder("Users/test/.Trash", mb: 200)
        tb.folder("Users/test/.Trash/old/node_modules", mb: 300)
        tb.folder("Users/test/.Trash/proj/DerivedData", mb: 200)
        tb.folder("private/var/vm", mb: 900)
        let recs = Recommender.recommendations(root: tb.build(), classifier: classifier)
        let paths = recs.map(\.path)
        for expected in ["/Users/test/Library/Caches", "/Users/test/code/proj/node_modules", "/Users/test/Downloads/App.dmg",
                         "/Users/test/Library/Containers/com.gone.app", "/Users/test/Library/Developer/Xcode/Archives/2026-01-01/A.xcarchive",
                         "/Users/test/Library/Containers/com.installed.app/Data/Library/Caches",
                         "/Users/test/Library/Application Support/Google/Chrome/Default/Cache"] {
            #expect(paths.contains(expected), "\(expected) in \(paths)")
        }
        #expect(!paths.contains("/Users/test/Downloads/game.iso"))
        #expect(!paths.contains { $0.hasPrefix("/Users/test/Documents") })
        #expect(!paths.contains { $0.hasPrefix("/private") })
        #expect(!paths.contains { $0.hasPrefix("/Users/test/.Trash") }, "the Trash is never a Clean Up item")
        #expect(!paths.contains("/Users/test/Library/Caches/com.installed.app"), "nothing nested under a listed item")
        let order = recs.map(\.verdict.safety)
        #expect(order == order.sorted())
    }

    @Test func genericNamesGetTheirOwner() {
        #expect(Recommender.title(for: "/Users/test/Library/Application Support/Notion/Partitions/notion/Cache", name: "Cache") == "Notion cache")
        #expect(Recommender.title(for: "/Users/test/Library/Containers/com.apple.Safari/Data/Library/Caches", name: "Caches") == "com.apple.Safari cache")
        #expect(Recommender.title(for: "/Users/test/code/web/node_modules", name: "node_modules") == "web · node_modules")
        #expect(Recommender.title(for: "/Users/test/Downloads/App.dmg", name: "App.dmg") == "App.dmg")
    }

    @Test func emptyTreeGivesNothing() {
        #expect(Recommender.recommendations(root: FileNode(name: "/", isDirectory: true), classifier: classifier).isEmpty)
    }

    @Test func largestFilesAreTheTopN() {
        let tb = TreeBuilder()
        for i in 1...50 { tb.folder("d\(i % 7)").add(child: FileNode(name: "f\(i)", isDirectory: false, size: Int64(i) * 1_000_000)) }
        let top = Recommender.largestFiles(root: tb.build(), limit: 5)
        #expect(top.map(\.name) == ["f50", "f49", "f48", "f47", "f46"])
    }
}

@Suite("Disk info parsing")
struct DiskInfoTests {
    let plist = """
    <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Containers</key><array>
    <dict><key>Volumes</key><array>
      <dict><key>Name</key><string>Ext</string><key>DeviceIdentifier</key><string>disk5s1</string><key>Roles</key><array/><key>CapacityInUse</key><integer>5</integer></dict>
    </array></dict>
    <dict><key>Volumes</key><array>
      <dict><key>Name</key><string>Macintosh HD</string><key>DeviceIdentifier</key><string>disk3s1</string><key>Roles</key><array><string>System</string></array><key>CapacityInUse</key><integer>100</integer></dict>
      <dict><key>Name</key><string>Data</string><key>DeviceIdentifier</key><string>disk3s5</string><key>Roles</key><array><string>Data</string></array><key>CapacityInUse</key><integer>900</integer></dict>
      <dict><key>Name</key><string>VM</string><key>DeviceIdentifier</key><string>disk3s6</string><key>Roles</key><array><string>VM</string></array><key>CapacityInUse</key><integer>20</integer></dict>
      <dict><key>Name</key><string>Mine</string><key>DeviceIdentifier</key><string>disk3s7</string><key>Roles</key><array/></dict>
    </array></dict></array></dict></plist>
    """

    @Test func picksTheContainerHoldingTheDataVolume() throws {
        let vols = DiskInfo.parseVolumes(plist: Data(plist.utf8), containing: "disk3s5")
        #expect(vols.count == 4)
        let info = DiskInfo(total: 2000, available: 500, availableForImportantUsage: 700, volumes: vols)
        #expect(info.dataVolume?.used == 900)
        #expect(info.helperVolumes.map(\.device) == ["disk3s6"])
        #expect(info.userVolumes.map(\.device) == ["disk3s7"])
        #expect(info.userVolumes.first?.used == 0, "missing CapacityInUse reads as 0")
        #expect(info.purgeable == 200)
    }

    @Test func unknownDeviceFallsBackToFirstContainer() {
        #expect(DiskInfo.parseVolumes(plist: Data(plist.utf8), containing: "disk9s9").map(\.device) == ["disk5s1"])
    }

    @Test func garbageGivesNoVolumes() {
        #expect(DiskInfo.parseVolumes(plist: Data("not a plist".utf8), containing: nil).isEmpty)
        #expect(DiskInfo.parseVolumes(plist: Data(), containing: nil).isEmpty)
    }

    @Test func snapshotListParsing() {
        let out = "Snapshots for disk /:\ncom.apple.TimeMachine.2026-12-05-101010.local\ncom.apple.os.update-ABC\n"
        #expect(LocalSnapshots.parse(out) == ["com.apple.TimeMachine.2026-12-05-101010.local", "com.apple.os.update-ABC"])
        #expect(LocalSnapshots.parse("Snapshots for disk /:\n").isEmpty)
    }

    @Test func shellTimesOut() {
        let clock = ContinuousClock()
        var result: (status: Int32, output: String) = (0, "")
        let elapsed = clock.measure { result = Shell.run("/bin/sleep", ["30"], timeout: 1) }
        #expect(result.status == -1)
        #expect(elapsed < .seconds(5))
    }
}
