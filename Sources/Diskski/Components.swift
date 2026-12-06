import SwiftUI
import AppKit
import DiskskiKit

/// A colour with its own light and dark values (dynamic NSColor).
func dynamicColor(light: NSColor, dark: NSColor) -> Color {
    Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .vibrantDark]) != nil ? dark : light })
}

private func hex(_ v: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
}

extension Safety {
    /// Text/icon colour, ≥ 4.5:1 on its own tinted capsule in both modes.
    var color: Color {
        switch self {
        case .safe: dynamicColor(light: hex(0x1E7A34), dark: hex(0x4CD964))
        case .review: dynamicColor(light: hex(0xB54A00), dark: hex(0xFFA94D))
        case .keep: dynamicColor(light: hex(0x0B5CC4), dark: hex(0x6AB7FF))
        case .system: dynamicColor(light: hex(0x55555A), dark: hex(0xB4B4BA))
        }
    }

    var symbol: String {
        switch self {
        case .safe: "checkmark.shield.fill"
        case .review: "exclamationmark.triangle.fill"
        case .keep: "hand.raised.fill"
        case .system: "lock.fill"
        }
    }

    var explanation: String {
        switch self {
        case .safe: "Rebuilt or re-downloaded automatically. Removing it loses nothing."
        case .review: "Your files or app data. Remove it only if you know you don't need it."
        case .keep: "An app needs it. Manage it from inside that app instead."
        case .system: "Part of macOS. Diskski never removes it."
        }
    }
}

extension CategoryID {
    /// Category colours never reuse the safety colours (green, orange, blue, graphite).
    var color: Color {
        switch self {
        case .macOS: dynamicColor(light: hex(0x8E8E93), dark: hex(0x8E8E93))
        case .apps: dynamicColor(light: hex(0x32ADE6), dark: hex(0x64D2FF))
        case .documents: dynamicColor(light: hex(0x5856D6), dark: hex(0x7D7AFF))
        case .downloads: dynamicColor(light: hex(0x00A3A3), dark: hex(0x40CBE0))
        case .media: dynamicColor(light: hex(0xFF2D55), dark: hex(0xFF375F))
        case .icloud: dynamicColor(light: hex(0x7FB8F0), dark: hex(0x9CC9F5))
        case .mail: dynamicColor(light: hex(0xAF52DE), dark: hex(0xBF5AF2))
        case .developer: dynamicColor(light: hex(0xA2845E), dark: hex(0xAC8E68))
        case .home: dynamicColor(light: hex(0xE0A400), dark: hex(0xFFD60A))
        case .trash: dynamicColor(light: hex(0x636366), dark: hex(0x7C7C80))
        case .systemData: dynamicColor(light: hex(0xC7C7CC), dark: hex(0x545458))
        case .otherVolumes: dynamicColor(light: hex(0xD1A8C9), dark: hex(0x8E6A86))
        case .notMeasured: dynamicColor(light: hex(0xE5E5EA), dark: hex(0x3A3A3C))
        }
    }

    var symbol: String {
        switch self {
        case .macOS: "apple.logo"
        case .apps: "app.badge"
        case .documents: "doc.text"
        case .downloads: "arrow.down.circle"
        case .media: "photo.on.rectangle"
        case .icloud: "icloud"
        case .mail: "envelope"
        case .developer: "hammer"
        case .home: "house"
        case .trash: "trash"
        case .systemData: "gearshape.2"
        case .otherVolumes: "externaldrive"
        case .notMeasured: "questionmark.circle"
        }
    }
}

struct SafetyBadge: View {
    let safety: Safety
    var compact = false
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let onSelection = prominence == .increased
        Label(compact ? safety.shortLabel : safety.label, systemImage: safety.symbol)
            .font(compact ? .system(size: 12, weight: .semibold) : .callout.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(safety.color)
            .padding(.horizontal, 8)
            .frame(minWidth: compact ? 76 : nil, minHeight: compact ? 20 : 26)
            .background(onSelection ? AnyShapeStyle(Color.white) : AnyShapeStyle(safety.color.opacity(0.16)), in: Capsule())
            .fixedSize()
            .help(safety.explanation)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Rating: \(safety.label)")
    }
}

