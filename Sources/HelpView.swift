import SwiftUI

/// Legend of the symbols and answers to what the numbers mean.
struct HelpView: View {
    // From harmless to blocked, the order in which people meet them.
    private let states: [WorktreeState] = [.clean, .unpushed, .uncommitted, .operation, .nested, .inUse, .locked, .missing, .unreadable]

    @State private var showsSymbols = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(L("Legend and help"), selection: $showsSymbols) {
                Text(L("Symbols")).tag(true)
                Text(L("Good to know")).tag(false)
            }
            .pickerStyle(.segmented).labelsHidden().padding(.bottom, 4)
            if showsSymbols {
                ForEach(states, id: \.self) { state in
                    entry(state.label, state.explanation) { state.icon.font(.system(size: 17)).accessibilityHidden(true) }
                }
            } else {
                entry(L("Unused"), L("Counts from the last commit, checkout, change to an uncommitted file or Claude Code session, whichever is latest.")) { symbol("clock") }
                entry(L("Safe cleanup"), L("Removes only worktrees that are unused and clean. Branches stay. Files ignored by Git, such as node_modules or .env, are deleted for good.")) { symbol("sparkles") }
                entry(L("Uncommitted work"), L("Remove such worktrees with the trash button or by selecting them. Everything Git does not ignore is committed to a local branch “backup/…” first.")) { symbol("lifepreserver") }
                entry(L("Select several"), L("Click worktrees while holding ⌘ or ⇧, then remove them together. Those that cannot be removed cannot be selected.")) { symbol("checklist") }
                entry(L("Disk space"), L("Includes node_modules and build output and is measured every 6 hours. A little less may become free, because macOS shares identical files.")) { symbol("internaldrive") }
                entry(L("App icon"), L("Shows which app manages the worktree, such as Claude or Codex. No icon means that none was recognized.")) { symbol("app.dashed") }
                entry(L("Widget"), L("Shows the worktrees that have been unused the longest. This app has to run in the background to keep it up to date.")) { symbol("square.grid.2x2") }
            }
        }
        .padding(18)
        .frame(width: 390)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func symbol(_ name: String) -> some View { Image(systemName: name).font(.system(size: 14)).foregroundStyle(.secondary) }

    private func entry(_ title: String, _ text: String, @ViewBuilder icon: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 10) {
            icon().frame(width: 20, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
