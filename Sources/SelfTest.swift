import Foundation

/// Plays through every case in a throwaway repository: WorktreeWidget --self-test
func selfTest() throws {
    func check(_ ok: Bool, _ what: String) { print(ok ? "ok  " : "FAIL", what); if !ok { exit(1) } }
    func fails(_ body: () throws -> Void) -> Bool { do { try body(); return false } catch { return true } }

    let created = FileManager.default.temporaryDirectory.appendingPathComponent("wt-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: created, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: created) }
    let root = String(cString: realpath(created.path, nil)), repo = root + "/repo"
    func write(_ path: String, _ text: String = "content") throws { try text.write(toFile: root + "/" + path, atomically: true, encoding: .utf8) }
    func commit(_ dir: String) throws {
        try git(root + "/" + dir, "add", "-A")
        try git(root + "/" + dir, "commit", "-m", "x")
    }
    try run("/usr/bin/git", ["init", "-q", "--bare", root + "/remote.git"])
    try run("/usr/bin/git", ["init", "-q", "-b", "main", repo])
    for (key, value) in [("user.name", "t"), ("user.email", "t@example.invalid"), ("commit.gpgsign", "false")] {
        try git(repo, "config", key, value)
    }
    try write("repo/a.txt"); try write("repo/settings.txt"); try write("repo/.gitignore", "ignored/\n"); try commit("repo")
    try write("repo/b.txt"); try commit("repo")
    try git(repo, "remote", "add", "origin", root + "/remote.git")
    try git(repo, "push", "-q", "origin", "main")
    for name in ["clean", "dirty", "local", "locked", "gone", "büsy", "nested", "bisect", "rebase", "outer", "holder", "hidden", "vendor", "filter"] {
        try git(repo, "worktree", "add", "-q", "-b", name, root + "/" + name)
    }
    try git(repo, "worktree", "add", "-q", "--detach", root + "/detached")
    try write("dirty/a b ü.txt"); try write("dirty/a.txt", "new")
    try write("local/c.txt"); try commit("local")
    try write("detached/d.txt"); try commit("detached")  // not c.txt: the same commit in the same second would not be orphaned
    try git(repo, "worktree", "lock", root + "/locked")
    try FileManager.default.removeItem(atPath: root + "/gone")
    try run("/usr/bin/git", ["init", "-q", root + "/nested/inner"]); try write("nested/inner/x")
    try git(root + "/bisect", "bisect", "start")
    // All clean and pushed, only the unfinished operation keeps them from being removed.
    _ = try? git(root + "/rebase", "rebase", "--exec", "false", "HEAD~1")
    try git(repo, "worktree", "add", "-q", "-b", "merge", root + "/merge", "HEAD~1")
    try git(root + "/merge", "merge", "-q", "--no-ff", "--no-commit", "main")
    try write("repo/.git/worktrees/clean/claude-desktop-worktree")
    // Git reports these as clean, although something would be lost or a folder is ignored.
    try git(repo, "worktree", "add", "-q", "-b", "inner", root + "/outer/ignored/inner"); try write("outer/ignored/inner/new.txt")
    try run("/usr/bin/git", ["init", "-q", root + "/holder/ignored/own"]); try write("holder/ignored/own/x")
    try run("/usr/bin/git", ["clone", "-q", root + "/remote.git", root + "/vendor/ignored/package"])  // can be fetched again
    try git(root + "/hidden", "update-index", "--skip-worktree", "settings.txt"); try write("hidden/settings.txt", "mine")
    try git(root + "/hidden", "update-index", "--assume-unchanged", "a.txt"); try write("hidden/a.txt", "mine too")
    try git(root + "/hidden", "update-index", "--skip-worktree", "b.txt")  // marked, but unchanged
    try write("filter/.gitattributes", "*.big filter=big\n"); try write("filter/x.big")
    try git(repo, "config", "filter.big.clean", "no-such-program"); try git(repo, "config", "filter.big.required", "true")
    try write("spy.sh", "#!/bin/sh\ntouch '\(root)/executed'\n")
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root + "/spy.sh")
    try git(repo, "config", "core.fsmonitor", root + "/spy.sh")
    // One that only looks like a repository, one that is broken.
    try FileManager.default.createDirectory(atPath: root + "/remains/.git/worktrees", withIntermediateDirectories: true)
    try FileManager.default.createDirectory(atPath: root + "/broken/.git/worktrees", withIntermediateDirectories: true)
    try write("broken/.git/HEAD", "nonsense")
    let sleeper = Process()
    sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep"); sleeper.arguments = ["60"]
    sleeper.currentDirectoryURL = URL(fileURLWithPath: root + "/büsy")
    try sleeper.run(); defer { sleeper.terminate() }

    let found = try scan(folders: [root, repo, root + "/no-such-folder"])
    let trees = Dictionary(uniqueKeysWithValues: found.trees.map { ($0.name, $0) })
    func tree(_ name: String) -> Worktree { trees[name]! }
    check(trees.count == 17, "main checkout, overlapping and missing folders do not count")
    check(found.unreadable == [root + "/broken"], "a broken repository is reported and does not stop the others")
    check(!FileManager.default.fileExists(atPath: root + "/executed"), "no program of the repository is started")
    // "holder" is only found while measuring, removing it is refused below.
    check(trees.values.filter(\.isSafe).map(\.name).sorted() == ["clean", "holder", "vendor"], "only clean, pushed worktrees are safe")
    check(tree("outer").nested == "ignored/inner" && tree("outer").state == .nested, "worktree in an ignored folder found")
    check(try nestedWork(in: root + "/holder") == "ignored/own" && nestedWork(in: root + "/vendor") == nil, "own repository inside found, plain clone not")
    check(tree("hidden").changes.sorted() == ["a.txt", "settings.txt"], "changes hidden from git status found")
    check(tree("dirty").changes.count == 2 && tree("dirty").state == .uncommitted, "changed and new file found")
    check(tree("local").unpushed == 1 && !tree("local").needsBackup && tree("local").state == .unpushed, "unpushed commit found")
    check(tree("detached").orphaned == 1, "orphaned commit found")
    check(tree("locked").locked && tree("gone").missing && tree("büsy").inUse, "locked, missing, in use")
    check(tree("bisect").operation == "Bisect" && tree("rebase").operation == "Rebase" && tree("merge").operation == "Merge",
          "unfinished bisect, rebase and merge found")
    check(!tree("clean").isStale(days: 1), "fresh worktree does not count as unused")

    func agent(_ path: String) -> Agent? { .managing(path: path, gitDir: "") }
    check(agent("/u/app/.claude/worktrees/x") == .claude && agent("/u/.codex/worktrees/1a/app") == .codex
        && agent("/u/.cursor/worktrees/app/x") == .cursor && agent("/u/app-x") == nil, "agent recognized by folder")
    check(agent("/u/conductor/workspaces/app/lima/.claude/worktrees/x") == .claude, "innermost agent wins")
    check(tree("clean").agent == .claude && tree("dirty").agent == nil, "agent recognized by marker file")

    try Data(count: 3_000_000).write(to: URL(fileURLWithPath: root + "/clean/big"))
    check(try (3_000_000..<3_200_000).contains(diskUsage(root + "/clean")), "disk usage measured")
    try FileManager.default.removeItem(atPath: root + "/clean/big")
    let file = URL(fileURLWithPath: root + "/status/status.json")
    try Status(date: Date(), days: 3, trees: Array(trees.values)).save(to: file)
    check(Status.load(from: file)?.trees.count == 17, "status for the widget saved and read")

    try write("clean/later.txt")
    check(fails { _ = try remove(tree("clean"), backup: false) }, "a change after the last check stops the removal")
    try FileManager.default.removeItem(atPath: root + "/clean/later.txt")
    for name in ["locked", "büsy", "nested", "bisect", "rebase", "merge", "outer", "holder"] {
        check(fails { _ = try remove(tree(name), backup: true) } && FileManager.default.fileExists(atPath: root + "/" + name), "\(name) stays")
    }
    check(try remove(tree("clean"), backup: false) == nil && remove(tree("vendor"), backup: false) == nil, "clean worktrees removed")
    func untouched(_ name: String) throws -> Bool {
        try git(root + "/" + name, "branch", "--show-current") == name + "\n" && git(repo, "branch", "--list", "backup/*").isEmpty
    }
    check(try fails { _ = try remove(tree("filter"), backup: true) } && untouched("filter"), "failed filter leaves the worktree on its branch")
    try git(repo, "config", "user.name", "")
    check(try fails { _ = try remove(tree("dirty"), backup: true) } && untouched("dirty"), "failed commit leaves the worktree on its branch")
    try git(repo, "config", "user.name", "t")
    let dirty = try remove(tree("dirty"), backup: true)!
    check(try git(repo, "show", "\(dirty):a b ü.txt") == "content" && git(repo, "show", "\(dirty):a.txt") == "new", "unsaved work is in the backup branch")
    let hidden = try remove(tree("hidden"), backup: true)!
    check(try git(repo, "show", "\(hidden):settings.txt") == "mine" && git(repo, "show", "\(hidden):a.txt") == "mine too", "hidden changes are in the backup branch")
    check(try git(repo, "show", "dirty:a.txt") == "content", "original branch unchanged")
    let detached = try remove(tree("detached"), backup: true)!
    check(try git(repo, "show", "\(detached):d.txt") == "content", "orphaned commit saved")
    _ = try remove(tree("local"), backup: false)
    check(try git(repo, "show", "local:c.txt") == "content", "branch with local commit stays")
    _ = try remove(tree("gone"), backup: false)
    check(try scan(folders: [root]).trees.map(\.name).sorted()
        == ["bisect", "büsy", "filter", "holder", "inner", "locked", "merge", "nested", "outer", "rebase"], "everything else untouched")
}
