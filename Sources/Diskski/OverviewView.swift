import SwiftUI
import DiskskiKit

struct OverviewView: View {
    @Environment(AppModel.self) private var model
    @State private var hovered: CategoryID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !model.hasFullDiskAccess { FullDiskAccessBanner() }
                diskHeader
                if model.root == nil {
                    NeedsScanView().frame(minHeight: 300)
                } else {
                    summaryCards
                    categoryList
                }
            }
            .padding(24)
            .frame(maxWidth: 1000)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Overview")
    }

    private var categories: [UsageCategory] { model.breakdown?.categories ?? [] }

    private var diskHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Macintosh HD").font(.largeTitle.weight(.bold))
                Spacer()
                if let d = model.disk {
                    Text("\(d.available.formattedBytes) free of \(d.total.formattedBytes)")
                        .font(.title3).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if let d = model.disk {
                usageBar(disk: d)
                if !categories.isEmpty { legend }
                if d.purgeable > 0 {
                    Text("Another \(d.purgeable.formattedBytes) is purgeable — macOS frees it automatically when space runs low.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                ProgressView().frame(height: 28)
            }
        }
    }

    private func usageBar(disk: DiskInfo) -> some View {
        let segments = categories.filter { ($0.size ?? 0) > 0 }
        let total = max(Double(disk.total), 1)
        return GeometryReader { geo in
            HStack(spacing: 1.5) {
                if segments.isEmpty {
                    Rectangle().fill(Color.gray.gradient).frame(width: geo.size.width * Double(disk.used) / total)
                } else {
                    ForEach(segments) { seg in
                        Rectangle()
                            .fill(seg.id.color.gradient)
                            .opacity(hovered == nil || hovered == seg.id ? 1 : 0.35)
                            .frame(width: max(1, geo.size.width * Double(seg.size ?? 0) / total))
                            .help("\(seg.name): \(seg.size.formattedBytes)")
                            .onHover { hovered = $0 ? seg.id : nil }
                    }
                }
                Spacer(minLength: 0)
            }
            .background(Color.secondary.opacity(0.15))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .animation(.easeInOut(duration: 0.4), value: model.treeVersion)
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel("Disk usage: \(disk.used.formattedBytes) used, \(disk.available.formattedBytes) free")
    }

    private var legend: some View {
        let items = categories.filter { ($0.size ?? 0) > 0 }.sorted { ($0.size ?? 0) > ($1.size ?? 0) }
        return FlowLayout(spacing: 12) {
            ForEach(items) { c in
                HStack(spacing: 5) {
                    Circle().fill(c.id.color).frame(width: 9, height: 9)
                    Text(c.name).font(.caption).foregroundStyle(.secondary)
                }
                .onHover { hovered = $0 ? c.id : nil }
            }
        }
        .accessibilityHidden(true)
    }

    /// Four across when there's room, otherwise two by two (never three and one).
    private var summaryCards: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { cards }
            Grid(horizontalSpacing: 14, verticalSpacing: 14) {
                GridRow { safeCard; reviewCard }
                GridRow { systemCard; trashCard }
            }
        }
    }

    @ViewBuilder private var cards: some View { safeCard; reviewCard; systemCard; trashCard }

    private var safeCard: some View {
        card(title: Safety.safe.label, value: model.reclaimableSafe.formattedBytes, symbol: Safety.safe.symbol, tint: Safety.safe.color,
             note: "Caches, build data and installers that come back on their own\(stampSuffix).") {
            Button("Review in Clean Up") { model.section = .cleanup }.buttonStyle(.link)
        }
    }

    private var reviewCard: some View {
        card(title: Safety.review.label, value: model.reviewTotal.formattedBytes, symbol: Safety.review.symbol, tint: Safety.review.color,
             note: "Old archives, downloads and leftovers that may be yours to keep.") {
            Button("See Review first items") { model.section = .cleanup }.buttonStyle(.link)
        }
    }

    private var systemCard: some View {
        card(title: "System Data", value: (model.breakdown?.category(.systemData)?.size).formattedBytes, symbol: "gearshape.2.fill", tint: .secondary,
             note: "What's inside it, and what can go.") {
            Button("Explain System Data") { model.section = .systemData }.buttonStyle(.link)
        }
    }

    private var trashCard: some View {
        card(title: "In the Trash", value: model.trashSize == 0 ? "Empty" : model.trashSize.formattedBytes, symbol: "trash.fill", tint: CategoryID.trash.color,
             note: "Only freed once the Trash is emptied.") {
            EmptyTrashButton(compact: true).controlSize(.small)
        }
    }

    private var stampSuffix: String {
        guard let d = model.lastScan else { return "" }
        return Calendar.current.isDateInToday(d) ? ", as of \(d.formatted(date: .omitted, time: .shortened))" : ", as of \(d.formatted(date: .abbreviated, time: .shortened))"
    }

    private func card<Action: View>(title: String, value: String, symbol: String, tint: Color, note: String, @ViewBuilder action: () -> Action) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).foregroundStyle(tint).font(.headline)
            Text(value).font(.system(size: 28, weight: .bold, design: .rounded)).monospacedDigit()
                .contentTransition(.numericText())
                .animation(.snappy, value: value)
            Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            action()
        }
        .padding(16)
        .frame(minWidth: 190, maxWidth: .infinity, minHeight: 168, alignment: .topLeading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }

    private var categoryList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("What's using space").font(.title2.weight(.semibold)).padding(.bottom, 8)
            let maxSize = Double(categories.compactMap(\.size).max() ?? 1)
            ForEach(categories.filter { $0.size != 0 }.sorted { ($0.size ?? 0) > ($1.size ?? 0) }) { cat in
                row(cat, maxSize: maxSize)
                Divider()
            }
            footer.padding(.top, 10)
        }
    }

    private func row(_ cat: UsageCategory, maxSize: Double) -> some View {
        HStack(spacing: 14) {
            Image(systemName: cat.id.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(cat.id.color.gradient, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(cat.name).font(.body.weight(.medium))
                Text(cat.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            SizeBar(fraction: Double(cat.size ?? 0) / max(maxSize, 1), color: cat.id.color)
                .frame(minWidth: 60, maxWidth: 220)
            SizeText(size: cat.size, incomplete: cat.incomplete)
                .frame(width: 96, alignment: .trailing)
            Group {
                switch cat.id {
                case .systemData, .notMeasured: Button("Details") { model.section = .systemData }
                case .trash: EmptyTrashButton(compact: true)
                default:
                    if let p = cat.browsePath { Button("Browse") { model.browse(p) } } else { Color.clear.frame(height: 1) }
                }
            }
            .frame(width: 110, alignment: .trailing)
        }
        .padding(.vertical, 9)
        .background(hovered == cat.id ? Color.accentColor.opacity(0.06) : .clear)
        .onHover { hovered = $0 ? cat.id : nil }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let over = model.breakdown?.overcount, over > 0 {
                Label("The scan counted \(over.formattedBytes) more than the disk reports: cloned files (APFS copies that share space) are counted once per copy, so some figures are upper bounds.",
                      systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if model.breakdown?.volumesKnown == false {
                Label("macOS and volume sizes couldn't be read from diskutil, so they show as Unknown.", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let last = model.lastScan {
                let when = Calendar.current.isDateInToday(last) ? last.formatted(date: .omitted, time: .shortened) : last.formatted(date: .abbreviated, time: .shortened)
                let took = model.scanDuration.map { " in \(Duration.seconds($0.rounded()).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated)))" } ?? ""
                Text("Scanned \(when)\(took). Sizes are space used on disk; ≥ means part of it couldn't be read.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// Wraps its children onto new lines (for the legend).
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { x = 0; y += rowHeight + 4; rowHeight = 0 }
            x += size.width + spacing
            maxX = max(maxX, x)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { x = bounds.minX; y += rowHeight + 4; rowHeight = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