/// Thin proportional bar used in lists.
struct SizeBar: View {
    let fraction: Double
    var color: Color = .accentColor

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color.gradient)
                    .frame(width: max(2, geo.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// Finder's icon for a path, cached per path and loaded off the main thread.
struct FileIcon: View {
    let path: String
    var size: CGFloat = 18
    @State private var image: NSImage?

    private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        c.countLimit = 2000
        return c
    }()

    var body: some View {
        Group {
            if let image = image ?? Self.cache.object(forKey: path as NSString) {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: "doc").resizable().scaledToFit().foregroundStyle(.tertiary).padding(size * 0.12)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: path) {
            if Self.cache.object(forKey: path as NSString) != nil { return }
            let p = path
            let icon = await Task.detached(priority: .utility) { NSWorkspace.shared.icon(forFile: p) }.value
            Self.cache.setObject(icon, forKey: p as NSString)
            image = icon
        }
    }
}

/// Buttons for an item's recommended action, plus Show in Finder.
struct ActionButtons: View {
    @Environment(AppModel.self) private var model
    let node: FileNode?
    let path: String
    let verdict: Verdict
    var showBrowse = false
    /// Stack the buttons (narrow inspectors), so long labels are never cut off.
    var vertical = false
    @State private var confirming = false

    var body: some View {
        let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            switch verdict.action {
            case .trash, .trashContents:
                if let node, verdict.canTrash {
                    Button(role: .destructive) { confirming = true } label: {
                        Label(verdict.action == .trashContents ? "Move Contents to Trash…" : "Move to Trash…", systemImage: "trash")
                    }
                    .disabled(model.actionBlocker != nil)
                    .help(model.actionBlocker ?? "Moves it to the Trash. You can put it back until you empty the Trash.")
                    .confirmationDialog(confirmTitle, isPresented: $confirming) {
                        Button(verdict.action == .trashContents ? "Move Contents to Trash" : "Move to Trash", role: .destructive) {
                            Task { await model.trash([node]) }
                        }
                    } message: {
                        Text(confirmMessage)
                    }
                }
            case .emptyTrash:
                EmptyTrashButton()
            case .command(let cmd):
                Button { model.copy(cmd) } label: { Label("Copy Command", systemImage: "terminal") }
                    .help("Copies “\(cmd)” to paste into Terminal")
            case .open(let url, let label):
                Button { model.open(url) } label: { Label(label, systemImage: "arrow.up.forward.app") }
            case .none:
                EmptyView()
            }
            Button { model.reveal(path) } label: { Label("Show in Finder", systemImage: "folder") }
            if showBrowse {
                Button { model.browse(path) } label: { Label("Show in Browse", systemImage: "list.bullet.indent") }
            }
        }
        .fixedSize()
    }

    private var confirmTitle: String {
        let name = (path as NSString).lastPathComponent
        return verdict.action == .trashContents ? "Move everything in “\(name)” to the Trash?" : "Move “\(name)” to the Trash?"
    }

    private var confirmMessage: String {
        let size = (node?.size ?? 0).formattedBytes
        let restore = "You can put it back from the Trash (or with Undo) until you empty the Trash."
        switch verdict.safety {
        case .safe: return "\(size). It comes back on its own or can be downloaded again. \(restore)"
        case .review: return "\(size). This may be your own data — make sure you don't need it. \(restore)"
        case .keep, .system: return "\(size). An app relies on this. Only continue if you're sure. \(restore)"
        }
    }
}

struct EmptyTrashButton: View {
    @Environment(AppModel.self) private var model
    var compact = false
    /// Put the amount in the label ("Empty Trash (63 MB)…").
    var showSize = false
    @State private var confirming = false

    var body: some View {
        let empty = model.trashSize == 0
        Button(showSize && !empty ? "Empty Trash (\(model.trashSize.formattedBytes))…" : "Empty Trash…", systemImage: "trash.slash") { confirming = true }
            .disabled(empty || model.actionBlocker != nil)
            .help(empty ? "The Trash is already empty." : (model.actionBlocker ?? "Permanently deletes everything in the Trash."))
            .accessibilityHint(empty ? "The Trash is already empty." : "Permanently deletes \(model.trashSize.formattedBytes).")
            .confirmationDialog("Permanently delete everything in the Trash?", isPresented: $confirming) {
                Button("Empty Trash", role: .destructive) { Task { await model.emptyTrash() } }
            } message: {
                Text("\(model.trashSize.formattedBytes) will be deleted. This can't be undone.")
            }
    }
}

/// Banner shown after an action, with Undo and Empty Trash when they apply.
struct BannerView: View {
    @Environment(AppModel.self) private var model
    let banner: AppModel.Banner
    @State private var expanded = false

