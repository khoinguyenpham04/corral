<img src="docs/icon.png" width="88" alt="">

# Corral

Corral is a Mac menu bar app for people who run coding agents in a lot of git worktrees. It shows which worktrees are using up your memory and disk, and helps you get both back.

It's free and open source. See it in action at [corral.noahpham.me](https://corral.noahpham.me).

<img src="docs/hero.png" width="830" alt="Corral's panel open under its menu bar icon, at night, with the moon over a fence">

## Install

You need macOS 14 or later. Paste this into Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/noah-pham/corral/main/scripts/install.sh | bash
```

The script checks the download against its published fingerprint, then puts Corral in Applications. You can [read it](scripts/install.sh) first.

You can also [download the .dmg](https://github.com/noah-pham/corral/releases/latest). Corral isn't notarized by Apple, so macOS blocks that copy the first time you open it. Click **Done**, then go to **System Settings > Privacy & Security** and click **Open Anyway**. The Terminal install skips this step.

When there's a new version, you can install it from the panel.

## What it does

### See what's running

Click the menu bar icon or press **⌃⌥⌘M**. The worktree using the most memory is at the top. Open it to see its dev servers, builds and agents, and click a port to open it in your browser. If the sky in the panel turns red, your Mac is short on memory.

Dev servers often keep running after you close the terminal or agent that started them. Corral marks those as leaked, and you can stop them all from the bottom of the panel.

### Put idle agents to sleep

An agent you haven't touched since yesterday still holds on to its memory. Click ☾ to stop it and get that memory back. The session stays on disk, so when you click **Wake**, it picks up where you left off. Corral won't interrupt an agent that's working.

### Clear out old worktrees

The Disk tab lists the worktrees with nothing running in them. **Finished** ones are merged (squash merges count), have no work left to commit, and haven't been edited for a day. The rest say why they aren't finished, like "2 uncommitted files".

Pick the ones you don't need, check what's in them, and move them to the Trash together. Corral saves your uncommitted changes and files like `.env` first, and it never deletes a branch. You can bring a worktree back later, even after you've emptied the Trash. [Here's exactly what gets saved, and what doesn't](docs/DELETING.md).

## Works with

| Tool | What you can do |
| --- | --- |
| Claude Code, Codex, OpenCode, Pi, oh-my-pi | Put them to sleep, and wake them in the tab they ran in |
| Claude Desktop | Put sessions to sleep. They resume when you send your next message |
| Devin CLI, Gemini, Cursor Agent, Amp, Copilot, Goose, Aider, Crush | See them and stop them |
| Codex Desktop, VS Code, Cursor, Devin Desktop, T3 Code | See their agents. The app looks after its own sessions |
| Colima, Docker Desktop, OrbStack, Postgres, Redis and similar | See what they use, and how to stop them |

If you don't use worktrees, Corral still shows which apps use the most memory.

## Is it safe to leave running?

- Nothing it sees leaves your Mac. Once a day it asks GitHub whether there's a new version, and you can turn that off.
- Stopping something takes two clicks. Sleep and Trash both have Undo.
- It never stops container VMs, or sessions that another app looks after.
- Everything it does is listed under **Activity**.
- If you only want to look, turn on **Settings > Read-only**.

**Settings > Uninstall Corral** removes the app and its data. It keeps the copies of worktrees you've deleted, and tells you where they are.

Corral is still an early preview. If something looks wrong, please [open an issue](https://github.com/noah-pham/corral/issues).

## From the terminal

**Settings > Command line tool > Install** adds the `corral` command:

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

## Contributing

[docs/DEVELOPING.md](docs/DEVELOPING.md) explains how to build Corral and how it works. Corral is under the [MIT license](LICENSE).
