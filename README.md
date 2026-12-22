<p align="center"><img src="docs/icon.png" width="128" alt=""></p>
<h1 align="center">Worktree Widget</h1>
<p align="center">A macOS desktop widget that shows your Git worktrees: how many there are, how much disk space they take,<br>which ones hold uncommitted work, and which ones you can safely remove.</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/widgets-dark.png">
  <img src="docs/widgets-light.png" alt="The widget in three sizes. Each worktree has a colored state symbol, the icon of the agent that manages it, and its size.">
</picture>

Coding agents create a worktree for every task and rarely clean up after themselves. This widget keeps an eye on them.

- **On the desktop.** A real WidgetKit widget in three sizes.
- **Disk space** of every worktree, including `node_modules` and build output.
- **Unused worktrees.** You choose after how many days a worktree counts as unused.
- **Careful cleanup.** One click removes what is committed, pushed and unused. Or select several worktrees with ⌘ or ⇧ and remove them together. Uncommitted work is saved first.
- **Knows your agents.** Recognizes worktrees of Claude, Codex, Cursor, Conductor, Windsurf, Antigravity and OpenCode.
- **Private.** No network access, no analytics.
- English, German, French and Spanish.

## Install

Requires macOS 14 or later and the Command Line Tools (`xcode-select --install`). Xcode is not needed.

```sh
git clone https://github.com/denis98/worktree-widget.git
cd worktree-widget
./build.sh --install
```

This builds the app on your Mac, copies it to `~/Applications` and opens it.

1. Choose the folders that contain your Git repositories.
2. Right-click the desktop, choose **Edit Widgets…**, search for "Worktree" and drag a size onto the desktop.
3. Turn on **Start at login** in the window's ⋯ menu. The app collects the data for the widget in the background.

A click on the widget opens the window with all worktrees. The ⓘ button, also in the medium and large widget, explains every symbol:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/window-dark.png">
  <img src="docs/window-light.png" alt="The window lists unused and recently used worktrees with state, agent, age and size, and a button to clean up. Next to it the legend of all symbols.">
</picture>

## States

| Symbol | Meaning | Can be removed |
|---|---|---|
| 🟢 check mark | everything committed and pushed | yes, also with **Clean up** once unused |
| 🟡 arrow up | commits that are not pushed | when you pick it, the local branch stays |
| 🟠 pencil | uncommitted work | when you pick it, after a backup |
| 🟣 circling arrows | rebase, merge, cherry-pick, revert or bisect in progress | no, finish or abort it first |
| 🟤 box | another worktree, or a repository with work of its own, lies inside | no, move or remove it first |
| 🔵 play | a running process works in this folder | no |
| ⚪️ lock | locked with `git worktree lock` | no |
| ⚪️ question mark | the folder is gone, only Git's entry is left | when you pick it |
| 🔴 cross | Git could not read it | no |

If several apply, the most urgent one is shown.

“When you pick it” means with its trash button, or by selecting one or more worktrees and choosing **Remove** at the bottom, in the context menu or with the Delete key.

## What happens when you remove a worktree

- The app runs `git worktree remove`, never with `--force`, and checks the state again right before.
- Branches stay.
- Uncommitted work, including new files, is first committed to a new local branch `backup/<name>-<date>`. Commits that only a detached HEAD points to are kept there as well.
- Changes hidden with `git update-index --skip-worktree` or `--assume-unchanged` count as uncommitted work and are saved too.
- A worktree is kept if another worktree or a repository with work of its own lies inside it, even in an ignored folder.
- **Files ignored by Git are deleted for good**, for example `.env` and `node_modules`. The dialog says so before anything happens.

## How it decides

**Unused** counts from the latest of: last commit or checkout in the worktree, last change to an uncommitted file, last Claude Code session in it. A worktree with a running process is always in use.

**Agents** are recognized by where they keep their worktrees, for Claude and Codex also by a file they leave in the Git directory. The icon is taken from the installed app. If it is not installed, you see its initial.

**Disk space** is measured with `du` every 6 hours. macOS can share identical blocks between copies of a file, so removing a worktree may free a little less than shown.

## Limits

- Repositories are found up to six folder levels below the folders you choose. Worktrees of bare repositories and of submodules are not found.
- "Pushed" means that a remote branch contains the commits. After a squash merge with a deleted branch, a worktree therefore still shows unpushed commits.
- Git runs the filters a repository configures, such as Git LFS, just like `git status` in the terminal. Only choose folders with repositories you trust.
- Tested on macOS 15 with Apple silicon. macOS 14 and Intel should work but are untested.

## Development

```sh
./build.sh    # build into build/
./test.sh     # build, run all Git cases in a throwaway repository, check the translations
```

`Sources/Core.swift` holds everything that touches Git, `Sources/Status.swift` the widget views, `Sources/MainView.swift` the window. The widget is sandboxed and can only read the status file the app writes to `~/Library/Application Support/Worktree Widget`.

To add a language, copy `Resources/de.lproj`, translate it and run `./test.sh`. To add an agent, extend `Sources/Agent.swift`.

The images in `docs` come from `"build/Worktree Widget.app/Contents/MacOS/WorktreeWidget" --snapshot docs -AppleLanguages "(en)" -AppleLocale en`, the app icon from `swift tools/icon.swift`.

## License

[MIT](LICENSE). Product names and icons of the agents belong to their owners. This project is not affiliated with them.
