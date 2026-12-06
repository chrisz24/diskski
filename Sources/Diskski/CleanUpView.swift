import SwiftUI
import DiskskiKit

struct CleanUpView: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false

    var body: some View {
        Group {
            if model.root == nil {
                NeedsScanView()
            } else if model.recommendations.isEmpty {
                allClearState
            } else {
                VStack(spacing: 0) {
                    list
                    Divider()
                    bottomBar
                }
            }
        }
        .navigationTitle("Clean Up")
    }

    private var groups: [(Safety, [Recommendation])] {
        Safety.allCases.compactMap { s in
            let items = model.recommendations.filter { $0.verdict.safety == s }
            return items.isEmpty ? nil : (s, items)
        }
    }

    private var list: some View {
        List {
            Section { header }
            ForEach(groups, id: \.0) { safety, items in
                Section {
                    ForEach(items) { rec in row(rec) }
                } header: {
                    sectionHeader(safety, items)
                }
            }
            Section { allClear }
        }
        .listStyle(.inset)
    }

    // MARK: Header and footer

    private var allClearState: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark.shield.fill").font(.system(size: 56)).foregroundStyle(Safety.safe.color)
                .accessibilityHidden(true)
            Text("All clean").font(.largeTitle.weight(.bold))
            Text("Nothing safe to remove right now\(model.lastScan.map { ". Last checked \($0.formatted(date: .omitted, time: .shortened))" } ?? "")."
                 + " The big space is in System Data and your own files.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            HStack(spacing: 12) {
                Button("Explain System Data") { model.section = .systemData }
                Button("See Large Files") { model.section = .largeFiles }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(model.reclaimableSafe.formattedBytes) safe to free right now")
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .contentTransition(.numericText())
            Text("Everything here goes to the Trash, so you can put it back until you empty it. Safe items come back on their own; Review items may be yours to keep.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: 640, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var allClear: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.reclaimableSafe < 500_000_000 {
                Label("Your Mac is already tidy. The big space is in System Data and your own files.", systemImage: "checkmark.seal.fill")
                    .foregroundStyle(Safety.safe.color)
            } else {
                Text("That's everything Diskski found that's safe or worth reviewing.").foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                Button("See System Data") { model.section = .systemData }.buttonStyle(.link)
                Button("See Large Files") { model.section = .largeFiles }.buttonStyle(.link)
            }
            Text("Listed: known caches and logs of 1 MB or more, and anything else safe or worth reviewing of 50 MB or more.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }

    private func sectionHeader(_ safety: Safety, _ items: [Recommendation]) -> some View {
        let movable = items.filter { !$0.needsPassword }
        let locked = items.filter(\.needsPassword).reduce(0) { $0 + $1.size }
        let ids = Set(movable.map(\.id))
        let chosen = ids.intersection(model.cleanupSelection)
        let state: Bool? = chosen.isEmpty ? false : (chosen == ids ? true : nil)
        let binding = Binding<Bool>(
            get: { state == true },
            set: { on in if on { model.cleanupSelection.formUnion(ids) } else { model.cleanupSelection.subtract(ids) } }
        )
        return HStack(spacing: 10) {
            Toggle(isOn: binding) { EmptyView() }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(ids.isEmpty)
                .overlay { if state == nil { Image(systemName: "minus").font(.caption.bold()).allowsHitTesting(false) } }
                .accessibilityLabel("Select all \(safety.label)")
                .accessibilityValue(state == true ? "all selected" : state == nil ? "some selected" : "none selected")
            SafetyBadge(safety: safety)
            Text(safety.explanation).foregroundStyle(.secondary).font(.callout)
            Spacer()
            Text(movable.reduce(0) { $0 + $1.size }.formattedBytes + (locked > 0 ? " · \(locked.formattedBytes) needs your password" : ""))
                .font(.callout).monospacedDigit().foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    // MARK: Rows

    private func row(_ rec: Recommendation) -> some View {
        let isOn = Binding(get: { model.cleanupSelection.contains(rec.id) },
                           set: { if $0 { model.cleanupSelection.insert(rec.id) } else { model.cleanupSelection.remove(rec.id) } })
        return HStack(alignment: .center, spacing: 12) {
            Toggle(isOn: isOn) { EmptyView() }
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(rec.needsPassword)
                .accessibilityLabel("\(rec.title), \(rec.size.formattedBytes), \(rec.verdict.safety.label)")
                .accessibilityHint(rec.needsPassword ? "Needs your password. Use Show in Finder." : rec.verdict.reason)
            FileIcon(path: rec.path, size: 30)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(rec.title).font(.body.weight(.medium))
                    Text(rec.verdict.kind).font(.callout).foregroundStyle(.secondary)
                    if rec.verdict.action == .trashContents {
                        Text("contents only").font(.caption).padding(.horizontal, 6).padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                            .help("The folder stays; what's inside goes to the Trash.")
                    }
                }
                Text(rec.verdict.reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Text(model.tildePath(rec.path)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if rec.needsPassword {
                    HStack(spacing: 8) {
                        Label("Owned by the system — needs your password, so remove it in Finder.", systemImage: "lock.fill")
                            .font(.caption).foregroundStyle(Safety.review.color)
                        Button("Show in Finder") { model.reveal(rec.path) }.controlSize(.small)
                    }
                }
            }
            .frame(maxWidth: 640, alignment: .leading)
            Spacer(minLength: 12)
            Text(rec.size.formattedBytes).font(.body.weight(.semibold)).monospacedDigit().frame(width: 84, alignment: .trailing)
            Button { model.reveal(rec.path) } label: { Image(systemName: "arrow.forward.circle") }
                .buttonStyle(.borderless)
                .font(.title3)
                .frame(width: 28, height: 28)
                .help("Show in Finder")
                .accessibilityLabel("Show \(rec.title) in Finder")
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onTapGesture { if !rec.needsPassword { isOn.wrappedValue.toggle() } }
        .contextMenu {
            Button("Show in Finder") { model.reveal(rec.path) }
            Button("Show in Browse") { model.browse(rec.path) }
            Button("Copy Path") { model.copy(rec.path) }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    // MARK: Bottom bar

    private var selectedItems: [Recommendation] { model.recommendations.filter { model.cleanupSelection.contains($0.id) } }

    private var bottomBar: some View {
        let items = selectedItems
        let total = items.reduce(0) { $0 + $1.size }
        let review = items.filter { $0.verdict.safety != .safe }
        return HStack {
            if model.busy {
                ProgressView().controlSize(.small)
                Text(model.busyText + "…")
            } else {
                Text(items.isEmpty ? "Tick items to remove them, or use Select All Safe." : "\(items.count) selected · \(total.formattedBytes)")
                    .foregroundStyle(items.isEmpty ? .secondary : .primary)
                    .monospacedDigit()
            }
            Spacer()
            Button("Select All Safe") {
                model.cleanupSelection.formUnion(model.recommendations.filter { $0.verdict.safety == .safe && !$0.needsPassword }.map(\.id))
            }
            .keyboardShortcut("a", modifiers: .command)
            Button(role: .destructive) { confirming = true } label: {
                Label("Move to Trash…", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .tint(review.isEmpty ? .accentColor : .red)
            .disabled(items.isEmpty || model.actionBlocker != nil)
            .help(items.isEmpty ? "Select at least one item above." : (model.actionBlocker ?? "Move the selected items to the Trash."))
            .accessibilityHint(items.isEmpty ? "Select at least one item above to enable." : (model.actionBlocker ?? ""))
            .keyboardShortcut(.delete, modifiers: .command)
            .confirmationDialog(confirmTitle(items, total), isPresented: $confirming) {
                Button("Move to Trash", role: .destructive) {
                    let nodes = items.compactMap(\.node)
                    model.cleanupSelection.removeAll()
                    Task { await model.trash(nodes) }
                }
            } message: {
                Text(confirmMessage(items, review))
            }
        }
        .padding(12)
        .background(.bar)
    }

    private func confirmTitle(_ items: [Recommendation], _ total: Int64) -> String {
        items.count == 1 ? "Move “\(items[0].title)” (\(total.formattedBytes)) to the Trash?"
                         : "Move \(items.count) items (\(total.formattedBytes)) to the Trash?"
    }

    private func confirmMessage(_ items: [Recommendation], _ review: [Recommendation]) -> String {
        let restore = "You can put everything back from the Trash (or with Undo) until you empty it."
        if review.isEmpty {
            return (items.count == 1 ? "It comes back on its own or can be downloaded again. " : "These come back on their own or can be downloaded again. ") + restore
        }
        let names = review.prefix(3).map { "“\($0.title)”" }.joined(separator: ", ") + (review.count > 3 ? " and \(review.count - 3) more" : "")
        return "Includes \(review.count) item\(review.count == 1 ? "" : "s") marked Review first (\(names)), which may be your own files and won't come back on their own. " + restore
    }
}
