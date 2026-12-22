import SwiftUI

/// Renders window and widgets with sample data for the README: WorktreeWidget --snapshot <folder>
@MainActor func snapshot(to folder: String) throws {
    func tree(_ path: String, _ repo: String, days: Double, gigabytes: Double, agent: Agent? = nil, _ change: (inout Worktree) -> Void = { _ in }) -> Worktree {
        var tree = Worktree(path: "/Users/you/" + path, repo: "/Users/you/Code/" + repo, branch: "main")
        tree.agent = agent ?? .managing(path: tree.path, gitDir: "")
        tree.lastUsed = Date().addingTimeInterval(-days * 86_400 - 60)
        tree.bytes = Int64(gigabytes * 1e9)
        change(&tree)
        return tree
    }
    let trees = [
        tree("Code/shop/.claude/worktrees/checkout-redesign", "shop", days: 21, gigabytes: 1.62),
        tree(".codex/worktrees/4f1c/shop", "shop", days: 16, gigabytes: 1.48) { $0.changes = ["src/cart.ts", "src/cart.test.ts", "README.md"] },
        tree(".cursor/worktrees/api/rate-limits", "api", days: 12, gigabytes: 0.74),
        tree("Code/api-hotfix", "api", days: 9, gigabytes: 0.71) { $0.unpushed = 2 },
        tree("Code/shop/.claude/worktrees/search-index", "shop", days: 8, gigabytes: 1.55) { $0.operation = "Rebase" },
        tree(".codex/worktrees/a27e/api", "api", days: 3, gigabytes: 0.69),
        tree("Code/shop/.claude/worktrees/dark-mode", "shop", days: 1, gigabytes: 1.6) { $0.locked = true },
        tree("Code/shop/.claude/worktrees/invoice-export", "shop", days: 0, gigabytes: 1.58) { $0.inUse = true },
    ]
    // Merged into the arguments, so -AppleLanguages "(fr)" keeps working.
    let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    UserDefaults.standard.setVolatileDomain(arguments.merging(["days": 7, "folders": ["/Users/you/Code"]]) { $1 }, forName: UserDefaults.argumentDomain)
    Agent.allCases.forEach { $0.exportIcon() }
    let model = Model(trees: trees)

    func card(_ view: some View, _ width: CGFloat, _ height: CGFloat) -> some View {
        view.frame(width: width, height: height)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 22))
            .clipShape(RoundedRectangle(cornerRadius: 22))
            .shadow(color: .black.opacity(0.25), radius: 12, y: 5)
    }
    func widget(_ size: StatusView.Size, _ width: CGFloat, _ height: CGFloat) -> some View {
        card(StatusView(status: model.status, size: size).padding(16), width, height)
    }
    func save(_ name: String, _ view: some View) throws {
        let host = NSHostingView(rootView: view.padding(36)
            .background(LinearGradient(colors: [.indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: folder + "/\(name).png"))
    }
    for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
        NSApplication.shared.appearance = NSAppearance(named: appearance)
        try save("widgets-\(suffix)", HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 24) { widget(.medium, 364, 170); widget(.small, 170, 170) }
            widget(.large, 364, 382)
        })
        try save("window-\(suffix)", card(MainView(model: model), 440, 620))
    }
}
