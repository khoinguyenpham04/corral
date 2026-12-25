# Developing Corral

## Build and run

The Xcode Command Line Tools are enough; Xcode itself isn't needed.

```bash
scripts/build.sh --release --app && cp -R build/release/Corral.app /Applications/
```

```bash
scripts/build.sh --test
```

```bash
scripts/build.sh --previews
```

```bash
build/debug/Corral.app/Contents/MacOS/Corral --demo
```

`--test` runs the test suite. `--previews` renders the panel, the README's hero image and the app icon to `build/previews` without launching the app. After it, `build/debug/corral-preview --check` checks the Disk tab's logic, `--live <folder>` drives the panel in a window with real clicks and keys (unlock the screen first), and `--bench 100` times it with 100 worktrees. `--demo` runs the app with sample data, for screenshots.

`swift build` and `swift test` work too. The build script exists for machines without Xcode and for sandboxed shells.

- `Sources/CorralCore`: sampling, classification, grouping, sessions, hibernation, worktree disk use, the activity log, update checks. No UI.
- `Sources/CorralUI`: the panel, and the design system it's built from (SwiftUI).
- `Sources/Corral`: the menu bar app (status item, panel window, notifications, hotkey, settings).
- `Sources/CorralCLI`: `corral`.

## Design

The panel is 384 points wide, and everything in it starts and ends on a few lines, measured from its left edge. `Metrics` in `Theme.swift` has them.

| Line | What's on it |
| --- | --- |
| 18 | Corral's star, headings, checkboxes, chevrons and the footer's first button start here |
| 40 | Names start here, Corral's own included, and so do the icons inside an open row |
| 274 | The status of something inside an open row ends here |
| 302 | A row's buttons end here |
| 366 | Sizes and the footer's last button end here |

- **Text.** A row says what it is, where it belongs and how much it uses. Anything more goes in a tooltip. Each thing has one name everywhere, in the app and in `corral`: a worktree is Finished, Unfinished or Can't be moved, it's moved to the Trash, and it's restored from Recently deleted.
- **Colour has a meaning.** Orange (`ember`) is what you can do, red (`coral`) is what can't be undone or was left running, yellow (`mango`) is what needs you, and blue (`moon`) is what can sleep. Inside an open row, an icon has the colour of its kind: yellow for servers, purple for builds, red for leaks. An orange star is an agent at work. Everything else is black, white or grey.
- **One sky.** `Sky.swift` draws the range behind the header, and its hour says what the panel is about: sunset over Memory, red when memory is short, dusk when nothing runs, night over Disk and over agents that were just put to sleep, dawn while worktrees move to the Trash. The main button has the sunset's colours, the bright ones only past its words. The README's picture and the installer show the same place, larger. There's no other decoration.
- **Pixels.** A sky has nine flat colours. Between two of them, pixels take turns in an 8 × 8 pattern, and that's also how one hour gives way to the next. A pixel is 2 points.
- **Words come first.** The light sinks around the words in the header, and `--check` fails if a letter there or on the main button has less than 4.5:1 contrast with what's behind it, at any hour, in dark or light. With Increase Contrast on, there's no sky.
- **It costs next to nothing.** The sky moves 12 times a second in a layer of its own, for about 1% of one core or less, and only while the panel is open. In SwiftUI it took a whole core, because every frame drew the panel again. It stands still with Reduce Motion or Low Power Mode on.
- **One filled button per page.** Stopping takes a second click on the same button. What can be undone takes one click, and the footer offers Undo. Buttons side by side are the same size.
- **One fact, one place.** An open row leaves its ports and its agents' states to the lines inside it. The number at the top is what the rows under it add up to.
- **Nothing jumps.** Rows have fixed heights, buttons that show on hover keep their place, and a grey bar stands in for a number until it's known.
- **Logos.** Apps and agents show their own icon, as macOS draws it.
- **Sizes.** `Format.bytes` counts memory like Activity Monitor, where 1 GB is 1,073,741,824 bytes. `Format.size` counts files like Finder, where it's 1,000,000,000.

`DesignTests` fails when text joins words with a separator like "·", has a straight apostrophe, is set in capitals, or uses a smooth gradient, a blur or a monospaced font for anything but a port. For the rest, look at the pictures `--previews` draws.

## How it works

Corral reads the process table with `sysctl` and `libproc`, the same calls Activity Monitor uses, and its **Memory** column matches Activity Monitor's (physical footprint). It needs no special permissions. A footprint includes memory that macOS compressed or moved to disk, so footprints can add up to more than the Mac has. That's why Other apps has no total and says how full the Mac's memory is instead.

