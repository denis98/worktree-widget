import AppKit
import SwiftUI
import WidgetKit

@MainActor final class Model: ObservableObject {
    @Published var trees: [Worktree]
    @Published var selection: Set<Worktree.ID> = []
    @Published private(set) var removing = false  // from the click until the last one is gone
    @Published private var step: String?
    @Published private var checks = 0
    @Published var note: String?
    @Published var noteIsError = false
    @Published var showsHelp = false
    @Published var checked = Date()
    @Published var folders = UserDefaults.standard.stringArray(forKey: "folders") ?? [] {
        didSet { UserDefaults.standard.set(folders, forKey: "folders") }
    }
    @AppStorage("days") var days = 7
    weak var window: NSWindow?
    private var working = false
    private var measuring = false, shown = "", reloaded = Date.distantPast, exportedIcons: Set<Agent> = []

    init(trees: [Worktree] = Status.load()?.trees ?? []) { self.trees = trees }

    var status: Status { Status(date: Date(), days: days, trees: trees) }
    var busy: String? { step ?? (checks > 0 ? L("Checking worktrees…") : nil) }
    var selected: [Worktree] { trees.filter { selection.contains($0.id) && $0.removable } }

    /// quiet: the regular background check, which must not get in the way of someone using the window.
    func refresh(quiet: Bool = false, measureAll: Bool = false) async {
        if !quiet { checks += 1 }
        defer { if !quiet { checks -= 1 } }
        while working { try? await Task.sleep(for: .seconds(0.2)) }
        working = true
        let folders = folders
        do {
            var (fresh, unreadable) = try await Task.detached { try scan(folders: folders) }.value
            let old = Dictionary(trees.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            for i in fresh.indices {
                // Found while measuring. Only cheap to check again whether it is still there.
                if fresh[i].nested == nil, let nested = old[fresh[i].path]?.nested,
                   FileManager.default.fileExists(atPath: "\(fresh[i].path)/\(nested)/.git") { fresh[i].nested = nested }
                fresh[i].bytes = old[fresh[i].path]?.bytes
                fresh[i].measured = measureAll ? nil : old[fresh[i].path]?.measured
            }
            for agent in Set(fresh.compactMap(\.agent)).subtracting(exportedIcons) {
                agent.exportIcon()
                exportedIcons.insert(agent)
            }
            trees = fresh
            selection.formIntersection(fresh.map(\.id))
            checked = Date()
            if !quiet, !unreadable.isEmpty { show(L("Git could not read these repositories:") + "\n" + unreadable.joined(separator: "\n"), isError: true) }
        } catch { show(error.localizedDescription, isError: true) }
        working = false
        publish()
        Task { await measure() }
    }

    /// Measuring reads hundreds of thousands of files, so one worktree at a time and only every 6 hours.
    private func measure() async {
        guard !measuring else { return }
        measuring = true
        defer { measuring = false }
        var failed: Set<String> = []
        while let tree = trees.first(where: {
            !$0.missing && !failed.contains($0.path) && Date().timeIntervalSince($0.measured ?? .distantPast) > 21_600
        }) {
            let (bytes, nested) = await Task.detached { (try? diskUsage(tree.path), try? nestedWork(in: tree.path)) }.value
            guard let bytes, let i = trees.firstIndex(where: { $0.path == tree.path }) else { failed.insert(tree.path); continue }
            var measured = trees[i]
            measured.bytes = bytes
            measured.nested = nested ?? measured.nested
            measured.measured = Date()
            trees[i] = measured  // in one go, because every change redraws the window
        }
        publish()
    }

    /// Writes the status for the widget. macOS limits redraws, so only ask for one when something visible changed.
    func publish() {
        do { try status.save() } catch { return show(error.localizedDescription, isError: true) }
        let now = "\(days)" + trees.map { "\($0.path) \($0.state) \($0.isStale(days: days)) \(worktreeSize([$0]) ?? "")" }.joined()
        guard now != shown || Date().timeIntervalSince(reloaded) > 3_600 else { return }
        shown = now
        reloaded = Date()
        WidgetCenter.shared.reloadAllTimelines()
    }

    func show(_ text: String, isError: Bool = false) { note = text; noteIsError = isError }

    func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = L("Add")
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return }
        folders += panel.urls.map(\.path).filter { !folders.contains($0) }
        Task { await refresh() }
    }

    func removeFolder(_ folder: String) {
        folders.removeAll { $0 == folder }
        Task { await refresh() }
    }

    func confirmAndRemoveSafe() { confirmAndRemove(status.safe) }

    /// Asks once for all of them. The question is a sheet: a modal alert would stop every update of the window behind it.
    func confirmAndRemove(_ targets: [Worktree]) {
        guard !removing, !targets.isEmpty, let window, window.attachedSheet == nil else { return }
        removing = true
        Task {
            defer { removing = false; step = nil }
            let alert: NSAlert
            if targets.count == 1, let tree = targets.first {
                step = L("Checking worktrees…")
                let ignored = await Task.detached { Result { tree.missing ? [] : try ignoredFiles(tree) } }.value
                step = nil
                switch ignored {
                case .success(let files): alert = question(tree, ignored: files)
                case .failure(let error): return show(error.localizedDescription, isError: true)
                }
            } else {
                alert = question(targets)
            }
            // Cancel comes first, so the Return key never removes anything.
            alert.addButton(withTitle: L("Cancel"))
            alert.addButton(withTitle: targets.contains(where: \.needsBackup) ? L("Back up and remove") : L("Remove")).hasDestructiveAction = true
            NSApp.activate(ignoringOtherApps: true)
            guard await alert.beginSheetModal(for: window) == .alertSecondButtonReturn else { return }
            await removeAll(targets)
        }
    }

    private func question(_ targets: [Worktree]) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = L("Remove \(targets.count) worktrees?")
        var parts = [excerpt(targets.map { tree in
            "\(tree.name) (\(tree.repoName)\(worktreeSize([tree]).map { ", \($0)" } ?? ""))" + (tree.state == .clean ? "" : ": " + tree.state.label)
        }, limit: 15)]
        if targets.allSatisfy(\.isSafe) {
            parts.append(L("Everything is committed and pushed, and the branches stay. Files ignored by Git, such as node_modules or .env, are deleted as well."))
        } else {
            if targets.contains(where: \.needsBackup) {
                alert.alertStyle = .critical
                parts.append(L("Before removal, uncommitted work is committed to a new local branch “backup/…” for each worktree. You can check it out again at any time."))
            }
            parts.append(L("Branches stay, including commits that are not pushed. Files ignored by Git, such as node_modules or .env, are deleted for good."))
        }
        alert.informativeText = parts.joined(separator: "\n\n")
        return alert
    }

    private func question(_ tree: Worktree, ignored: [String]) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = L("Remove “\(tree.name)”?")
        var parts = worktreeSize([tree]).map { [$0] } ?? []
        if !tree.changes.isEmpty {
            alert.alertStyle = .critical
            alert.messageText = L("“\(tree.name)” has uncommitted work")
            parts.append(excerpt(tree.changes))
        }
        if tree.needsBackup {
            parts.append(L("Before removal, everything is committed to a new local branch “backup/…”. You can check it out again at any time."))
        }
        if tree.unpushed > 0 {
            parts.append(L("\(tree.unpushed) commits not pushed") + ". " + (tree.branch.map { L("They stay in the local branch “\($0)”.") } ?? ""))
        }
        if tree.missing { parts.append(L("The folder is already missing. Only the entry in Git is removed.")) }
        if !ignored.isEmpty { parts.append(L("These files ignored by Git are deleted for good:") + "\n" + excerpt(ignored)) }
        alert.informativeText = parts.joined(separator: "\n\n")
        return alert
    }

    private func excerpt(_ lines: [String], limit: Int = 8) -> String {
        lines.prefix(limit).map { "• \($0)" }.joined(separator: "\n") + (lines.count > limit ? "\n" + L("+ \(lines.count - limit) more") : "")
    }

    private func removeAll(_ targets: [Worktree]) async {
        step = L("Checking worktrees…")
        while working { try? await Task.sleep(for: .seconds(0.2)) }
        working = true  // a check running at the same time would bring removed worktrees back into the list
        var removed = 0, branches: [String] = [], errors: [String] = []
        for (i, tree) in targets.enumerated() {
            step = L("Removing \(i + 1) of \(targets.count): \(tree.name)")
            do {
                if let branch = try await Task.detached(operation: { try remove(tree, backup: tree.needsBackup) }).value { branches.append(branch) }
                removed += 1
                trees.removeAll { $0.path == tree.path }
                selection.remove(tree.path)
            } catch { errors.append("\(tree.name): \(error.localizedDescription)") }
        }
        working = false
        // Errors first, a long note is cut off at the end.
        show(([L("\(removed) worktrees removed.")] + errors + branches.map { L("Saved in \($0)") }).joined(separator: "\n"), isError: !errors.isEmpty)
        Task { await refresh(quiet: true) }
    }
}
