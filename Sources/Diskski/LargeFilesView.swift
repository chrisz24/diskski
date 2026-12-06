import SwiftUI
import DiskskiKit

struct LargeFilesView: View {
    @Environment(AppModel.self) private var model
    @State private var sortOrder = [KeyPathComparator(\FileNode.size, order: .reverse)]
    @State private var showInspector = true
    /// The inspector was closed because the window got narrow (not by the user), so it comes back when there's room.
    @State private var inspectorAutoHidden = false
    @State private var showFilterHelp = false

    var body: some View {
        Group {
            if model.root == nil {
                NeedsScanView()
            } else {
                VStack(spacing: 0) {
                    filterBar
                    Divider()
                    table
                }
                .inspector(isPresented: $showInspector) {
                    inspector.inspectorColumnWidth(min: 280, ideal: 320, max: 420)
                }
            }
        }
        .modifier(AutoInspector(show: $showInspector, autoHidden: $inspectorAutoHidden))
        .navigationTitle("Large Files")
        .toolbar {
            ToolbarItem {
                Button { showInspector.toggle(); inspectorAutoHidden = false } label: { Label("Inspector", systemImage: "sidebar.trailing") }
                    .help(showInspector ? "Hide Inspector" : "Show Inspector")
            }
        }
    }

    private var files: [FileNode] {
        model.largestFiles
            .filter { model.largeFilesFilter.matches(model.verdict(for: $0).safety) }
            .sorted(using: sortOrder)
    }

    private var selected: [FileNode] { model.largestFiles.filter { model.largeFileSelection.contains($0.id) } }

    @ViewBuilder
    private var inspector: some View {
        if selected.isEmpty {
            ContentUnavailableView("Select a file", systemImage: "doc", description: Text("See what it is and whether it's safe to remove. ⌘-click to select several."))
        } else if selected.count == 1, let n = selected.first {
            ItemInspector(node: n, showBrowse: true)
        } else {
            SelectionInspector(nodes: selected, fallback: nil)
        }
    }

    private var filterBar: some View {
        @Bindable var model = model
        let hidden = model.largestFiles.count - files.count
        return HStack(spacing: 12) {
            Picker("Show", selection: $model.largeFilesFilter) {
                ForEach(SafetyFilter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            .fixedSize()
            Spacer()
            Text("\(model.largestFiles.count) biggest files\(hidden > 0 ? " · \(hidden) hidden" : "")")
                .font(.callout).foregroundStyle(.secondary).lineLimit(1)
            Button { showFilterHelp.toggle() } label: { Image(systemName: "questionmark.circle") }
                .buttonStyle(.borderless)
                .accessibilityLabel("About this list")
                .popover(isPresented: $showFilterHelp) {
                    Text("The \(model.largestFiles.count) biggest single files on the disk. “Show” filters them by rating; System files are never offered for removal, and Keep files are managed from their app.")
                        .frame(width: 280).padding()
                }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var table: some View {
        @Bindable var model = model
        return Table(files, selection: $model.largeFileSelection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { n in
                HStack(spacing: 8) {
                    FileIcon(path: n.path)
                    Text(n.name).lineLimit(1).truncationMode(.middle)
                }
                .help(n.name)
            }
            .width(min: 260, ideal: 340)
            TableColumn("Size", value: \.size) { n in
                Text(n.size.formattedBytes).monospacedDigit()
            }
            .width(min: 70, ideal: 80)
            TableColumn("Safety") { n in
                SafetyBadge(safety: model.verdict(for: n).safety, compact: true)
            }
            .width(min: 92, ideal: 92)
            TableColumn("Folder") { n in
                let parent = (n.path as NSString).deletingLastPathComponent
                Text((parent as NSString).lastPathComponent)
                    .lineLimit(1)
                    .help(model.tildePath(parent))
            }
            .width(min: 80, ideal: 110)
            // Columns are never added or removed at runtime (that confuses the table's column state); the
            // Name column's minimum width keeps titles readable and the others shrink first.
            TableColumn("Modified") { n in
                Text(n.modified?.formatted(date: .numeric, time: .omitted) ?? "—").foregroundStyle(.secondary)
            }
            .width(min: 64, ideal: 76)
        }
        .contextMenu(forSelectionType: FileNode.ID.self) { ids in
            let nodes = model.largestFiles.filter { ids.contains($0.id) }
            if nodes.count == 1, let n = nodes.first {
                Button("Show in Browse") { model.browse(n.path) }
            }
            if !nodes.isEmpty {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(nodes.map(\.url)) }
                Button("Copy Path") { model.copy(nodes.map(\.path).joined(separator: "\n")) }
            }
        } primaryAction: { ids in
            if let n = model.largestFiles.first(where: { ids.contains($0.id) }) { model.browse(n.path) }
        }
    }
}
