<img src="docs/icon.png" width="88" alt="">

# Corral

**See which worktree is eating your memory or your disk, and put idle coding agents to sleep.**

Corral lives in your menu bar. It groups everything running on your Mac by git worktree, so agents, dev servers, build watchers and forgotten servers each show up where they belong, and you can free their memory in a click. Worktrees you're done with show how much disk they hold, and you can move as many as you like to the Trash at once: Corral shows you what's in each one first, and keeps a copy of anything git doesn't have. Everything stays on your Mac.

**[Download Corral for macOS](https://github.com/khoinguyenpham04/corral/releases/latest)**

For macOS 14 or later, on Apple Silicon and Intel. Free and open source. This is an early preview.

<img src="docs/hero.png" width="830" alt="Corral's panel open under its menu bar icon, at night, with the moon over a fence">

## Install

Paste this into Terminal. macOS won't stop Corral the first time it opens, because no browser downloaded it. It runs [scripts/install.sh](scripts/install.sh) from this repo, which checks the download against the release's SHA-256 fingerprint before installing anything.

```bash
curl -fsSL https://raw.githubusercontent.com/khoinguyenpham04/corral/main/scripts/install.sh | bash
```

Or download the `.dmg` from the [latest release](https://github.com/khoinguyenpham04/corral/releases/latest), drag **Corral** onto **Applications** and open it. Corral isn't notarized by Apple, so macOS stops it once: click **Done**, then **System Settings → Privacy & Security → Open Anyway**.

After that, Corral updates itself. When a new version is out, click **Install** in the panel.

## What it does

- **Memory by worktree.** Every worktree with something running in it, biggest first. Click one to see its servers, builds and agents, and what each of them uses.
- **Ports.** Every dev server shows the port it listens on, read from macOS rather than guessed from its command line. Click a port to open it in your browser.
- **Agents by name.** Sessions show their title and whether they're working, idle or waiting for you. A ☾ marks worktrees with idle agents; click it to put them to sleep.
- **Sleep and Wake.** One click puts idle agents to sleep, which stops them and frees their memory. Their sessions stay on disk, so Wake picks up where you left off.
- **Leaked servers.** Dev servers still running after their terminal or agent closed are marked, and one button stops them all.
- **Disk by idle worktree.** The Disk tab lists the worktrees with nothing running in them as Finished, Unfinished or Can't be moved. Finished means every commit is in the main branch, squash merges included, nothing is uncommitted but files tools leave behind, and nobody has touched it for a day. The others say why, like "40 uncommitted files". Each one is named after the Claude Code session that worked in it, or its folder, with the space you get back once the Trash is emptied. Packages pnpm and bun share from their store barely count, so the numbers are often a quarter of what Finder shows; if anything, they're on the low side. When your disk is nearly full, the panel says so.
- **Move many to the Trash, and get them back.** Search, sort, and select worktrees one by one or a section at a time. **Review** lists what you picked, with each one's size, the files Corral saves first and the commits that stay on its branch. Nothing moves until you confirm there. **Undo** puts them back, and **Recently deleted** restores one even after you've emptied the Trash.
- **A sky that goes with it.** The sun sets over your worktrees and turns red when memory is short. It's night over the idle ones, and the sun comes up as you move them to the Trash. Put agents to sleep, and night falls on them too.
- **Safe by default.** Stopping takes two clicks. Corral never touches container VMs or sessions an app manages, never puts an agent to sleep mid-task, and keeps a log of everything it does.

Press **⌃⌥⌘M** to open it from anywhere, and **⌘1** or **⌘2** to switch between memory and disk. Right-click the icon to put idle agents to sleep.

## Works with

| Tool | What Corral does |
| --- | --- |
| Claude Code, Codex, OpenCode, Pi, oh-my-pi | Titles and idle time; Sleep, and Wake in the tab it ran in |
| Claude Desktop | Titles and idle time; Sleep, and the session resumes on your next message |
| Codex Desktop, VS Code, Cursor, Devin Desktop, T3 Code | Shows their agents; the app keeps its own sessions |
| Devin CLI, Gemini, Cursor Agent, Amp, Copilot, Goose, Aider, Crush | Shows them, and stops them if you ask |
| Colima, Docker Desktop, OrbStack, Postgres, Redis and friends | Shows them as shared, with how to stop them |

People who don't use worktrees still see their biggest apps, under "Other apps".

## From the terminal

**Settings → Command line tool → Install** adds `corral` to your terminal:

```text
corral                 worktrees, what runs in them, and their memory
corral agents --idle   idle agents, and how long each has been idle
corral sleep           stop idle agents (--dry-run to preview)
corral wake            wake the sleeping agent in this directory
corral disk            idle worktrees: which are finished, and what each frees
corral saved           recently deleted worktrees
corral restore NAME    bring one of them back, from the Trash or from its copy
corral log             everything Corral stopped, put to sleep, woke or deleted
corral status          one line for prompts and tmux: "15.1 GB  ☾6"
```

## Safety and privacy

Corral is an early preview, built to be safe to leave running.

- **It looks; you decide.** Corral reads the list of running processes the way Activity Monitor does. Nothing it sees leaves your Mac, and it never asks for your password.
- **Nothing stops by accident.** Stopping takes two clicks and Sleep has Undo. Corral never touches container VMs or sessions an app manages, never puts an agent to sleep mid-task, and logs everything it does under **Activity**.
- **Your work is copied before a worktree moves.** Corral keeps a copy of everything in it that git doesn't have: changed and new files, what's staged, and files git ignores that nothing would make again, like `.env` or a local database. It looks once more after the move and adds anything written meanwhile. If any of that can't be copied, or there's new work in it since you looked, the worktree stays. The copies are ordinary files in `~/Library/Application Support/Corral/Saved`, outside your repository. Each stays until its worktree is back or you delete it, and they take disk space once the Trash is emptied. Ignored files over 5 MB aren't copied, and neither are folders tools rebuild, like `node_modules`; they go to the Trash with the worktree, and Corral names the big ones first. A worktree's own git settings and its sparse checkout aren't kept either.
- **Some worktrees stay until you say what to do.** A worktree stays where it is while something runs in it, and when it has commits on no branch, a git lock, a merge or rebase under way, submodules with history or files of their own, another checkout inside, or more than 100 MB of changed and new files. Open its row to see why, and to create the branch, unlock it, or go there in Terminal or Finder. One with a sleeping agent can go, and waking the agent brings it back first. Corral asks git again right before each move, and never deletes a commit or a branch.
- **It can come back.** Until you empty the Trash, Undo, or Put Back in Finder, brings a worktree back where it was, on its branch when that's still free. After that, Restore checks it out again and puts its files back.
- **Want to just look first?** Turn on **Settings → Read-only**, and Corral can't stop or move anything.
- **Checked updates.** Once a day Corral asks GitHub whether a new version is out. It needs no account and you can turn it off. Corral makes no other network request; in a partial clone, git may fetch files it's missing when you restore a worktree. Every install and update is checked against its published SHA-256 fingerprint, and your current version stays in place until the new one is ready.
- **Easy to remove.** **Settings → Uninstall Corral** moves it to the Trash and removes its settings, data, `corral` command and login item. Its copies of deleted worktrees stay, and it says where. Worktrees still in the Trash keep their git entries, locked, with a note saying how to bring them back.
- **Nothing hidden.** All the code is here, and [docs/DEVELOPING.md](docs/DEVELOPING.md) shows how to build Corral yourself.

Found a problem or have an idea? **⋯ → Send Feedback…** opens a [GitHub issue](https://github.com/khoinguyenpham04/corral/issues) with your versions filled in.

## Building and contributing

See [docs/DEVELOPING.md](docs/DEVELOPING.md).

## License

MIT. See [LICENSE](LICENSE).