- **Grouping.** Each process tree under a shell, an app or launchd becomes one group, such as an agent session or `astro dev :4461`. Dev servers an agent starts get their own group.
- **Checkouts.** Groups belong to the git worktree of their working directory. Corral reads `.git` files directly and runs no `git` commands for this. It recognises worktrees made by Claude, Codex, T3 Code, Conductor and Cursor.
- **Leaked processes.** A dev server whose parent has exited, and which launchd isn't running on purpose, is marked leaked. Daemons started on purpose (`turbo daemon`, `--daemon`) and tools working from a hidden folder in your home (`~/.git-ai`) aren't.
- **Edit times.** "Edited 7 min ago" comes from FSEvents, ignoring `node_modules`, build output and dot-folders.
- **Finding worktrees.** Corral reads each repository's `.git/worktrees`, for the repositories something has run in and those behind the folders agents keep worktrees in. One FSEvents stream covers the worktrees, those entries and the branches. A stream can start and still hear nothing, so Corral also writes to a folder of its own and expects to hear about it. Until it does, no worktree counts as Finished.
- **Finished.** A worktree is Finished when all of these hold: its commits are in the default branch (by ancestry, or because merging them would change nothing, which catches squash merges); git lists no change but files in `WorktreeGit.isLeftover`; nothing in it was edited for a day; and nothing changed since Corral last asked git. `IdleWorktree.tier` decides, for the app and the CLI.
- **Moving to the Trash.** `WorktreeTrash.clean` does one worktree at a time: ask git again, copy what git doesn't have to `~/Library/Application Support/Corral/Saved`, write down the move in `worktrees.json`, lock and rename its git entry, move the folder to the Trash, then look once more for anything written meanwhile. If macOS won't let Corral look in the Trash, it looks right before the move as well. A crash after any step leaves something `settle` finishes or undoes, and `SavedCopyTests` stops after each one. Copies are APFS clones, which take no space until the Trash is emptied.
- **Sleep.** The code calls it hibernating, from before it had a word people know. Saves how to resume, then sends SIGTERM to an idle agent's process group, and SIGKILL after 3 seconds if it's still running. Every PID is re-checked against its start time first. Agents that are working are never stopped. Records live in `~/Library/Application Support/Corral/hibernated.json`, shared with the CLI. A sleeping agent doesn't keep its worktree from the Trash: Wake restores the worktree first when its folder is gone.
- **Stop.** The same signals, for servers and builds. `StopPolicy` decides what may be stopped, and the app and the CLI both follow it. Each action is appended to `activity.jsonl` in the same folder, with command lines masked for secrets.
- **Updates.** Once a day, `git ls-remote --tags` against the repository, with prompts turned off so git never asks for anything. It never runs `/usr/bin/git`, which offers to install the developer tools on Macs without them.
- **Battery.** Samples every 2 s while the panel is open and every 10 s otherwise.

## Harnesses

| Harness | Detected | Title and idle time from | Sleep and Wake |
| --- | --- | --- | --- |
| Claude Code (terminal) | `claude` | `~/.claude/sessions/<pid>.json` | `claude --resume <id>` in the original iTerm/Terminal tab, or a new window |
| Claude Desktop | its CLI sessions | same registry | stops the session's CLI; it resumes, with its history, on your next message |
| Codex | `codex` | open rollout file plus `state_*.sqlite` | `codex resume <id>` |
| Codex Desktop (ChatGPT.app) | `codex app-server` | same | shown, not stopped (one server for every thread) |
| OpenCode | `opencode` | `opencode.db` | `opencode --session <id>` |
| Pi / oh-my-pi | `pi`, `omp` | `~/.pi/agent/sessions` | `pi --session <id>` |
| Devin, Gemini, Cursor Agent, Amp, Copilot, Goose, Aider, Crush | by executable | CPU activity | Devin: `devin --continue`; others shown and stoppable |
| VS Code / Cursor / Devin Desktop / T3 Code | their agent processes | as above | the app restores its own sessions |

Teaching Corral a new harness takes an entry in `Classifier.agentRole`, plus a session reader in `Sources/CorralCore/Sessions` if the harness keeps titles on disk.

## Release

1. Bump `VERSION` and add a `## <version>` section to `CHANGELOG.md`. Commit and push.
2. Run `scripts/release.sh`. It needs `gh`, signed in. It runs the tests, builds a universal (Apple Silicon + Intel) `.dmg`, and publishes a GitHub release with it and its SHA-256 attached and the changelog as its notes. `scripts/install.sh` downloads both from there and refuses a download whose fingerprint doesn't match. `--dry-run` builds without publishing.
3. Deploy the website, since its download link has the version in it: `cd site && pnpm install && pnpm run deploy`. It needs a `cf` login for the Cloudflare account that has the domain.

The README's Download link always points at the newest release, and running copies of Corral notice it within a day.

Builds are ad-hoc signed. To sign with a Developer ID instead, set `CORRAL_SIGN_IDENTITY="Developer ID Application: …"` before releasing.

## Managing Corral on many Macs

A configuration profile can set these keys in the `io.github.khoinguyenpham04.corral` domain. Anything a profile sets can't be changed in Settings.

- `readOnly` (Boolean): show memory, never stop or move anything.
- `checkForUpdates` (Boolean): the daily update check.
- `autoHibernate` (Boolean) and `autoHibernateHours` (Integer).
