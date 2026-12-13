import SwiftUI
import DiskskiKit

struct SystemDataView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.root == nil {
                NeedsScanView()
            } else if let b = model.breakdown {
                ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        intro(b)
                        if !model.hasFullDiskAccess { FullDiskAccessBanner() }
                        ForEach(SystemLocation.Group.allCases, id: \.self) { group in
                            let rows = b.inSystemData.filter { $0.location.group == group && ($0.size > 0 || $0.incomplete) }.sorted { $0.size > $1.size }
                            if !rows.isEmpty { section(group.rawValue, rows: rows, maxSize: maxSize(b)) }
                        }
                        everythingElse(b)
                        hiddenVolumes(b)
                        countedElsewhere(b)
                        notMeasured(b)
                    }
                    .padding(24)
                    .frame(maxWidth: 1000)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: model.expandedLocation) { _, id in
                    // Bring an opened row's details on screen.
                    if let id { withAnimation(.snappy) { proxy.scrollTo(id, anchor: .top) } }
                }
                .onAppear { if let id = model.expandedLocation { proxy.scrollTo(id, anchor: .top) } }
                }
            }
        }
        .navigationTitle("System Data")
    }

    private func maxSize(_ b: UsageBreakdown) -> Double { Double(b.locations.map(\.size).max() ?? 1) }

    // MARK: Header

    private func intro(_ b: UsageBreakdown) -> some View {
        let helpers = b.helperVolumes.reduce(0) { $0 + $1.used }
        let rated = Dictionary(grouping: b.inSystemData, by: \.location.verdict.safety).mapValues { $0.reduce(0) { $0 + $1.size } }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("System Data").font(.largeTitle.weight(.bold))
                Spacer()
                Text(b.systemData.formattedBytes).font(.title.weight(.semibold)).monospacedDigit()
            }
            Text("System Settings lumps everything that isn't an app, document or photo into “System Data”. Here it's taken apart: each row says what it is, whether it can go, and the right way to remove it.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: 720, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            FlowLayout(spacing: 14) {
                ForEach(Safety.allCases, id: \.self) { s in
                    if let total = rated[s], total > 0 { chip(SafetyBadge(safety: s, compact: true), total) }
                }
                chip(Label("Not rated", systemImage: "questionmark.circle").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary), b.everythingElse)
                if helpers > 0 {
                    chip(Label("Hidden volumes", systemImage: "internaldrive").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary), helpers)
                }
            }
            Text("These add up to \(b.systemData.formattedBytes). Developer files, Mail, iCloud and the Trash are counted under their own Overview categories and listed at the end.")
                .font(.callout).foregroundStyle(.secondary)
            if model.safeInSystemData > 0 {
                HStack(spacing: 8) {
                    Image(systemName: Safety.safe.symbol).foregroundStyle(Safety.safe.color).accessibilityHidden(true)
                    Text("Of this, \(model.safeInSystemData.formattedBytes) is safe to remove now — mostly app caches inside folders rated Keep.")
                    Button("Review in Clean Up") { model.section = .cleanup }.buttonStyle(.link)
                }
                .font(.callout)
                .padding(10)
                .background(Safety.safe.color.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    private func chip(_ label: some View, _ size: Int64) -> some View {
        HStack(spacing: 6) {
            label
            Text(size.formattedBytes).monospacedDigit().foregroundStyle(.secondary)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    // MARK: Rows

    private func section(_ title: String, rows: [MeasuredLocation], maxSize: Double) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.title3.weight(.semibold)).padding(.bottom, 6)
            ForEach(rows) { row in
                LocationRow(row: row, maxSize: maxSize).id(row.id)
                Divider()
            }
        }
    }

    private func everythingElse(_ b: UsageBreakdown) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Everything else").font(.title3.weight(.semibold))
            infoRow(title: "Other app settings, other users and system-wide files", size: b.everythingElse, safety: nil,
                    text: "Scanned System Data that isn't one of the places above: app settings and small databases in ~/Library, other accounts' files, /Library and /usr/local. Browse the disk to see it folder by folder.",
                    action: ("Browse the disk", { if let r = model.root { model.browse(r.path) } }))
        }
    }

    @ViewBuilder
    private func hiddenVolumes(_ b: UsageBreakdown) -> some View {
        if b.helperVolumes.contains(where: { $0.used > 0 }) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Hidden macOS volumes").font(.title3.weight(.semibold))
                ForEach(b.helperVolumes.filter { $0.used > 0 }) { vol in
                    infoRow(title: vol.friendlyName, size: vol.used, safety: .system,
                            text: vol.roles.contains("VM") ? "Swap space macOS uses when memory is full. Quitting heavy apps or restarting shrinks it."
                                : "A hidden volume macOS needs to start up, update or recover. Managed automatically.")
                }
            }
        }
    }

    @ViewBuilder
    private func countedElsewhere(_ b: UsageBreakdown) -> some View {
        let rows = b.countedElsewhere.filter { $0.size > 0 }.sorted { $0.size > $1.size }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Counted in other Overview categories").font(.title3.weight(.semibold))
                Text("Often thought of as system files, but Overview shows these under Developer, Mail & Messages, iCloud, the Trash or your home folder — so they aren't part of the total above.")
                    .font(.callout).foregroundStyle(.secondary).padding(.bottom, 6)
                ForEach(rows) { row in
                    LocationRow(row: row, maxSize: maxSize(b))
                    Divider()
                }
            }
        }
    }

    private func notMeasured(_ b: UsageBreakdown) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Not measured (outside the total above)").font(.title3.weight(.semibold))
            infoRow(title: "Time Machine local snapshots" + (model.snapshots.isEmpty ? "" : " (\(model.snapshots.count))"), size: nil, safety: .review,
                    text: model.snapshots.isEmpty
                        ? "No local snapshots right now."
                        : "Hourly safety copies Time Machine keeps while your backup disk is away. macOS deletes them on its own when space runs low or after 24 hours. To delete them now, run the command in Terminal.",
                    command: model.snapshots.isEmpty ? nil : "tmutil thinlocalsnapshots / 999999999999 4")
            infoRow(title: "Snapshots, purgeable space and unreadable folders", size: b.unmeasured.map { max(0, $0) }, safety: nil,
                    text: b.unmeasured == nil
                        ? "Couldn't read the data volume's size from diskutil, so this can't be worked out."
                        : "What the disk reports as used minus what the scan could measure: snapshot data, files macOS marked purgeable, and folders Diskski isn't allowed to read\(model.hasFullDiskAccess ? "" : " (grant Full Disk Access to measure more)"). It's an estimate.")
        }
    }

    private func infoRow(title: String, size: Int64?, safety: Safety?, text: String, command: String? = nil,
                         action: (String, () -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Text(title).font(.body.weight(.medium))
                if let safety { SafetyBadge(safety: safety, compact: true) }
                Spacer()
                if let size { Text(size.formattedBytes).monospacedDigit() }
            }
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let command {
                HStack {
                    Text(command).font(.callout.monospaced()).textSelection(.enabled)
                    Button("Copy") { model.copy(command) }
                }
            }
            if let action { Button(action.0, action: action.1) }
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .contain)
    }
}

