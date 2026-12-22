import AppKit
import SwiftUI
import WidgetKit

@MainActor final class Model: ObservableObject {
    @Published var trees: [Worktree]
    @Published var busy: String?
    @Published var note: String?
    @Published var noteIsError = false
    @Published var showsHelp = false
    @Published var checked = Date()
    @Published var folders = UserDefaults.standard.stringArray(forKey: "folders") ?? [] {
        didSet { UserDefaults.standard.set(folders, forKey: "folders") }
    }
    @AppStorage("days") var days = 7
    private(set) var working = false
    private var measuring = false, shown = "", reloaded = Date.distantPast, exportedIcons: Set<Agent> = []

    init(trees: [Worktree] = Status.load()?.trees ?? []) { self.trees = trees }

    var status: Status { Status(date: Date(), days: days, trees: trees) }

    /// quiet: the regular background check, which must not get in the way of someone using the window.
    func refresh(quiet: Bool = false, measureAll: Bool = false) async {
        while working { try? await Task.sleep(for: .seconds(0.2)) }
        working = true
        if !quiet { busy = L("Checking worktrees…") }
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
            trees = fresh
            checked = Date()
            if !quiet, !unreadable.isEmpty { show(L("Git could not read these repositories:") + "\n" + unreadable.joined(separator: "\n"), isError: true) }
        } catch { show(error.localizedDescription, isError: true) }
        working = false
        if !quiet { busy = nil }
        for agent in Set(trees.compactMap(\.agent)).subtracting(exportedIcons) {
            agent.exportIcon()
            exportedIcons.insert(agent)
        }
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
            trees[i].bytes = bytes
            trees[i].nested = nested ?? trees[i].nested
            trees[i].measured = Date()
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

    func confirmAndRemoveSafe() {
        let targets = status.safe
        let alert = NSAlert()
        alert.messageText = L("Remove \(targets.count) worktrees?")
        alert.informativeText = targets.map { "• \($0.name) (\($0.repoName)\(worktreeSize([$0]).map { ", \($0)" } ?? ""))" }.joined(separator: "\n")
            + "\n\n" + L("Everything is committed and pushed, and the branches stay. Files ignored by Git, such as node_modules or .env, are deleted as well.")
        ask(alert, confirm: L("Remove"), targets: targets, backup: false)
    }

    func confirmAndRemove(_ tree: Worktree) {
        busy = L("Checking worktrees…")
        Task {
            let ignored = await Task.detached { Result { tree.missing ? [] : try ignoredFiles(tree) } }.value
            busy = nil
            switch ignored {
            case .success(let files): confirm(tree, ignored: files)
            case .failure(let error): show(error.localizedDescription, isError: true)
            }
        }
    }

    private func confirm(_ tree: Worktree, ignored: [String]) {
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
        ask(alert, confirm: tree.needsBackup ? L("Back up and remove") : L("Remove"), targets: [tree], backup: tree.needsBackup)
    }

    private func excerpt(_ files: [String]) -> String {
        files.prefix(8).map { "• \($0)" }.joined(separator: "\n") + (files.count > 8 ? "\n" + L("+ \(files.count - 8) more") : "")
    }

    private func ask(_ alert: NSAlert, confirm: String, targets: [Worktree], backup: Bool) {
        // Cancel comes first, so the Return key never removes anything.
        alert.addButton(withTitle: L("Cancel"))
        alert.addButton(withTitle: confirm).hasDestructiveAction = true
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        busy = L("Checking worktrees…")
        Task {
            while working { try? await Task.sleep(for: .seconds(0.2)) }
            var removed = 0, branches: [String] = [], errors: [String] = []
            for (i, tree) in targets.enumerated() {
                busy = L("Removing \(i + 1) of \(targets.count): \(tree.name)")
                do {
                    if let branch = try await Task.detached(operation: { try remove(tree, backup: backup) }).value { branches.append(branch) }
                    removed += 1
                } catch { errors.append("\(tree.name): \(error.localizedDescription)") }
            }
            await refresh()
            show(([L("\(removed) worktrees removed.")] + branches.map { L("Saved in \($0)") } + errors).joined(separator: "\n"), isError: !errors.isEmpty)
        }
    }
}
