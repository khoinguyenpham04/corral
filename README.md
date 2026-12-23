<img src="docs/icon.png" width="88" alt="">

# Corral

**See which worktree is eating your memory or your disk, and put idle coding agents to sleep.**

Corral lives in your menu bar. It groups everything running on your Mac by git worktree, so agents, dev servers, build watchers and forgotten servers each show up where they belong, and you can free their memory in a click. Worktrees you're done with show how much disk they hold, and you can clean up as many as you like at once: Corral shows you what's in each one first, and keeps a copy of anything git doesn't have. Everything stays on your Mac.

**[Download Corral for macOS](https://github.com/khoinguyenpham04/corral/releases/latest)** · macOS 14 or later · Apple Silicon and Intel · Free and open source · Early preview

![Corral's panel open under its menu bar icon](docs/hero.jpg)

## Install

Paste this into Terminal. macOS won't stop Corral the first time it opens, because no browser downloaded it. It runs [scripts/install.sh](scripts/install.sh) from this repo, which checks the download against the release's SHA-256 fingerprint before installing anything.

```bash
curl -fsSL https://raw.githubusercontent.com/khoinguyenpham04/corral/main/scripts/install.sh | bash
```

Or download the `.dmg` from the [latest release](https://github.com/khoinguyenpham04/corral/releases/latest), drag **Corral** onto **Applications** and open it. Corral isn't notarized by Apple, so macOS stops it once: click **Done**, then **System Settings → Privacy & Security → Open Anyway**.

After that, Corral updates itself. When a new version is out, click **Install** in the panel.

## What it does

- **Memory by worktree.** One bar splits your memory into agents, dev servers, builds and shared services, with a piece for each worktree: hover a row and its pieces light up. Each row has the same split as a thin rail beside it. Click a row to see what runs inside.
- **Ports at a glance.** Every dev server shows the port it listens on, read from macOS rather than guessed from its command line. Click a port to open it in your browser.
- **Agents by name.** Sessions show their titles and whether they're working, idle or waiting for you. A ☾ marks worktrees with idle agents; click it to hibernate them.
- **Hibernate and Wake.** One click stops idle agents and frees their memory. Their sessions stay on disk, so Wake picks up where you left off.
- **Leaked servers.** Dev servers still running after their terminal or agent closed are marked Leaked, and one button stops them all.
- **Disk by idle worktree.** The Disk tab sorts worktrees with nothing running in them into Ready, Review and Keeping. Ready means finished: every commit is in the main branch, squash merges included, nothing is uncommitted but files tools leave behind, and nobody has touched it for a day. Everything else you could clean up is under Review, with the reason, like "40 uncommitted files, nothing committed". Each row is named after the Claude Code session that worked in it, or its folder, and says what removing it frees once the Trash is emptied. Packages pnpm and bun share from their store barely count, so the numbers are often a quarter of what Finder shows; if anything, they're on the low side. When your disk is nearly full, the panel says so.
- **Clean up, and change your mind.** Search, sort, and check worktrees one by one or a repository at a time. **Review** then lists each one with its size, the work in it and what Corral saves first, and nothing moves until you say so there. A row's own **Trash** button takes two clicks, and opens the same page if there's anything in it to go over. Undo puts them back, and Recently cleaned up makes one again even after you've emptied the Trash.
- **Safe by default.** Stopping takes two clicks. Corral never touches container VMs or sessions an app manages, never hibernates an agent mid-task, and keeps a log of everything it does.

Press **⌃⌥⌘M** to open it from anywhere, and **⌘1** or **⌘2** to switch between memory and disk. Right-click the icon for a quick Hibernate.

## Works with

| Tool | What Corral does |
| --- | --- |
| Claude Code, Codex, OpenCode, Pi, oh-my-pi | Titles and idle time; Hibernate, and Wake in the tab it ran in |
| Claude Desktop | Titles and idle time; Hibernate, and the session resumes on your next message |
| Codex Desktop, VS Code, Cursor, Devin Desktop, T3 Code | Shows their agents; the app keeps its own sessions |
| Devin CLI, Gemini, Cursor Agent, Amp, Copilot, Goose, Aider, Crush | Shows them, and stops them if you ask |
| Colima, Docker Desktop, OrbStack, Postgres, Redis and friends | Shows them as shared, with how to stop them |

People who don't use worktrees still see their biggest apps, under "Other apps".

## From the terminal

The welcome card, or **Settings → Command line**, adds `corral` to your terminal:

```text
corral                 worktrees, what runs in them, and their memory
corral agents --idle   agent sessions idle past the threshold
corral hibernate       stop idle agents (--dry-run to preview)
corral wake            resume the hibernated session for this directory
corral disk            idle worktrees: ready, to review, or kept, and what each frees
corral saved           copies of the worktrees Corral cleaned up
corral restore NAME    bring one back, from the Trash or from its copy
corral log             everything Corral stopped, hibernated, woke or cleaned up
corral status          one line for prompts and tmux: "21.1 GB · ☾6"
```

## Safety and privacy

Corral is an early preview, built to be safe to leave running.

- **It looks; you decide.** Corral reads the list of running processes the way Activity Monitor does. Nothing it sees leaves your Mac, and it never asks for your password.
- **Nothing stops by accident.** Stopping takes two clicks and Hibernate has Undo. Corral never touches container VMs or sessions an app manages, never hibernates an agent mid-task, and logs everything it does under **Activity**.
- **Your work is copied before a worktree moves.** Corral keeps a copy of everything in it that git doesn't have: changed and new files, what's staged, and files git ignores that nothing would make again, like `.env` or a local database. It looks once more after the move and adds anything written meanwhile. If any of that can't be copied, or there's new work in it since you looked, the worktree stays. The copies are ordinary files in `~/Library/Application Support/Corral/Saved`, outside your repository. Each stays until its worktree is back or you delete it, and they take disk space once the Trash is emptied. Ignored files over 5 MB aren't copied, and neither are folders tools rebuild, like `node_modules`; they go to the Trash with the worktree, and Corral names the big ones first. A worktree's own git settings and its sparse checkout aren't kept either.
- **Some worktrees never move.** A worktree stays where it is while something runs in it, and when it has commits on no branch, a hibernated session, a git lock, a merge or rebase under way, submodules with history or files of their own, another checkout inside, or more than 100 MB of changed and new files. Corral asks git again right before each move, and never deletes a commit or a branch.
- **It can come back.** Until you empty the Trash, Undo, or Put Back in Finder, brings a worktree back where it was, on its branch when that's still free. After that, Restore checks it out again and puts its files back.
- **Want to just look first?** Turn on **Settings → Read-only**, and Corral can't stop or move anything.
- **Checked updates.** Once a day Corral asks GitHub whether a new version is out. It needs no account and you can turn it off. Corral makes no other network request; in a partial clone, git may fetch files it's missing when you restore a worktree. Every install and update is checked against its published SHA-256 fingerprint, and your current version stays in place until the new one is ready.
- **Easy to remove.** **Settings → Uninstall** moves Corral to the Trash and removes its settings, data, `corral` command and login item. Copies of worktrees it cleaned up stay, and it says where. Worktrees still in the Trash keep their git entries, locked, with a note saying how to bring them back.
- **Nothing hidden.** All the code is here, and [docs/DEVELOPING.md](docs/DEVELOPING.md) shows how to build Corral yourself.

Found a problem or have an idea? **⋯ → Send Feedback…** opens a [GitHub issue](https://github.com/khoinguyenpham04/corral/issues) with your versions filled in.

## Building and contributing

See [docs/DEVELOPING.md](docs/DEVELOPING.md).

## License

MIT. See [LICENSE](LICENSE).
