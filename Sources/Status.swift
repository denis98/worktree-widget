import SwiftUI

/// What the app writes and the widget shows. The widget may only read it from its sandbox.
struct Status: Codable {
    var date: Date
    var days: Int
    var trees: [Worktree]

    // NSHomeDirectory() is the container inside the sandbox, getpwuid knows the real home folder.
    static let file = URL(fileURLWithPath: String(cString: getpwuid(getuid()).pointee.pw_dir))
        .appendingPathComponent("Library/Application Support/Worktree Widget/status.json")

    static func load(from url: URL = file) -> Status? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Status.self, from: $0) }
    }

    func save(to url: URL = file) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    var stale: [Worktree] { trees.filter { $0.isStale(days: days) } }
    var safe: [Worktree] { stale.filter(\.isSafe) }
    var dirty: [Worktree] { trees.filter { !$0.changes.isEmpty } }
}

/// The one state a worktree is marked with, the most urgent first.
enum WorktreeState: CaseIterable {
    case unreadable, missing, operation, nested, uncommitted, unpushed, locked, inUse, clean

    // Every state has its own symbol, so color never carries the meaning alone.
    var symbol: String {
        switch self {
        case .unreadable: "xmark.circle.fill"
        case .missing: "questionmark.circle.fill"
        case .operation: "arrow.triangle.2.circlepath.circle.fill"
        case .nested: "shippingbox.circle.fill"
        case .uncommitted: "pencil.circle.fill"
        case .unpushed: "arrow.up.circle.fill"
        case .locked: "lock.circle.fill"
        case .inUse: "play.circle.fill"
        case .clean: "checkmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .unreadable: .red
        case .missing, .locked: .gray
        case .operation: .purple
        case .nested: .brown
        case .uncommitted: .orange
        case .unpushed: .yellow
        case .inUse: .blue
        case .clean: .green
        }
    }

    var label: String {
        switch self {
        case .unreadable: L("Unreadable")
        case .missing: L("Folder missing")
        case .operation: L("Git operation in progress")
        case .nested: L("Contains a repository")
        case .uncommitted: L("Uncommitted work")
        case .unpushed: L("Not pushed")
        case .locked: L("Locked")
        case .inUse: L("In use")
        case .clean: L("Clean")
        }
    }

    var explanation: String {
        switch self {
        case .unreadable: L("Git could not read this worktree. It cannot be removed here.")
        case .missing: L("The folder is gone. Removing only clears the entry in Git.")
        case .operation: L("A rebase, merge, cherry-pick, revert or bisect is unfinished. Finish or abort it before removing.")
        case .nested: L("Another worktree or a repository with work of its own lies inside. Move or remove it first.")
        case .uncommitted: L("Files are changed or new. Before removal, they are saved in a backup branch.")
        case .unpushed: L("Some commits exist only on this Mac. They are kept when you remove the worktree.")
        case .locked: L("Locked with “git worktree lock”. Unlock it before removing.")
        case .inUse: L("A running process is working in this folder. It cannot be removed now.")
        case .clean: L("Everything is committed and pushed. Once unused, it is part of the safe cleanup.")
        }
    }

    var icon: some View {
        Image(systemName: symbol).symbolRenderingMode(.palette)
            .foregroundStyle(self == .unpushed ? Color.black.opacity(0.75) : .white, color)  // white on yellow is unreadable
            .accessibilityLabel(label).help(label + "\n" + explanation)
    }
}

extension Worktree {
    var state: WorktreeState {
        if error != nil { return .unreadable }
        if missing { return .missing }
        if operation != nil { return .operation }
        if nested != nil { return .nested }
        if !changes.isEmpty { return .uncommitted }
        if unpushed > 0 || orphaned > 0 { return .unpushed }
        if locked { return .locked }
        return inUse ? .inUse : .clean
    }

    var age: String {
        if missing { return L("folder missing") }
        if inUse { return L("in use") }
        let days = Int(Date().timeIntervalSince(lastUsed) / 86_400)
        return days == 0 ? L("today") : L("\(days) days ago")
    }
}

