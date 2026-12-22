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
    var nested: String?  // another worktree or a repository with work of its own inside this folder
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
    var removable: Bool { error == nil && !locked && !inUse && operation == nil && nested == nil }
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
    // Started from the Finder, the app does not know Homebrew, where filters such as git-lfs live.
    var environment = ProcessInfo.processInfo.environment
    environment["PATH"] = (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin") + ":/opt/homebrew/bin:/usr/local/bin"
    process.environment = environment
    process.standardOutput = out
    process.standardError = err
    process.standardInput = FileHandle.nullDevice
    // Many of these run at once and read a lot. Apps in use, this one included, come first.
    process.qualityOfService = .utility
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
func git(_ dir: String, _ args: [String]) throws -> String {
    // core.fsmonitor may name a program. A repository must not start one just because it was found.
    try run("/usr/bin/git", ["--no-optional-locks", "-c", "core.fsmonitor=false", "-C", dir] + args)
}

@discardableResult
func git(_ dir: String, _ args: String...) throws -> String { try git(dir, args) }

func isReadable(_ folder: String) -> Bool { (try? FileManager.default.contentsOfDirectory(atPath: folder)) != nil }

/// Repositories with linked worktrees, up to six levels below the folders.
func findRepos(in folders: [String]) -> [String] {
    let found = folders.filter(isReadable).flatMap { folder in
        // find reports failure as soon as one subfolder is unreadable, even if it found nothing else.
        ((try? run("/usr/bin/find", [
            folder, "-maxdepth", "6", "(", "-name", "node_modules", "-o", "-name", ".claude", "-o", "-path", NSHomeDirectory() + "/Library", ")",
            "-prune", "-o", "-type", "d", "-path", "*/.git/worktrees", "-prune", "-print",
        ], acceptFailureWithOutput: true)) ?? "").split(separator: "\n").map { String($0.dropLast("/.git/worktrees".count)) }
    }.filter { FileManager.default.fileExists(atPath: $0 + "/.git/HEAD") }  // otherwise only the remains of a repository
    return Set(found).sorted()  // chosen folders may contain each other
}

/// Working directories of all processes this user may look at. Asks the kernel, because lsof escapes every ü in a path.
func processDirectories() throws -> [String] {
    var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 100)  // room for processes started meanwhile
    let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    let dirs = pids.prefix(Int(max(count, 0))).compactMap { pid -> String? in
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
    // This app itself is always among them. Without it, nothing is known about the others either.
    guard !dirs.isEmpty else { throw Failure(message: "proc_pidinfo: \(String(cString: strerror(errno)))") }
    return dirs
}

func listWorktrees(repo: String) throws -> [Worktree] {
    let records = try git(repo, "--git-dir=.git", "worktree", "list", "--porcelain", "-z").components(separatedBy: "\0\0")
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

/// Files whose changes "git status" conceals, because someone set skip-worktree or assume-unchanged on them.
func hiddenChanges(_ path: String) throws -> [String] {
    // Lists every file of the repository. Comparing bytes is about three times faster than characters.
    let marked = try git(path, "ls-files", "-v", "-s", "-z").utf8.split(separator: 0).compactMap { bytes -> (hash: Substring, file: String)? in
        // <tag> <mode> <hash> <stage>\t<file>, the tag is S for skip-worktree and lowercase for assume-unchanged
        guard let tag = bytes.first, tag == UInt8(ascii: "S") || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(tag) else { return nil }
        let entry = Substring(bytes)
        guard let tab = entry.firstIndex(of: "\t") else { return nil }
        let fields = entry[..<tab].split(separator: " "), file = String(entry[entry.index(after: tab)...])
        // In a sparse checkout most of these files do not exist.
        guard fields.count == 4, fields[1] != "160000", FileManager.default.fileExists(atPath: path + "/" + file) else { return nil }
        return (fields[2], file)
    }
    guard !marked.isEmpty else { return [] }
    let hashes = try git(path, ["hash-object", "--"] + marked.map(\.file)).split(separator: "\n")
    return zip(marked, hashes).filter { $0.hash != $1 }.map(\.0.file)
}

/// Another worktree, or a repository with work that exists nowhere else, anywhere inside this folder.
/// Git ignores such a folder without a word if .gitignore covers it, and deletes it along with the worktree.
func nestedWork(in path: String) throws -> String? {
    let found = try run("/usr/bin/find", [path, "-mindepth", "2", "-name", ".git", "-prune", "-print0"]).split(separator: "\0").map(String.init)
    return found.first { entry in
        let dir = String(entry.dropLast("/.git".count))
        if let link = try? String(contentsOfFile: entry, encoding: .utf8), link.contains("/worktrees/") { return true }
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: entry, isDirectory: &isFolder)
        if isFolder.boolValue, !FileManager.default.fileExists(atPath: entry + "/HEAD") { return false }
        // Package managers keep plain clones in build folders. Those can be fetched again.
        guard let changes = try? git(dir, "--git-dir=.git", "--work-tree=.", "status", "--porcelain"),
              let own = try? git(dir, "--git-dir=.git", "rev-list", "-1", "HEAD", "--branches", "--glob=refs/stash", "--not", "--remotes", "--tags")
        else { return true }
        return !changes.isEmpty || !own.isEmpty
    }.map { String($0.dropFirst(path.count + 1).dropLast("/.git".count)) }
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
            .split(separator: "\0").map { String($0.dropFirst(3)) } + hiddenChanges(tree.path)
        func count(_ exclude: String...) throws -> Int {
            let text = try git(tree.path, ["rev-list", "--count", "HEAD", "--not"] + exclude)
            guard let n = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw Failure(message: "git rev-list: \(text)") }
            return n
        }
        tree.unpushed = try count("--remotes")
        tree.orphaned = tree.branch == nil ? try count("--branches", "--remotes", "--tags") : 0

        tree.inUse = processDirs.contains { $0 == tree.path || $0.hasPrefix(tree.path + "/") }
        // The entry in the reflog counts, not the date of the file: git gc rewrites the file.
        let reflog = try git(tree.path, "log", "-g", "-1", "--no-show-signature", "--format=%gd", "--date=unix", "HEAD")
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

/// One broken repository must not hide all the others, so it is only reported.
func scan(folders: [String]) throws -> (trees: [Worktree], unreadable: [String]) {
    var listed: [Worktree] = [], unreadable: [String] = []
    for repo in findRepos(in: folders) {
        do { listed += try listWorktrees(repo: repo) } catch { unreadable.append(repo) }
    }
    let dirs = try processDirectories()
    final class Box: @unchecked Sendable { var trees: [Worktree] = []; let lock = NSLock() }
    let box = Box()
    DispatchQueue.concurrentPerform(iterations: listed.count) { i in
        var tree = inspect(listed[i], processDirs: dirs)
        tree.nested = listed.first { $0.path.hasPrefix(tree.path + "/") && FileManager.default.fileExists(atPath: $0.path) }
            .map { String($0.path.dropFirst(tree.path.count + 1)) }
        box.lock.withLock { box.trees.append(tree) }
    }
    return (box.trees.sorted { ($0.lastUsed, $0.path) < ($1.lastUsed, $1.path) }, unreadable)
}

/// Disk space including node_modules. Blocks shared through APFS clones are counted in full.
func diskUsage(_ path: String) throws -> Int64 {
    let output = try run("/usr/bin/du", ["-sk", path], acceptFailureWithOutput: true)
    guard let kilobytes = output.split(separator: "\t").first.flatMap({ Int64($0) }) else { throw Failure(message: "du: \(output)") }
    return kilobytes * 1024
}

func ignoredFiles(_ tree: Worktree) throws -> [String] {
    try git(tree.path, "status", "--porcelain", "-z", "--no-renames", "--ignored")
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
    if !tree.missing, let nested = try nestedWork(in: tree.path) {
        throw Failure(message: L("“\(nested)” inside it is another worktree or a repository with unsaved work. Move or remove it first."))
    }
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
        if !tree.changes.isEmpty {
            let hidden = try hiddenChanges(tree.path)
            // In a single call, Git only heeds one of the two.
            for flag in hidden.isEmpty ? [] : ["--no-skip-worktree", "--no-assume-unchanged"] { try git(tree.path, ["update-index", flag, "--"] + hidden) }
            try git(tree.path, "add", "--sparse", "-A")
            guard try hiddenChanges(tree.path).isEmpty else { throw Failure(message: "git update-index: \(hidden.joined(separator: ", "))") }
        }
        try git(tree.path, "-c", "core.hooksPath=/dev/null", "switch", "-c", name)
        if !tree.changes.isEmpty {
            do {
                try git(tree.path, "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false",
                        "commit", "--no-verify", "--allow-empty", "-m", "Backup before removing worktree \(tree.name)")
            } catch {
                // Back to where the worktree was. Both point to the same commit, so no file changes.
                try git(tree.path, ["-c", "core.hooksPath=/dev/null", "switch"] + (tree.branch.map { [$0] } ?? ["--detach"]))
                try git(tree.path, "branch", "-D", name)
                throw error
            }
        }
        branch = name
    }
    do { try git(tree.repo, "worktree", "remove", tree.path) } catch {
        throw Failure(message: error.localizedDescription + (branch.map { "\n" + L("Saved in \($0)") } ?? ""))
    }
    return branch
}
