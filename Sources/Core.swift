import Foundation

func L(_ key: String.LocalizationValue) -> String { String(localized: key) }

struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct Worktree: Identifiable, Sendable, Codable {
    let path: String
    let repo: String
    var branch: String?
    var agent: Agent?
    var locked = false
    var missing = false
    var inUse = false
    var operation: String?  // rebase, merge, … that has not been finished
    var lastUsed = Date.distantPast
    var changes: [String] = []
    var unpushed = 0
    var orphaned = 0  // commits only this detached HEAD still points to
    var error: String?
    var bytes: Int64?
    var measured: Date?

    var id: String { path }
    var repoName: String { (repo as NSString).lastPathComponent }
    var name: String {
        let last = (path as NSString).lastPathComponent
        // Codex uses ~/.codex/worktrees/<id>/<repo>, so only the parent folder tells them apart.
        guard last == repoName else { return last }
        let parent = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return agent.map { "\($0.rawValue) \(parent)" } ?? parent
    }
    var needsBackup: Bool { !changes.isEmpty || orphaned > 0 }
    var removable: Bool { error == nil && !locked && !inUse && operation == nil }
    /// May be removed together with others, without a look at each one.
    var isSafe: Bool { removable && !missing && !needsBackup && unpushed == 0 }

    func isStale(days: Int) -> Bool { Date().timeIntervalSince(lastUsed) >= Double(days) * 86_400 }
}

