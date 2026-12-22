import ServiceManagement
import SwiftUI

@MainActor func makeWindow(_ model: Model) -> NSWindow {
    let controller = NSHostingController(rootView: MainView(model: model))
    controller.sceneBridgingOptions = [.title, .toolbars]
    controller.title = L("Worktrees")  // the window follows this title, not the navigation title
    let window = NSWindow(contentViewController: controller)
    window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    window.toolbarStyle = .unified
    window.isReleasedWhenClosed = false
    window.setContentSize(NSSize(width: 480, height: 660))
    return window
}

struct MainView: View {
    @ObservedObject var model: Model
    @State private var editingFolders = false
    @State private var hovered: String?

    var body: some View {
        let status = model.status
        Group {
            if model.folders.isEmpty { welcome } else { list(status) }
        }
        .frame(minWidth: 420, minHeight: 420)
        .navigationSubtitle([L("\(status.trees.count) in total"), worktreeSize(status.trees)].compactMap { $0 }.joined(separator: " · "))
        .toolbar { toolbar }
        .onChange(of: model.days) { model.publish() }
        .sheet(isPresented: $editingFolders) { FoldersView(model: model) }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { model.note = nil; Task { await model.refresh(measureAll: true) } } label: { Label(L("Check and measure again"), systemImage: "arrow.clockwise") }
                .help(L("Check and measure again")).disabled(model.busy != nil)
            Button { editingFolders = true } label: { Label(L("Folders…"), systemImage: "folder.badge.gearshape") }
                .help(L("Choose which folders are searched for repositories"))
            Button { model.showsHelp.toggle() } label: { Label(L("Legend and help"), systemImage: "info.circle") }
                .help(L("Legend and help"))
                .popover(isPresented: $model.showsHelp, arrowEdge: .bottom) { HelpView() }
            Menu {
                Toggle(L("Start at login"), isOn: Binding(
                    get: { SMAppService.mainApp.status == .enabled },
                    set: { on in
                        do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
                        catch { model.show(error.localizedDescription, isError: true) }
                    }))
                Divider()
                Button(L("Quit")) { NSApp.terminate(nil) }
            } label: { Label(L("More"), systemImage: "ellipsis.circle") }
                .menuIndicator(.hidden)
                .help(L("More"))
        }
    }

    private var welcome: some View {
        ContentUnavailableView {
            Label(L("No folders yet"), systemImage: "folder.badge.plus")
        } description: {
            Text(L("Choose the folders that contain your Git repositories."))
        } actions: {
            Button(L("Choose folders…")) { model.chooseFolders() }.controlSize(.large).buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func list(_ status: Status) -> some View {
        List {
            Section {
                ForEach(status.stale) { row($0) }
                if status.stale.isEmpty { Text(L("None")).foregroundStyle(.tertiary) }
            } header: {
                HStack(spacing: 6) {
                    Text(L("Unused for \(model.days) days or more"))
                    Stepper(L("Unused for \(model.days) days or more"), value: model.$days, in: 1...90).labelsHidden().controlSize(.small)
                        .help(L("After how many days a worktree counts as unused"))
                    Spacer()
                    Text(worktreeSize(status.stale) ?? "")
                }
            }
            let recent = status.trees.filter { !$0.isStale(days: model.days) }
            if !recent.isEmpty {
                Section {
                    ForEach(recent) { row($0) }
                } header: {
                    HStack { Text(L("Recently used")); Spacer(); Text(worktreeSize(recent) ?? "") }
                }
            }
        }
        .listStyle(.inset)
        .disabled(model.busy != nil)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer(status) }
    }

    private func row(_ tree: Worktree) -> some View {
        HStack(spacing: 10) {
            tree.state.icon.font(.system(size: 18))
            VStack(alignment: .leading, spacing: 1) {
                Text(tree.name).lineLimit(1).truncationMode(.middle)
                detail(tree).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .help(tree.error ?? tree.path)
            Spacer(minLength: 0)
            AgentIcon(agent: tree.agent, size: 18)
            Text(worktreeSize([tree]) ?? "–").monospacedDigit().foregroundStyle(.secondary).frame(width: 58, alignment: .trailing)
            HStack(spacing: 8) {
                Button { reveal(tree) } label: { Image(systemName: "folder") }
                    .disabled(tree.missing).help(L("Show in Finder")).accessibilityLabel("\(tree.name): " + L("Show in Finder"))
                Button { model.confirmAndRemove(tree) } label: { Image(systemName: "trash") }
                    .disabled(!tree.removable).help(tree.removable ? L("Remove") : tree.state.explanation)
                    .accessibilityLabel("\(tree.name): " + L("Remove"))
            }
            .buttonStyle(.borderless)
            .opacity(hovered == tree.path ? 1 : 0.45)  // quiet, but always there to be found
        }
        .padding(.vertical, 3)
        .listRowSeparator(.hidden)
        .contentShape(Rectangle())
        .onHover { inside in if inside { hovered = tree.path } else if hovered == tree.path { hovered = nil } }
        .contextMenu {
            Button(L("Show in Finder")) { reveal(tree) }.disabled(tree.missing)
            Button(L("Remove")) { model.confirmAndRemove(tree) }.disabled(!tree.removable)
        }
    }

    private func reveal(_ tree: Worktree) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: tree.path)]) }

    private func detail(_ tree: Worktree) -> Text {
        let open = [
            tree.error == nil ? nil : L("unreadable"),
            tree.operation.map { L("\($0) in progress") },
            tree.nested.map { L("contains “\($0)”") },
            tree.locked ? L("locked") : nil,
            tree.changes.isEmpty ? nil : L("\(tree.changes.count) uncommitted"),
            tree.unpushed == 0 ? nil : L("\(tree.unpushed) commits not pushed"),
        ].compactMap { $0 }
        let info = Text(verbatim: "\(tree.repoName) · \(tree.age)")
        return open.isEmpty ? info : info + Text(verbatim: " · ") + Text(open.joined(separator: ", ")).foregroundStyle(.primary)
    }

    private func footer(_ status: Status) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                if let busy = model.busy {
                    ProgressView().controlSize(.small)
                    Text(busy).lineLimit(1)
                } else if let note = model.note {
                    Image(systemName: model.noteIsError ? "xmark.octagon.fill" : "checkmark.circle.fill").foregroundStyle(model.noteIsError ? .red : .green)
                    Text(note).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                } else if !status.dirty.isEmpty {
                    WorktreeState.uncommitted.icon.font(.system(size: 15))
                    Text(L("\(status.dirty.count) with uncommitted work")).foregroundStyle(.primary)
                        .help(status.dirty.map(\.name).joined(separator: "\n"))
                } else {
                    Text(L("Checked at \(model.checked.formatted(date: .omitted, time: .shortened))"))
                }
                Spacer(minLength: 8)
                Button { model.confirmAndRemoveSafe() } label: {
                    Text(status.safe.isEmpty ? L("Nothing to clean up") : cleanupTitle(status) + "…").padding(.horizontal, 4)
                }
                .controlSize(.large).buttonStyle(.borderedProminent)
                .disabled(status.safe.isEmpty || model.busy != nil)
                .help(L("Removes only worktrees that are unused and clean. Branches stay. Files ignored by Git, such as node_modules or .env, are deleted for good."))
            }
            .font(.callout).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .background(.bar)
    }
}

struct FoldersView: View {
    @ObservedObject var model: Model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Folders")).font(.headline)
                Text(L("Repositories are searched for in these folders. Their worktrees may be anywhere.")).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            List {
                ForEach(model.folders, id: \.self) { folder in
                    HStack(spacing: 8) {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text((folder as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle).help(folder)
                        Spacer()
                        if !isReadable(folder) {
                            Text(L("not readable")).font(.callout).foregroundStyle(.orange)
                                .help(L("The folder does not exist, its disk is not connected, or macOS denies access."))
                        }
                        Button { model.removeFolder(folder) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help(L("Remove from list")).accessibilityLabel("\(folder): " + L("Remove from list"))
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.bordered)
            .frame(height: 170)
            HStack {
                Button(L("Add folders…")) { model.chooseFolders() }
                Spacer()
                Button(L("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