    private var warning: Bool { banner.kind == .partial || banner.kind == .error }
    private var tint: Color {
        switch banner.kind {
        case .success: Safety.safe.color
        case .partial, .error: Safety.review.color
        case .info: .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: warning ? "exclamationmark.triangle.fill" : banner.kind == .info ? "info.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(tint)
                    .font(.title2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(banner.headline).font(banner.kind == .info ? .body : .headline)
                    if let detail = banner.detail {
                        Text(detail).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if banner.failureCount > 0 {
                    Button(expanded ? "Hide why" : "See why (\(banner.failureCount))") { expanded.toggle() }
                        .buttonStyle(.link)
                        .accessibilityLabel(expanded ? "Hide why" : "See why \(banner.failureCount) item\(banner.failureCount == 1 ? "" : "s") couldn't be moved")
                }
                if !banner.undo.isEmpty {
                    Button("Undo") { Task { await model.undoLastMove() } }
                        .disabled(model.actionBlocker != nil || model.lastMove.isEmpty)
                        .help(model.actionBlocker ?? "Put back what was just moved (⌘Z)")
                }
                if banner.offerEmptyTrash { EmptyTrashButton(showSize: true).buttonStyle(.borderedProminent) }
                Button { model.banner = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Dismiss")
            }
            if expanded {
                ForEach(banner.details, id: \.self) {
                    Text($0).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if banner.failureCount > banner.details.count {
                    Text("…and \(banner.failureCount - banner.details.count) more.").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        // Opaque base so the floating banner reads over the list.
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(.background)
                RoundedRectangle(cornerRadius: 12).fill(tint.opacity(banner.kind == .info ? 0.08 : 0.14))
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tint.opacity(0.3)))
        .padding([.horizontal, .top], 12)
        .accessibilityElement(children: .contain)
    }
}

/// Shown on screens that need a finished scan.
struct NeedsScanView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.scanning {
            ScanProgressView()
        } else {
            ContentUnavailableView {
                Label("No scan yet", systemImage: "internaldrive")
            } description: {
                Text("Scan your Mac to see what's taking up space.")
            } actions: {
                Button("Scan Mac") { model.startScan() }.buttonStyle(.borderedProminent)
            }
        }
    }
}

/// First-ever scan (nothing cached yet): a live counter.
struct ScanProgressView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 16) {
            ProgressView().controlSize(.large)
            Text("Scanning your Mac…").font(.title2.weight(.semibold))
            if let p = model.progress {
                Text("\(p.files.formatted()) files · \(p.bytes.formattedBytes)")
                    .font(.system(size: 28, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.snappy, value: p.files)
                Text(model.tildePath(DiskScanner.displayPath(p.currentPath)))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 520)
            }
            Text("This first scan takes about a minute. Next time, the last results show instantly while Diskski checks again.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            Button("Stop") { model.cancelScan() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// A compact progress strip shown while a rescan runs behind results that are already on screen.
struct RescanStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.scanning, model.root != nil {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(model.showingCachedResults ? "Showing results from \(stamp). Checking again…" : "Rescanning…")
                if let p = model.progress {
                    Text("\(p.files.formatted()) files · \(p.bytes.formattedBytes)").monospacedDigit().foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                Spacer()
                Button("Stop") { model.cancelScan() }.controlSize(.small)
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var stamp: String {
        guard let d = model.lastScan else { return "the last scan" }
        return d.formatted(.relative(presentation: .named))
    }
}

struct FullDiskAccessBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock.trianglebadge.exclamationmark").font(.title2).foregroundStyle(Safety.review.color)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Give Diskski Full Disk Access for complete results").font(.headline)
                Text("Without it, macOS hides Mail, Messages, Safari and other apps' data, so part of System Data can't be measured. Turn on Diskski in the list, then rescan.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Open Settings") { model.openFullDiskAccessSettings() }
        }
        .padding(14)
        .background(Safety.review.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// A size that may be a lower bound (part unreadable) or unknown.
struct SizeText: View {
    let size: Int64?
    var incomplete = false

    var body: some View {
        HStack(spacing: 4) {
            if incomplete {
                Image(systemName: "lock.fill").font(.caption).foregroundStyle(Safety.review.color)
                    .help("Some folders inside couldn't be read, so it's at least this big. Full Disk Access shows the rest.")
            }
            Text(incomplete ? "≥ \(size.formattedBytes)" : size.formattedBytes).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(incomplete ? "at least \(size.formattedBytes)" : size.formattedBytes)
    }
}

/// Hides an inspector when the detail area is too narrow for the table and brings it back when there's room,
/// unless the user closed it. Measured on the whole detail (inspector included), so opening it can't flip the decision.
struct AutoInspector: ViewModifier {
    @Binding var show: Bool
    @Binding var autoHidden: Bool

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width < 900 && show {
                show = false
                autoHidden = true
            } else if width >= 980 && autoHidden {
                show = true
                autoHidden = false
            }
        }
    }
}