/// Fixed precision, so that sizes line up in a column. nil until something has been measured.
func worktreeSize(_ trees: [Worktree]) -> String? {
    let known = trees.compactMap(\.bytes)
    guard !known.isEmpty else { return nil }
    let bytes = Double(known.reduce(0, +))
    let (value, unit, digits) = bytes >= 1e9 ? (bytes / 1e9, UnitInformationStorage.gigabytes, bytes >= 9.95e9 ? 0 : 1) : (bytes / 1e6, .megabytes, 0)
    return Measurement(value: value, unit: unit)
        .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(digits))))
}

func cleanupTitle(_ status: Status) -> String {
    let count = status.safe.count
    return worktreeSize(status.safe).map { L("Clean up \(count) (\($0))") } ?? L("Clean up \(count)")
}

struct StatusView: View {
    enum Size { case small, medium, large }
    let status: Status?
    let size: Size

    var body: some View {
        if let status {
            switch size {
            case .small:
                VStack(alignment: .leading, spacing: 0) {
                    count(status)
                    Spacer(minLength: 0)
                    facts(status)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            case .medium:
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 0) {
                        count(status)
                        Spacer(minLength: 0)
                        facts(status)
                    }
                    .frame(width: 104, alignment: .leading)
                    VStack(spacing: 0) { ForEach(status.trees.prefix(5)) { row($0).frame(maxHeight: .infinity) } }
                }
            case .large:
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        count(status)
                        Spacer()
                        facts(status, alignment: .trailing)
                    }
                    Divider().padding(.top, 10).padding(.bottom, 4)
                    VStack(spacing: 0) { ForEach(status.trees.prefix(status.safe.isEmpty ? 7 : 6)) { row($0).frame(maxHeight: .infinity) } }
                        .frame(maxHeight: .infinity, alignment: .top)
                    if !status.safe.isEmpty {
                        Link(destination: URL(string: "worktreewidget://cleanup")!) {
                            Text(cleanupTitle(status)).font(.callout.weight(.medium)).foregroundStyle(Color.primary)
                                .frame(maxWidth: .infinity).padding(.vertical, 7)
                                .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                        }
                        .padding(.top, 8)
                    }
                }
            }
        } else {
            Text(L("No data yet. Click to open the app.")).font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func count(_ status: Status) -> some View {
        VStack(alignment: .leading, spacing: -2) {
            Text(verbatim: "\(status.trees.count)").font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit()
            HStack(spacing: 5) {
                Text(status.trees.count == 1 ? L("Worktree") : L("Worktrees")).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                // Links do not work in the small widget, there a click anywhere opens the window.
                if size != .small {
                    Link(destination: URL(string: "worktreewidget://help")!) { Image(systemName: "info.circle") }
                        .font(.subheadline).foregroundStyle(.secondary).accessibilityLabel(L("Legend and help"))
                }
            }
        }
        .fixedSize()
    }

    private func facts(_ status: Status, alignment: HorizontalAlignment = .leading) -> some View {
        VStack(alignment: alignment, spacing: 3) {
            // The app writes every 5 minutes. An old status means it is not running.
            if Date().timeIntervalSince(status.date) > 7_200 {
                Text(L("As of \(status.date.formatted(.dateTime.day().month().hour().minute()))")).foregroundStyle(.orange)
            }
            if let total = worktreeSize(status.trees) { Text(total).foregroundStyle(.secondary) }
            Text(L("\(status.stale.count) unused")).foregroundStyle(.secondary)
                .accessibilityLabel("\(status.stale.count): " + L("Unused for \(status.days) days or more"))
            if !status.dirty.isEmpty {
                HStack(spacing: 4) { WorktreeState.uncommitted.icon; Text(L("\(status.dirty.count) uncommitted")) }
            }
        }
        .font(.caption).lineLimit(1).minimumScaleFactor(0.75)
    }

    private func row(_ tree: Worktree) -> some View {
        HStack(spacing: size == .large ? 9 : 7) {
            tree.state.icon.font(.system(size: size == .large ? 17 : 13))
            VStack(alignment: .leading, spacing: 0) {
                Text(tree.name).font(size == .large ? .callout : .caption).truncationMode(.middle)
                if size == .large { Text(verbatim: "\(tree.repoName) · \(tree.age)").font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            AgentIcon(agent: tree.agent, size: size == .large ? 16 : 13)
            Text(worktreeSize([tree]) ?? "–").font(size == .large ? .callout : .caption).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: size == .large ? 60 : 48, alignment: .trailing)
        }
        .lineLimit(1)
    }
}
