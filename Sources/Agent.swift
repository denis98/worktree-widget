import AppKit
import SwiftUI

/// Coding agents that keep worktrees in a place of their own.
enum Agent: String, Codable, CaseIterable {
    case claude = "Claude", codex = "Codex", cursor = "Cursor", conductor = "Conductor"
    case windsurf = "Windsurf", antigravity = "Antigravity", opencode = "OpenCode"

    private var folders: [String] {
        switch self {
        case .claude: ["/.claude/worktrees/"]
        case .codex: ["/.codex/worktrees/"]
        case .cursor: ["/.cursor/worktrees/"]
        case .conductor: ["/conductor/workspaces/"]
        case .windsurf: ["/.windsurf/worktrees/", "/.codeium/windsurf/worktrees/"]
        case .antigravity: ["/.gemini/antigravity/worktrees/", "/.gemini/antigravity-cli/worktrees/"]
        case .opencode: ["/.opencode/worktrees/", "/opencode/worktree/"]
        }
    }

    /// File the agent leaves in the Git directory of its worktrees, wherever they are.
    private var marker: String? {
        switch self {
        case .claude: "claude-desktop-worktree"
        case .codex: "codex-thread.json"
        default: nil
        }
    }

    private var bundleID: String {
        switch self {
        case .claude: "com.anthropic.claudefordesktop"
        case .codex: "com.openai.codex"
        case .cursor: "com.todesktop.230313mzl4w4u92"
        case .conductor: "com.conductor.app"
        case .windsurf: "com.exafunction.windsurf"
        case .antigravity: "com.google.antigravity"
        case .opencode: "ai.opencode.desktop"
        }
    }

    static func managing(path: String, gitDir: String) -> Agent? {
        // Agents can be nested (Claude inside a Conductor workspace): the innermost folder wins.
        let byFolder = allCases.compactMap { agent in
            agent.folders.compactMap { path.range(of: $0, options: .backwards)?.lowerBound }.max().map { (agent, $0) }
        }.max { $0.1 < $1.1 }?.0
        return byFolder ?? allCases.first { agent in
            agent.marker.map { FileManager.default.fileExists(atPath: gitDir + "/" + $0) } ?? false
        }
    }

    // The widget's sandbox cannot look up apps, so the app leaves their icons next to the status file.
    private var iconFile: URL { Status.file.deletingLastPathComponent().appendingPathComponent("\(rawValue).png") }

    @MainActor func exportIcon() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSWorkspace.shared.icon(forFile: app.path).draw(in: NSRect(x: 0, y: 0, width: 64, height: 64))
        NSGraphicsContext.restoreGraphicsState()
        try? bitmap.representation(using: .png, properties: [:])?.write(to: iconFile, options: .atomic)
        Self.images[self] = nil
    }

    // Drawn in every row, so the file is only read once.
    @MainActor private static var images: [Agent: NSImage] = [:]
    @MainActor fileprivate var image: NSImage? {
        if Self.images[self] == nil { Self.images[self] = NSImage(contentsOf: iconFile) }
        return Self.images[self]
    }
}

/// The icon of the installed app or its initial. Without an agent it leaves the space empty, so columns stay aligned.
struct AgentIcon: View {
    let agent: Agent?
    let size: CGFloat

    var body: some View {
        if let agent {
            Group {
                if let image = agent.image {
                    Image(nsImage: image).resizable()
                } else {
                    Text(agent.rawValue.prefix(1)).font(.system(size: size * 0.65, weight: .semibold, design: .rounded))
                        .frame(width: size * 0.86, height: size * 0.86)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: size * 0.2))
                }
            }
            .frame(width: size, height: size)
            .accessibilityLabel(L("Managed by \(agent.rawValue)"))
            .help(L("Managed by \(agent.rawValue)"))
        } else {
            Color.clear.frame(width: size, height: size).accessibilityHidden(true)
        }
    }
}
