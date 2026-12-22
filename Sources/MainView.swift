import ServiceManagement
import SwiftUI

struct MainView: View {
    @ObservedObject var model: Model
    @State private var editingFolders = false

    var body: some View {
        let status = model.status
        VStack(alignment: .leading, spacing: 12) {
            header(status)
            if model.folders.isEmpty {
                welcome
            } else {
                if !status.dirty.isEmpty { warning(status) }
                HStack {
                    Text(L("Unused for \(model.days) days or more"))
                    Spacer()
                    Stepper(L("Unused for \(model.days) days or more"), value: model.$days, in: 1...90).labelsHidden()
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        section(L("Unused"), status.stale)
                        section(L("Recently used"), status.trees.filter { !$0.isStale(days: model.days) })
                    }
                }
                .frame(minHeight: 160)
                footer(status)
            }
        }
        .padding(16)
        .frame(minWidth: 400, idealWidth: 440, minHeight: 420, idealHeight: 640)
        .disabled(model.busy != nil)
        .onChange(of: model.days) { model.publish() }
        .sheet(isPresented: $editingFolders) { FoldersView(model: model) }
    }

    private var welcome: some View {
        ContentUnavailableView {
            Label(L("No folders yet"), systemImage: "folder.badge.plus")
        } description: {
            Text(L("Choose the folders that contain your Git repositories."))
        } actions: {
            Button(L("Choose folders…")) { model.chooseFolders() }.controlSize(.large).buttonStyle(.borderedProminent)
        }
        .frame(maxHeight: .infinity)
    }

    private func header(_ status: Status) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "\(status.trees.count)").font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit()
            VStack(alignment: .leading, spacing: 1) {
                Text((status.trees.count == 1 ? L("Worktree") : L("Worktrees")) + (worktreeSize(status.trees).map { " · \($0)" } ?? "")).font(.headline)
                Text(Dictionary(grouping: status.trees, by: \.repoName).sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }
                    .map { "\($0.key) \($0.value.count)" }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Menu {
                Button(L("Folders…")) { editingFolders = true }
                Button(L("Check and measure again")) { model.note = nil; Task { await model.refresh(measureAll: true) } }
                Toggle(L("Start at login"), isOn: Binding(
                    get: { SMAppService.mainApp.status == .enabled },
                    set: { on in
                        do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
                        catch { model.show(error.localizedDescription, isError: true) }
                    }))
                Divider()
                Button(L("Quit")) { NSApp.terminate(nil) }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel(L("Menu"))
        }
    }

    private func warning(_ status: Status) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("\(status.dirty.count) uncommitted")).bold()
                Text(status.dirty.map(\.name).joined(separator: ", ")).font(.caption).lineLimit(2)
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder private func section(_ title: String, _ trees: [Worktree]) -> some View {
        if !trees.isEmpty {
            HStack { Text(verbatim: "\(title) · \(trees.count)"); Spacer(); Text(worktreeSize(trees) ?? "") }
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(trees) { row($0) }
        }
    }

    private func row(_ tree: Worktree) -> some View {
        HStack(spacing: 8) {
            tree.state.icon.font(.title2)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(tree.name).lineLimit(1).truncationMode(.middle)
                    tree.agent?.icon(size: 16)
                }
                detail(tree).font(.caption).lineLimit(1)
            }
            Spacer()
            Text(worktreeSize([tree]) ?? "–").monospacedDigit().foregroundStyle(.secondary)
            Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: tree.path)]) }
                label: { Image(systemName: "folder") }
                .disabled(tree.missing).help(L("Show in Finder")).accessibilityLabel("\(tree.name): " + L("Show in Finder"))
            Button { model.confirmAndRemove(tree) } label: { Image(systemName: "trash") }
                .disabled(!tree.removable).help(L("Remove")).accessibilityLabel("\(tree.name): " + L("Remove"))
        }
        .buttonStyle(.borderless)
        .help(tree.error ?? tree.path)
    }

    private func detail(_ tree: Worktree) -> Text {
        let open = [
            tree.error == nil ? nil : L("unreadable"),
            tree.operation.map { L("\($0) in progress") },
            tree.locked ? L("locked") : nil,
            tree.changes.isEmpty ? nil : L("\(tree.changes.count) uncommitted"),
            tree.unpushed == 0 ? nil : L("\(tree.unpushed) commits not pushed"),
        ].compactMap { $0 }
        let info = Text(verbatim: "\(tree.repoName) · \(tree.age)").foregroundStyle(.secondary)
        return open.isEmpty ? info : Text(open.joined(separator: ", ")).bold() + Text(verbatim: " · ") + info
    }

    @ViewBuilder private func footer(_ status: Status) -> some View {
        if let busy = model.busy {
            HStack { ProgressView().controlSize(.small); Text(busy).font(.caption).lineLimit(1) }.frame(height: 28)
        } else {
            Button { model.confirmAndRemoveSafe() } label: {
                Text(status.safe.isEmpty ? L("Nothing to clean up safely") : cleanupTitle(status) + "…").frame(maxWidth: .infinity)
            }
            .controlSize(.large).disabled(status.safe.isEmpty)
        }
        if let note = model.note {
            Label(note, systemImage: model.noteIsError ? "xmark.octagon.fill" : "checkmark.circle.fill")
                .font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct FoldersView: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Folders")).font(.headline)
            Text(L("Repositories are searched for in these folders. Their worktrees may be anywhere.")).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(model.folders, id: \.self) { folder in
                        HStack {
                            Image(systemName: "folder").foregroundStyle(.secondary)
                            Text((folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).help(folder)
                            Spacer()
                            if !isReadable(folder) { Text(L("not readable")).font(.caption.bold()).foregroundStyle(.orange) }
                            Button { model.removeFolder(folder) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless).help(L("Remove from list")).accessibilityLabel("\(folder): " + L("Remove from list"))
                        }
                    }
                }
            }
            .frame(height: 160)
            HStack {
                Button(L("Choose folders…")) { model.chooseFolders() }
                Spacer()
                Button(L("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 400)
    }
}
