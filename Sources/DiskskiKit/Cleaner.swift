import Foundation
import os

/// The only code that moves or deletes files.
///
/// Everything goes to the Trash (so it can be put back) except `emptyTrash()`, the one permanent delete,
/// which the app only calls after the user confirms. Every request is checked against the safety rules
/// here, whatever the caller asks: a path must be rated trashable, may not be a protected folder, and may
/// not be reached through `..` or a symlinked folder.
public struct Cleaner: Sendable {
    public let classifier: SafetyClassifier
    static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "diskski", category: "cleaner")

    public init(classifier: SafetyClassifier) { self.classifier = classifier }

    public struct Outcome: Sendable {
        /// Original path → where it now sits in the Trash (nil when deleted for good by Empty Trash).
        public var moved: [Moved] = []
        public var failures: [Failure] = []

        public struct Moved: Sendable, Equatable {
            public var from: String
            public var to: String?
            public init(from: String, to: String?) {
                self.from = from
                self.to = to
            }
        }
        public struct Failure: Sendable, Equatable {
            public var path: String
            public var reason: String
        }
        public var trashed: [String] { moved.map(\.from) }
    }

    public enum Refusal: Error, LocalizedError, Equatable {
        case protected(String)
        case notCanonical(String)
        case symlinkedFolder(String)
        case useEmptyTrash

        public var errorDescription: String? {
            switch self {
            case .protected(let p): "\(p) is part of macOS, a folder apps need, or something Diskski doesn't rate as removable, so it won't move it."
            case .notCanonical(let p): "\(p) isn't a plain absolute path, so Diskski won't act on it."
            case .symlinkedFolder(let p): "\(p) is reached through a symbolic link, so Diskski won't touch it."
            case .useEmptyTrash: "Items in the Trash are only removed with Empty Trash."
            }
        }
    }

    // MARK: - Checks

    /// Throws unless `path` may be moved to the Trash (or, with `contentsOnly`, emptied into it).
    public func check(_ path: String, contentsOnly: Bool) throws {
        let display = try canonical(path)
        // Anything inside the Trash is only removed by Empty Trash, in both modes.
        if SafetyClassifier.isUnder(display, classifier.home + "/.Trash") && display != classifier.home + "/.Trash" {
            throw Refusal.useEmptyTrash
        }
        if contentsOnly {
            let v = classifier.classify(display, isDirectory: true)
            if v.action == .emptyTrash { throw Refusal.useEmptyTrash }
            guard v.safety != .system, v.action == .trashContents else { throw Refusal.protected(display) }
            var st = stat()
            if lstat(display, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK { throw Refusal.symlinkedFolder(display) }
            if !Self.resolvesToItself(display) { throw Refusal.symlinkedFolder(display) }
        } else {
            if classifier.isHardProtected(display) { throw Refusal.protected(display) }
            if SafetyClassifier.isUnder(display, classifier.home + "/.Trash") { throw Refusal.useEmptyTrash }
            var st = stat()
            let isDir = lstat(display, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
            let v = classifier.classify(display, isDirectory: isDir)
            guard v.canTrash, v.action == .trash else { throw Refusal.protected(display) }
            // The item itself may be a symlink (the link is what moves), but no folder above it may be one.
            let parent = (display as NSString).deletingLastPathComponent
            if !Self.resolvesToItself(parent) { throw Refusal.symlinkedFolder(display) }
        }
    }

    /// Rejects relative paths and `.`/`..`/empty segments, then maps data-volume paths to Finder paths.
    func canonical(_ path: String) throws -> String {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw Refusal.notCanonical(path) }
        let segments = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        if path != "/", segments.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) { throw Refusal.notCanonical(path) }
        return DiskScanner.displayPath(path)
    }

    /// True when no component of `path` is a symbolic link (realpath gives the same path back).
    /// The firmlinked /private prefixes (/tmp, /var, /etc) may resolve to /private.
    static func resolvesToItself(_ path: String) -> Bool {
        guard let resolved = realpath(path, nil) else { return false }
        defer { free(resolved) }
        let real = String(cString: resolved)
        return real == path || real == "/private" + path
    }

    // MARK: - Actions

    /// Moves one item to the Trash.
    public func trash(_ path: String, fileManager: FileManager = .default) -> Outcome {
        var out = Outcome()
        do {
            try check(path, contentsOnly: false)
            var result: NSURL?
            try fileManager.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &result)
            out.moved.append(.init(from: path, to: result?.path))
            Self.log.info("trashed \(path, privacy: .private)")
        } catch {
            out.failures.append(.init(path: path, reason: Self.describe(error)))
            Self.log.notice("refused or failed \(path, privacy: .private): \(Self.describe(error), privacy: .private)")
        }
        return out
    }

    /// Moves everything inside a folder to the Trash, keeping the folder. Items in use or owned by root are
    /// skipped and reported. Never used on the Trash itself.
    public func trashContents(of folder: String, fileManager: FileManager = .default) -> Outcome {
        var out = Outcome()
        do { try check(folder, contentsOnly: true) } catch {
            out.failures.append(.init(path: folder, reason: Self.describe(error)))
            Self.log.notice("refused emptying \(folder, privacy: .private): \(Self.describe(error), privacy: .private)")
            return out
        }
        let items: [URL]
        do {
            items = try fileManager.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil, options: [])
        } catch {
            out.failures.append(.init(path: folder, reason: Self.describe(error)))
            return out
        }
        for item in items {
            do {
                var result: NSURL?
                try fileManager.trashItem(at: item, resultingItemURL: &result)
                out.moved.append(.init(from: item.path, to: result?.path))
            } catch {
                out.failures.append(.init(path: item.path, reason: Self.describe(error)))
            }
        }
        Self.log.info("emptied \(folder, privacy: .private) into the Trash: \(out.moved.count) moved, \(out.failures.count) failed")
        return out
    }

    /// Permanently deletes everything in the user's Trash. The only permanent delete in Diskski.
    public func emptyTrash(fileManager: FileManager = .default) -> Outcome {
        var out = Outcome()
        let trash = classifier.home + "/.Trash"
        guard Self.resolvesToItself(trash) else {
            out.failures.append(.init(path: trash, reason: Refusal.symlinkedFolder(trash).localizedDescription))
            return out
        }
        let items: [URL]
        do {
            items = try fileManager.contentsOfDirectory(at: URL(fileURLWithPath: trash), includingPropertiesForKeys: nil, options: [])
        } catch {
            out.failures.append(.init(path: trash, reason: Self.describe(error)))
            return out
        }
        for item in items {
            do {
                try fileManager.removeItem(at: item)
                out.moved.append(.init(from: item.path, to: nil))
            } catch {
                out.failures.append(.init(path: item.path, reason: Self.describe(error)))
            }
        }
        Self.log.notice("emptied the Trash: \(out.moved.count) deleted permanently, \(out.failures.count) failed")
        return out
    }

    /// Puts items back where they were (Undo after a move). Skips anything whose original place is taken.
    public func putBack(_ moved: [Outcome.Moved], fileManager: FileManager = .default) -> Outcome {
        var out = Outcome()
        for m in moved {
            guard let to = m.to else { continue }
            do {
                for path in [to, m.from] {
                    let parent = (try canonical(path) as NSString).deletingLastPathComponent
                    guard Self.resolvesToItself(parent) else { throw Refusal.symlinkedFolder(path) }
                }
                if fileManager.fileExists(atPath: m.from) { throw CocoaError(.fileWriteFileExists) }
                try fileManager.moveItem(atPath: to, toPath: m.from)
                out.moved.append(.init(from: to, to: m.from))
            } catch {
                out.failures.append(.init(path: m.from, reason: Self.describe(error)))
            }
        }
        Self.log.info("put back \(out.moved.count) item(s), \(out.failures.count) failed")
        return out
    }

    static func describe(_ error: Error) -> String {
        if let r = error as? Refusal { return r.localizedDescription }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain && ns.code == NSFileWriteFileExistsError {
            return "Something else now has its name in the original place."
        }
        if ns.domain == NSCocoaErrorDomain && (ns.code == NSFileWriteNoPermissionError || ns.code == NSFileReadNoPermissionError) {
            return "No permission — it's owned by the system or another user. Use Show in Finder and delete it there (Finder asks for your password)."
        }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain {
            switch underlying.code {
            case Int(EPERM), Int(EACCES): return "Not allowed — macOS protects this item, or Diskski needs Full Disk Access."
            case Int(EBUSY): return "In use by an app. Quit the app and try again."
            default: break
            }
        }
        return ns.localizedDescription
    }
}
