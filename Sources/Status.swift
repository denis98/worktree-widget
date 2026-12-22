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
enum WorktreeState {
    case unreadable, missing, operation, uncommitted, unpushed, locked, inUse, clean

    // Every state has its own symbol, so color never carries the meaning alone.
    var symbol: String {
        switch self {
        case .unreadable: "xmark.circle.fill"
        case .missing: "questionmark.circle.fill"
        case .operation: "arrow.triangle.2.circlepath.circle.fill"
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
        case .uncommitted: .orange
        case .unpushed: .yellow
        case .inUse: .blue
        case .clean: .green
        }
    }

    var label: String {
        switch self {
        case .unreadable: L("unreadable")
        case .missing: L("folder missing")
        case .operation: L("Git operation in progress")
        case .uncommitted: L("uncommitted work")
        case .unpushed: L("commits not pushed")
        case .locked: L("locked")
        case .inUse: L("in use")
        case .clean: L("everything committed and pushed")
        }
    }

    var icon: some View {
        Image(systemName: symbol).symbolRenderingMode(.palette).foregroundStyle(.white, color)
            .accessibilityLabel(label).help(label)
    }
}

extension Worktree {
    var state: WorktreeState {
        if error != nil { return .unreadable }
        if missing { return .missing }
        if operation != nil { return .operation }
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

/// nil until something has been measured.
func worktreeSize(_ trees: [Worktree]) -> String? {
    let known = trees.compactMap(\.bytes)
    return known.isEmpty ? nil : ByteCountFormatter.string(fromByteCount: known.reduce(0, +), countStyle: .file)
}

func cleanupTitle(_ status: Status) -> String {
    let count = status.safe.count
    return worktreeSize(status.safe).map { L("Clean up \(count) safely (\($0))") } ?? L("Clean up \(count) safely")
}

struct StatusView: View {
    enum Size { case small, medium, large }
    let status: Status?
    let size: Size

    var body: some View {
        if let status {
            switch size {
            case .small: summary(status)
            case .medium:
                HStack(spacing: 14) {
                    summary(status).frame(width: 118)
                    rows(status, 4)
                }
            case .large:
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top) { count(status); Spacer(); facts(status, alignment: .trailing) }
                    Divider()
                    rows(status, status.safe.isEmpty ? 7 : 6)
                    if !status.safe.isEmpty {
                        Link(destination: URL(string: "worktreewidget://cleanup")!) {
                            Text(cleanupTitle(status)).font(.callout.weight(.medium))
                                .frame(maxWidth: .infinity).padding(.vertical, 6)
                                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
        } else {
            Text(L("No data yet. Click to open the app.")).font(.callout).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func summary(_ status: Status) -> some View {
        VStack(alignment: .leading) { count(status); Spacer(minLength: 0); facts(status, alignment: .leading) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func count(_ status: Status) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: "\(status.trees.count)").font(.system(size: 38, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(status.trees.count == 1 ? L("Worktree") : L("Worktrees")).font(.subheadline.weight(.medium))
        }
        .accessibilityElement(children: .combine)
    }

    private func facts(_ status: Status, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 3) {
            // The app writes every 5 minutes. An old status means it is not running.
            if Date().timeIntervalSince(status.date) > 7_200 {
                Text(L("As of \(status.date.formatted(.dateTime.day().month().hour().minute()))")).foregroundStyle(.orange)
            }
            if let total = worktreeSize(status.trees) { Text(L("\(total) used")) }
            Text(L("\(status.stale.count) unused ≥ \(status.days) d"))
            if !status.dirty.isEmpty {
                HStack(spacing: 3) { WorktreeState.uncommitted.icon; Text(L("\(status.dirty.count) uncommitted")).bold() }
            }
        }
        .font(.caption).lineLimit(1).minimumScaleFactor(0.75)
    }

    private func rows(_ status: Status, _ limit: Int) -> some View {
        let more = status.trees.count - limit
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(status.trees.prefix(limit)) { tree in
                HStack(spacing: 6) {
                    tree.state.icon.font(size == .large ? .title3 : .callout)
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 4) {
                            Text(tree.name).font(.callout).truncationMode(.middle)
                            tree.agent?.icon(size: 14)
                        }
                        if size == .large { Text(verbatim: "\(tree.repoName) · \(tree.age)").font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 4)
                    Text(worktreeSize([tree]) ?? "–").font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                }
                .lineLimit(1)
                .frame(maxHeight: .infinity)
            }
            if more > 0 { Text(L("+ \(more) more")).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}