@discardableResult
func run(_ executable: String, _ args: [String], acceptFailureWithOutput: Bool = false) throws -> String {
    final class Box: @unchecked Sendable { var data = Data() }
    let process = Process(), out = Pipe(), err = Pipe(), errors = Box(), group = DispatchGroup()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = args
    process.standardOutput = out
    process.standardError = err
    process.standardInput = FileHandle.nullDevice
    try process.run()
    // Drain both pipes at once, or git blocks when it writes a lot to stderr.
    DispatchQueue.global().async(group: group) { errors.data = err.fileHandleForReading.readDataToEndOfFile() }
    let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    group.wait()
    process.waitUntilExit()
    guard process.terminationStatus == 0 || (acceptFailureWithOutput && !output.isEmpty) else {
        let text = String(decoding: errors.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        throw Failure(message: text.isEmpty ? "\(executable): exit \(process.terminationStatus)" : text)
    }
    return output
}

@discardableResult
func git(_ dir: String, _ args: String...) throws -> String {
    try run("/usr/bin/git", ["--no-optional-locks", "-C", dir] + args)
}

func isReadable(_ folder: String) -> Bool { (try? FileManager.default.contentsOfDirectory(atPath: folder)) != nil }

/// Repositories with linked worktrees, up to six levels below the folders.
func findRepos(in folders: [String]) -> [String] {
    let found = folders.filter(isReadable).flatMap { folder in
        // find reports failure as soon as one subfolder is unreadable, even if it found nothing else.
        ((try? run("/usr/bin/find", [
            folder, "-maxdepth", "6", "(", "-name", "node_modules", "-o", "-name", ".claude", "-o", "-path", NSHomeDirectory() + "/Library", ")",
            "-prune", "-o", "-type", "d", "-path", "*/.git/worktrees", "-prune", "-print",
        ], acceptFailureWithOutput: true)) ?? "").split(separator: "\n").map { String($0.dropLast("/.git/worktrees".count)) }
    }
    return Set(found).sorted()  // chosen folders may contain each other
}

/// Working directories of all processes of this user. Always contains at least this app.
func processDirectories() throws -> [String] {
    // lsof exits with 1 as soon as a single process cannot be read.
    try run("/usr/sbin/lsof", ["-a", "-u", "\(getuid())", "-d", "cwd", "-Fn"], acceptFailureWithOutput: true)
        .split(separator: "\n").filter { $0.hasPrefix("n") }.map { String($0.dropFirst()) }
}

func listWorktrees(repo: String) throws -> [Worktree] {
    let records = try git(repo, "worktree", "list", "--porcelain", "-z").components(separatedBy: "\0\0")
    // The first entry is always the main checkout.
    return records.dropFirst().compactMap { record in
        let lines = record.components(separatedBy: "\0")
        guard let first = lines.first, first.hasPrefix("worktree ") else { return nil }
        var tree = Worktree(path: String(first.dropFirst("worktree ".count)), repo: repo)
        tree.agent = .managing(path: tree.path, gitDir: "")
        for line in lines.dropFirst() {
            if line.hasPrefix("branch refs/heads/") { tree.branch = String(line.dropFirst("branch refs/heads/".count)) }
            if line == "locked" || line.hasPrefix("locked ") { tree.locked = true }
        }
        return tree
    }
}

/// Git keeps the state of an unfinished operation in the worktree's Git directory, removing it loses that state.
func unfinishedOperation(gitDir: String) -> String? {
    [("rebase-merge", "Rebase"), ("rebase-apply", "Rebase"), ("MERGE_HEAD", "Merge"), ("CHERRY_PICK_HEAD", "Cherry-pick"),
     ("REVERT_HEAD", "Revert"), ("BISECT_LOG", "Bisect"), ("sequencer", "Cherry-pick")]
        .first { FileManager.default.fileExists(atPath: gitDir + "/" + $0.0) }?.1
}

func inspect(_ listed: Worktree, processDirs: [String]) -> Worktree {
    var tree = listed
    func modified(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
    }
    guard FileManager.default.fileExists(atPath: tree.path) else {
        tree.missing = true
        return tree
    }
    do {
        let gitDir = try git(tree.path, "rev-parse", "--absolute-git-dir").trimmingCharacters(in: .newlines)
        tree.agent = .managing(path: tree.path, gitDir: gitDir)
        tree.operation = unfinishedOperation(gitDir: gitDir)
        tree.changes = try git(tree.path, "status", "--porcelain", "-z", "--no-renames", "--untracked-files=normal")
            .split(separator: "\0").map { String($0.dropFirst(3)) }
        func count(_ exclude: String...) throws -> Int {
            let text = try run("/usr/bin/git", ["-C", tree.path, "rev-list", "--count", "HEAD", "--not"] + exclude)
            guard let n = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw Failure(message: "git rev-list: \(text)") }
            return n
        }
        tree.unpushed = try count("--remotes")
        tree.orphaned = tree.branch == nil ? try count("--branches", "--remotes", "--tags") : 0

        tree.inUse = processDirs.contains { $0 == tree.path || $0.hasPrefix(tree.path + "/") }
        // The entry in the reflog counts, not the date of the file: git gc rewrites the file.
        let reflog = try git(tree.path, "log", "-g", "-1", "--format=%gd", "--date=unix", "HEAD")
        let reflogDate = Double(reflog.filter(\.isNumber)).map(Date.init(timeIntervalSince1970:))
        let sessions = NSHomeDirectory() + "/.claude/projects/"
            + String(tree.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let transcripts = ((try? FileManager.default.contentsOfDirectory(atPath: sessions)) ?? [])
            .filter { $0.hasSuffix(".jsonl") }.map { sessions + "/" + $0 }
        let dates = ([tree.path + "/.git"] + tree.changes.map { tree.path + "/" + $0 } + transcripts).map(modified)
        tree.lastUsed = tree.inUse ? Date() : (dates + [reflogDate]).compactMap { $0 }.max() ?? Date()
    } catch {
        // Unreadable does not mean clean: the worktree stays out of any cleanup.
        tree.error = error.localizedDescription
        tree.lastUsed = modified(tree.path) ?? Date()
    }
    return tree
}

func scan(folders: [String]) throws -> [Worktree] {
    let listed = try findRepos(in: folders).flatMap(listWorktrees)
    let dirs = try processDirectories()
    final class Box: @unchecked Sendable { var trees: [Worktree] = []; let lock = NSLock() }
    let box = Box()
    DispatchQueue.concurrentPerform(iterations: listed.count) { i in
        let tree = inspect(listed[i], processDirs: dirs)
        box.lock.withLock { box.trees.append(tree) }
    }
    return box.trees.sorted { ($0.lastUsed, $0.path) < ($1.lastUsed, $1.path) }
}

/// Disk space including node_modules. Blocks shared through APFS clones are counted in full.
func diskUsage(_ path: String) throws -> Int64 {
    let output = try run("/usr/bin/du", ["-sk", path], acceptFailureWithOutput: true)
    guard let kilobytes = output.split(separator: "\t").first.flatMap({ Int64($0) }) else { throw Failure(message: "du: \(output)") }
    return kilobytes * 1024
}

func ignoredFiles(_ tree: Worktree) -> [String] {
    ((try? git(tree.path, "status", "--porcelain", "-z", "--no-renames", "--ignored")) ?? "")
        .split(separator: "\0").filter { $0.hasPrefix("!! ") }.map { String($0.dropFirst(3)) }
}

/// Removes a worktree, never with --force. Unsaved work is committed to a branch of its own first.
/// Returns the name of that branch.
func remove(_ shown: Worktree, backup: Bool) throws -> String? {
    guard let listed = try listWorktrees(repo: shown.repo).first(where: { $0.path == shown.path }) else {
        throw Failure(message: L("This worktree no longer exists."))
    }
    // What the user saw may be minutes old, so check everything again.
    let tree = inspect(listed, processDirs: try processDirectories())
    if let error = tree.error { throw Failure(message: error) }
    if tree.locked { throw Failure(message: L("This worktree is locked (git worktree lock).")) }
    if tree.inUse { throw Failure(message: L("A running process is using this worktree.")) }
    if let operation = tree.operation { throw Failure(message: L("\(operation) in progress. Finish or abort it first.")) }
    guard backup || !tree.needsBackup else {
        throw Failure(message: L("Uncommitted work has appeared since the last check."))
    }
    var branch: String?
    if tree.needsBackup {
        // A commit would only record a reference to an embedded repository, its content would be lost.
        let untracked = try git(tree.path, "ls-files", "-z", "--others", "--exclude-standard").split(separator: "\0")
        if let nested = untracked.first(where: { $0.hasSuffix("/") }) {
            throw Failure(message: L("“\(String(nested))” is a Git repository of its own and cannot be backed up."))
        }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd-HHmmss"
        let slug = String(tree.name.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let name = "backup/\(slug)-\(format.string(from: Date()))"
        try git(tree.path, "-c", "core.hooksPath=/dev/null", "switch", "-c", name)
        if !tree.changes.isEmpty {
            try git(tree.path, "add", "-A")
            try git(tree.path, "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false",
                    "commit", "--no-verify", "-m", "Backup before removing worktree \(tree.name)")
        }
        branch = name
    }
    do { try git(tree.repo, "worktree", "remove", tree.path) } catch {
        throw Failure(message: error.localizedDescription + (branch.map { "\n" + L("Saved in \($0)") } ?? ""))
    }
    return branch
}