/// One expandable catalog row, laid out in fixed columns so badges and bars line up.
private struct LocationRow: View {
    @Environment(AppModel.self) private var model
    let row: MeasuredLocation
    let maxSize: Double

    private var expanded: Bool { model.expandedLocation == row.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.snappy) { model.expandedLocation = expanded ? nil : row.id }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                    Text(row.location.title).font(.body.weight(.medium))
                        .lineLimit(1).truncationMode(.tail)
                        .frame(minWidth: 160, idealWidth: 300, maxWidth: 300, alignment: .leading)
                        .help(row.location.title)
                    SafetyBadge(safety: row.location.verdict.safety, compact: true)
                        .frame(width: 84, alignment: .leading)
                    SizeBar(fraction: Double(row.size) / max(maxSize, 1), color: row.location.verdict.safety.color)
                        .frame(minWidth: 60)
                    SizeText(size: row.size, incomplete: row.incomplete).frame(width: 96, alignment: .trailing)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(row.location.title), \(row.location.verdict.safety.label), \(row.size.formattedBytes)")
            .accessibilityHint(expanded ? "Collapse" : "Show details and actions")

            if expanded { detail.padding(.leading, 24) }
        }
        .padding(.vertical, 9)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(row.location.verdict.reason).fixedSize(horizontal: false, vertical: true)
            if let elsewhere = row.countedIn {
                Text("Counted under “\(elsewhere.title)” on the Overview.").font(.callout).foregroundStyle(.secondary)
            }
            if row.id == "assets" {
                DownloadedAssetControls()
                Divider()
            }
            ForEach(row.parts) { part in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(model.tildePath(part.path)).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        Spacer()
                        SizeText(size: part.size, incomplete: part.incomplete).foregroundStyle(.secondary)
                    }
                    ActionButtons(node: part.node, path: part.path, verdict: model.verdict(for: part.node), showBrowse: true)
                        .controlSize(.small)
                }
            }
        }
        .padding(12)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }
}

