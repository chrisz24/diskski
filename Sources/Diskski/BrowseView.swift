import SwiftUI
import DiskskiKit

struct BrowseView: View {
    @Environment(AppModel.self) private var model
    @State private var showInspector = true
    /// The inspector was closed because the window got narrow (not by the user), so it comes back when there's room.
    @State private var inspectorAutoHidden = false
    @State private var filter = ""
    @State private var sortOrder = [KeyPathComparator(\FileNode.size, order: .reverse)]

    var body: some View {
        Group {
            if model.root == nil {
                NeedsScanView()
            } else if let folder = model.browseFolder {
                VStack(spacing: 0) {
                    header(folder)
                    Divider()
                    table(folder)
                    if folder.smallFilesCount > 0 && filter.isEmpty { smallFilesFooter(folder) }
                }
                .inspector(isPresented: $showInspector) {
                    SelectionInspector(nodes: selected(in: folder), fallback: folder)
                        .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
                }
            }
        }
        .modifier(AutoInspector(show: $showInspector, autoHidden: $inspectorAutoHidden))
        .navigationTitle(model.browseFolder.map(displayName) ?? "Browse")
        .searchable(text: $filter, placement: .toolbar, prompt: "Filter this folder")
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ControlGroup {
                    Button { model.goBack() } label: { Label("Back", systemImage: "chevron.left") }
                        .disabled(!model.canGoBack)
                        .keyboardShortcut("[", modifiers: .command)
                    Button { model.goForward() } label: { Label("Forward", systemImage: "chevron.right") }
                        .disabled(!model.canGoForward)
                        .keyboardShortcut("]", modifiers: .command)
                }
                .controlGroupStyle(.navigation)
            }
            ToolbarItem(placement: .navigation) {
                Button { model.goUp() } label: { Label("Enclosing Folder", systemImage: "arrow.up") }
                    .disabled(model.browseFolder?.parent == nil)
                    .keyboardShortcut(.upArrow, modifiers: .command)
                    .help("Enclosing folder (⌘↑)")
            }
            ToolbarItem {
                Button { showInspector.toggle(); inspectorAutoHidden = false } label: { Label("Inspector", systemImage: "sidebar.trailing") }
                    .help(showInspector ? "Hide Inspector" : "Show Inspector")
            }
        }
        .onChange(of: model.browseFolder) { filter = "" }
    }

    private func displayName(_ n: FileNode) -> String { n.parent == nil ? "Macintosh HD" : n.name }

    private func selected(in folder: FileNode) -> [FileNode] {
        folder.children.filter { model.browseSelection.contains($0.id) }
    }

    private func header(_ folder: FileNode) -> some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(folder.lineage, id: \.self) { n in
                        Button(displayName(n)) { model.show(folder: n) }
                            .buttonStyle(.borderless)
                            .foregroundStyle(n === folder ? .primary : .secondary)
                            .accessibilityLabel(n === folder ? "\(displayName(n)), current folder" : "Go to \(displayName(n))")
                        if n !== folder { Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary).accessibilityHidden(true) }
                    }
                }
            }
            .defaultScrollAnchor(.trailing)
            Spacer()
            Button { model.browse(model.home) } label: { Image(systemName: "house") }
                .buttonStyle(.borderless)
                .help("Go to your Home folder")
                .accessibilityLabel("Go to Home folder")
            HStack(spacing: 4) {
                Text("\(displayName(folder)) ·").foregroundStyle(.secondary)
                Text(folder.size.formattedBytes).font(.headline).monospacedDigit()
            }
            .accessibilityElement(children: .combine)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func rows(_ folder: FileNode) -> [FileNode] {
        model.browseChildren
            .filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
            .sorted(using: sortOrder)
    }

    private func table(_ folder: FileNode) -> some View {
        @Bindable var model = model
        let items = rows(folder)
        let maxSize = Double(folder.children.first?.size ?? 1)
        return Table(items, selection: $model.browseSelection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { n in
                let v = model.verdict(for: n)
                HStack(spacing: 8) {
                    FileIcon(path: n.path, size: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(n.name).lineLimit(1).truncationMode(.middle)
                        Text(v.kind).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    if n.unreadable {
                        Image(systemName: "lock.fill").foregroundStyle(Safety.review.color)
                            .help("Couldn't be read — macOS restricts it, or Full Disk Access is off.")
                    }
                    Spacer(minLength: 4)
                    if n.isDirectory && (!n.children.isEmpty || n.smallFilesCount > 0) {
                        Button { model.show(folder: n) } label: { Image(systemName: "chevron.right") }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Open “\(n.name)” (double-click or Return)")
                            .accessibilityLabel("Open \(n.name)")
                    }
                }
                .accessibilityElement(children: .combine)
            }
            .width(min: 180, ideal: 340)
            TableColumn("Size", value: \.size) { n in
                HStack(spacing: 8) {
                    SizeBar(fraction: Double(n.size) / max(maxSize, 1), color: model.verdict(for: n).safety.color).frame(minWidth: 0)
                    SizeText(size: n.size, incomplete: n.isIncomplete).frame(width: 84, alignment: .trailing)
                }
            }
            .width(min: 120, ideal: 220)
            TableColumn("Safety") { n in
                SafetyBadge(safety: model.verdict(for: n).safety, compact: true)
            }
            .width(min: 92, ideal: 92)
        }
        .contextMenu(forSelectionType: FileNode.ID.self) { ids in
            let nodes = folder.children.filter { ids.contains($0.id) }
            if nodes.count == 1, let n = nodes.first, n.isDirectory {
                Button("Open") { model.show(folder: n) }
            }
            if !nodes.isEmpty {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(nodes.map(\.url)) }
                Button("Copy Path") { model.copy(nodes.map(\.path).joined(separator: "\n")) }
            }
        } primaryAction: { ids in
            if let n = folder.children.first(where: { ids.contains($0.id) }), n.isDirectory { model.show(folder: n) }
        }
    }

    private func smallFilesFooter(_ folder: FileNode) -> some View {
        HStack {
            Image(systemName: "doc.on.doc").foregroundStyle(.secondary).accessibilityHidden(true)
            Text("Plus \(folder.smallFilesCount.formatted()) smaller files (under 1 MB each) taking \(folder.smallFilesSize.formattedBytes), counted but not listed one by one.")
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

/// Inspector for one item, several items, or (with nothing selected) the folder itself.
struct SelectionInspector: View {
    @Environment(AppModel.self) private var model
    let nodes: [FileNode]
    let fallback: FileNode?
    @State private var confirming = false

    var body: some View {
        if nodes.count > 1 {
            multi
        } else if let n = nodes.first ?? fallback {
            ItemInspector(node: n)
        } else {
            ContentUnavailableView("Select a file", systemImage: "doc", description: Text("See what it is and whether it's safe to remove."))
        }
    }

    private var multi: some View {
        let trashable = nodes.filter { model.verdict(for: $0).canTrash && model.verdict(for: $0).action == .trash }
        let total = nodes.reduce(0) { $0 + $1.size }
        let movable = trashable.reduce(0) { $0 + $1.size }
        let worst = trashable.map { model.verdict(for: $0).safety }.max() ?? .safe
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("\(nodes.count) items").font(.title3.weight(.semibold))
                Text(total.formattedBytes).font(.system(size: 26, weight: .bold, design: .rounded)).monospacedDigit()
                ForEach(Safety.allCases, id: \.self) { s in
                    let group = nodes.filter { model.verdict(for: $0).safety == s }
                    if !group.isEmpty {
                        HStack {
                            SafetyBadge(safety: s, compact: true)
                            Text("\(group.count) · \(group.reduce(0) { $0 + $1.size }.formattedBytes)").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                Divider()
                if trashable.isEmpty {
                    Text("None of these can be moved by Diskski: they're kept for apps or part of macOS.").foregroundStyle(.secondary)
                } else {
                    if trashable.count < nodes.count {
                        Text("\(nodes.count - trashable.count) of them can't be moved (Keep or System) and will be left alone.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Button(role: .destructive) { confirming = true } label: {
                        Label("Move \(trashable.count) to Trash…", systemImage: "trash")
                    }
                    .disabled(model.actionBlocker != nil)
                    .help(model.actionBlocker ?? "")
                    .confirmationDialog("Move \(trashable.count) item\(trashable.count == 1 ? "" : "s") (\(movable.formattedBytes)) to the Trash?", isPresented: $confirming) {
                        Button("Move to Trash", role: .destructive) { Task { await model.trash(trashable) } }
                    } message: {
                        Text(worst == .safe ? "These are rebuilt automatically. You can put them back until you empty the Trash."
                                            : "Some are marked Review first and may be your own files. You can put them back from the Trash (or with Undo) until you empty it.")
                    }
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(nodes.map(\.url)) }
            }
            .padding(16)
        }
    }
}

/// Details and actions for one item, used by Browse and Large Files.
struct ItemInspector: View {
    @Environment(AppModel.self) private var model
    let node: FileNode
    var showBrowse = false

    var body: some View {
        let v = model.verdict(for: node)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    FileIcon(path: node.path, size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(node.parent == nil ? "Macintosh HD" : node.name).font(.title3.weight(.semibold)).lineLimit(2)
                        Text(v.kind).foregroundStyle(.secondary)
                    }
                }
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow { Text("Size").foregroundStyle(.secondary); SizeText(size: node.size, incomplete: node.isIncomplete) }
                    if node.isDirectory {
                        GridRow { Text("Files").foregroundStyle(.secondary); Text(node.fileCount.formatted()).monospacedDigit() }
                    }
                    if let m = node.modified {
                        GridRow { Text("Modified").foregroundStyle(.secondary); Text(m.formatted(date: .abbreviated, time: .shortened)) }
                    }
                    GridRow(alignment: .top) {
                        Text("Where").foregroundStyle(.secondary)
                        Text(model.tildePath(node.path)).textSelection(.enabled).font(.callout)
                    }
                }
                Divider()
                SafetyBadge(safety: v.safety)
                Text(v.reason).fixedSize(horizontal: false, vertical: true)
                if node.isIncomplete {
                    Label("\(node.unreadableCount) folder(s) inside couldn't be read, so it may be bigger.", systemImage: "lock.fill")
                        .font(.callout).foregroundStyle(Safety.review.color)
                }
                if node.isDirectory, node !== model.browseFolder, !showBrowse {
                    Button { model.show(folder: node) } label: { Label("Open", systemImage: "folder") }
                }
                ActionButtons(node: node.parent == nil ? nil : node, path: node.path, verdict: v, showBrowse: showBrowse, vertical: true)
            }
            .padding(16)
        }
        .id(node.id)
    }
}