extension CategoryID {
    var title: String {
        switch self {
        case .macOS: "macOS"
        case .apps: "Applications"
        case .documents: "Documents & Desktop"
        case .downloads: "Downloads"
        case .media: "Photos, Movies & Music"
        case .icloud: "iCloud & cloud drives"
        case .mail: "Mail & Messages"
        case .developer: "Developer"
        case .home: "Projects & hidden folders in Home"
        case .trash: "Trash"
        case .systemData: "System Data"
        case .otherVolumes: "Other volumes"
        case .notMeasured: "Not measured"
        }
    }
}

/// Only open system-owned controls. Never modify preferences or remove protected assets.
private struct DownloadedAssetControls: View {
    @Environment(AppModel.self) private var model
    @State private var failedDestination: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()
            HStack {
                Text("Manage downloads").font(.headline)
                Spacer()
                Button("Rescan", systemImage: "arrow.clockwise") { model.startScan() }
                    .disabled(!model.canScan)
            }
            destination(intelligenceTitle, icon: "sparkles",
                        hint: intelligenceHint,
                        url: URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension")!)
            destination("Downloaded voices", icon: "waveform",
                        hint: voiceHint,
                        url: URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent")!)
            destination("Dictionaries", icon: "book",
                        hint: "In Dictionary › Settings, uncheck sources you don’t use.",
                        url: URL(fileURLWithPath: "/System/Applications/Dictionary.app"))
            destination("Fonts", icon: "textformat",
                        hint: "In Font Book, select an optional font and choose Deactivate or Remove if available. System fonts are protected.",
                        url: URL(fileURLWithPath: "/System/Applications/Font Book.app"))
        }
        .controlSize(.small)
        .alert("Couldn’t open \(failedDestination ?? "settings")", isPresented: Binding(
            get: { failedDestination != nil }, set: { if !$0 { failedDestination = nil } }
        )) { Button("OK") { failedDestination = nil } } message: {
            Text("Follow the steps shown next to the button to open it manually.")
        }
    }

    private var voiceHint: String {
        if #available(macOS 26, *) {
            return "In Accessibility › Read & Speak, click ⓘ beside System voice, then the voice name. Swipe left on a downloaded voice and choose Delete."
        }
        return "In Accessibility › Spoken Content, open System voice to manage downloaded voices."
    }

    private var intelligenceTitle: String {
        #if arch(x86_64)
        return "Siri"
        #else
        if #available(macOS 15.1, *) { return "Apple Intelligence & Siri" }
        return "Siri"
        #endif
    }

    private var intelligenceHint: String {
        if intelligenceTitle == "Siri" { return "Open Siri in System Settings to turn it off or change its voice." }
        if #available(macOS 27, *) {
            return "In System Settings › Siri, choose Turn Off Siri and confirm. This also turns off Siri AI."
        }
        return "In System Settings › Apple Intelligence & Siri, turn off Apple Intelligence or Siri and confirm."
    }

    private func destination(_ title: String, icon: String, hint: String, url: URL) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).frame(width: 20).foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button("Open", systemImage: "arrow.up.forward") {
                if !NSWorkspace.shared.open(url) { failedDestination = title }
            }
            .accessibilityLabel("Open \(title)")
        }
    }
}
