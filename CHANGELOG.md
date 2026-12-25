# Changelog

## Unreleased

- **Other apps no longer shows a total that can be larger than your Mac's memory.** Each app's number includes what macOS compressed or moved to disk, so 16 GB Macs could see 20 GB. Open it to see how much memory your Mac is really using and how much it has moved to disk. `corral` shows the same.

## 0.5.2

- **Corral has moved to [github.com/noah-pham/corral](https://github.com/noah-pham/corral).** Updates, feedback and the Terminal install now go there directly. Older copies find this version through the old address, so update soon.
- **Corral has a website:** [corral.noahpham.me](https://corral.noahpham.me).

## 0.5.1

- **Clicking the menu bar icon again closes the panel.** Letting go of the mouse used to open it right back up.
- **Worktrees that can't be moved say what to do.** Click one to see why it stays, with buttons for it: create a branch for commits that have none, unlock it, or open it in Terminal or Finder.
- **Agents sleep instead of hibernating.** It's the same thing with a plainer name: a sleeping agent uses no memory, and Wake carries on where it left off. In a terminal it's `corral sleep`; `corral hibernate` still works.
- **A sleeping agent no longer keeps its worktree from the Trash.** Such a worktree is Unfinished, so nothing moves until you select it. Wake the agent later, and Corral brings the worktree back first.
- **Settings opens in the middle of the screen you're on,** in front of everything else, under a sky of its own.

## 0.5.0

A simpler panel under a sky of its own, and a way to move many worktrees to the Trash at once: see what's in them first, and get any of them back.

- **A simpler panel.** Every row is a name, where it belongs and how much it uses, and everything lines up. Explanations moved into tooltips. The memory bar and most counts are gone. Orange is what you can do, red is what can't be undone or was left running, yellow is what needs you, and blue is what can sleep.
- **A sky over the list,** where the lines used to be. The sun sets over Memory and turns red when memory is short. It's night over Disk, and the sun comes up as worktrees move to the Trash. Night falls when you hibernate agents.
- **A star marks agents that are working,** in a worktree's row and beside the agent inside it.
- **The number at the top is what your worktrees use,** in the panel, the menu bar and `corral`. It used to include shared services, which have a line of their own.
- **Logos.** Apps and agents show their own icon.
- **Finished, Unfinished and Can't be moved.** The Disk tab sorts idle worktrees by whether they're finished. Finished ones have every commit in the main branch, squash and rebase merges included, nothing uncommitted but files tools leave behind, and no edits for a day. Unfinished ones say why, and start unselected. The rest hold something Corral won't move.
- **See what's in them first.** Review opens a page that lists every worktree you picked, with its size, the files Corral saves first, and the commits that stay on its branch. Corral looks at each one again while you read, and says why when one has to stay. One that gets new work before its turn comes stays too.
- **Your work is copied before a worktree moves.** Changed and new files, what's staged, and ignored files up to 5 MB, like `.env`, go to a folder of Corral's own, outside the repository. They used to go to the Trash with the worktree. If something can't be copied, the worktree stays.
- **Recently deleted.** Put a worktree back from the Trash, or make it again from its copy after the Trash is emptied: branch, files and staged changes. `corral saved` and `corral restore` do the same.
- **Made for a lot of worktrees.** Search, sort, and select a section at a time. Your choices are remembered, until there's new work in a worktree you'd selected.
- **Named by their session.** Rows show the title of the Claude Code session that worked in the worktree instead of a generated folder name.
- **Always current.** Corral hears changes in idle worktrees, commits and new worktrees included, and checks that it's still hearing them. A worktree that has just changed is never Finished until Corral has looked at it again.
- **An agent that needs you isn't idle.** Hibernating idle agents, from the panel or with `corral hibernate`, leaves the ones waiting for your answer alone.
- **Stop Everything asks on the row** instead of in a dialog, and opens it so you can see what would stop.
- **Settings fit in one window,** with one label for each.
- Sizes on disk are counted the way Finder counts them. Memory still matches Activity Monitor.
- `corral disk` sorts the same way and asks git each time.
- Uninstalling keeps the copies of your worktrees and says where they are.
- Fixed: running many git commands at once could hang waiting for a thread to read their output.

## 0.4.0

A redrawn panel, with ports. And Corral is now free and open source.

- **Open source, on GitHub,** under the MIT license. Updates and the Terminal install come from GitHub releases and need no sign-in. Corral has a new app identifier, so its settings start over once; hibernated sessions and the activity log carry over.
- **Ports.** Every dev server shows the port it listens on, read from macOS the way `lsof` finds it rather than guessed from its command line. Click one to open it in your browser. Anything else in a worktree that listens on a port of its own counts as a server.
- **One bar, a piece per worktree.** The bar still splits memory by kind, and inside each colour every worktree has its own piece. Hover a row and its pieces light up; hover a piece to see whose it is. Each row has the same split as a rail beside its name, and one line saying what runs in it.
- **What's inside, fenced in.** Click a row and its servers, builds and agents open under it, along a dashed line like the ring around Corral's icon, with their buttons on hover.
- **Memory and Disk**, one switch apart at the top: Disk lists idle worktrees. ⌘1 and ⌘2 switch too. The switch takes the pressure pill's place; when macOS says memory is tight, the panel says so beside the figure.
- **The footer frees memory.** Stop the leaked servers, in two clicks, and hibernate idle agents, each saying how much it frees. What just happened shows in the footer, with Undo. Right-click Stop, or a leaked worktree, to keep a server running.
- **Moving idle worktrees to the Trash takes two clicks in the footer** instead of a dialog. Undo still puts them back.
- Shared services, hibernated sessions, other apps and Activity take a line each under the worktrees.
- **Smoother.** Rows, tabs, new samples and the panel's height move on one spring, numbers roll to their new values, and Reduce Motion turns it all into short fades.
- Opening a port, Finder or Terminal from the panel closes it.
- **Open in Terminal uses the terminal you last used**, as does Wake when it opens a new window, instead of iTerm whenever it's installed.

## 0.3.1

Quicker to measure.

- **Idle worktrees are measured with about a third of the work**, still at low priority. pnpm's and bun's packages are nearly all of a worktree's files and, cloned from their store, free almost nothing, so Corral walks a sample of them and leaves the rest out when they're shared. Packages that build files of their own when installed, like electron or native addons, and packages that were copied are still measured in full. Totals change by about 1%, on the low side.
- git's checks run at low priority too, instead of at normal priority, and take a third of the time: Corral hears the moment each one finishes instead of checking every 50 ms.

## 0.3.0

Disk space, by idle worktree.

- **Idle worktrees.** A new row lists every linked worktree with nothing running in it, biggest first, by the space removing it frees once the Trash is emptied. Packages that pnpm and bun share from their store barely count, so the numbers are often a quarter of what Finder shows, and if anything on the low side. Corral finds worktrees through their repositories and in Codex's, T3 Code's, Conductor's and Cursor's folders, and measures them in the background at low priority, never in Low Power Mode.
- **Move to Trash, without losing committed work.** A worktree can go only when git says everything in it is committed and nothing is running in it. Commits on no branch (even ones only HEAD's log remembers), a hibernated session, a lock, a rebase in progress or another checkout inside keep it where it is, and its row says why. Corral asks git again right before moving anything and never deletes a branch. Files git ignores, like `.env`, go with the folder. While it's in the Trash, git's record of the worktree is kept and locked, and its branch is free to check out elsewhere; Undo, or Put Back in Finder, brings it back where it was, on its branch when that's still free. Moving several at once asks first.
- **Disk almost full?** The panel says so when free space runs low and idle worktrees could help.
- `corral disk` lists idle worktrees and what each would free.
- Read-only mode covers worktrees too: nothing moves.

## 0.2.4

- **Install in the panel finishes the job.** In 0.2.3 and earlier, it put the new version in place but left the old one running, stuck on "Installing…". Updating from those versions, quit Corral once Install has run (right-click its icon → Quit Corral) and open it again. From 0.2.4 on, Corral restarts itself.

## 0.2.3

Smoother and sturdier.

- **Smoother panel.** Rows open and close on the same spring as the panel around them, and their details fade out before the rows below move up. Rows near the bottom scroll into view, toasts rise into place, and the panel fades when it closes.
- **Hibernate checks again right before stopping.** An agent that started working in the last few seconds is left running. Rows say "Hibernating…" or "Stopping…" until they're done, so a second click can't act twice.
- **Stop Everything Here** sums up in one toast and keeps its Undo. Servers stop side by side, so one that's slow to quit doesn't hold up the rest.
- **More Undo.** Removing a hibernated session from the list can be undone, ⌘Z undoes the last action, and a partial hibernate keeps Undo for the agents that stopped.
- **Wake keeps a session in the list if it couldn't resume it**, so you can try again. Waking into kitty or WezTerm works when they're already open.
- **Updates.** Check for Updates says it's checking straight away, and shows an update you put off with Later. If an update fails after Corral quits, the old version reopens.
- Fixes: auto-hibernate stops retrying an agent that won't stop; the activity log no longer rewrites itself on every entry once full.

## 0.2.2

Easier to trust.

- **Checked installs and updates.** Each release publishes its SHA-256 fingerprint. The Terminal install and Corral's own updates refuse a download that doesn't match, check the app's signature and version, and keep your current Corral until the new one is in place.
- **Uninstall** in Settings moves Corral to the Trash and removes its settings, data, `corral` command and login item.
- **Send Feedback…** in the ⋯ menu and the menu bar menu opens an issue with your versions filled in.
- When an update can't install, the panel says why.
- The installer window shows its background, with light labels and the first-open note in view.

## 0.2.1

An easier install.

- **Install from Terminal, with no warning.** One command installs Corral. macOS doesn't stop it on first open, because no browser downloaded it.
- **Updates install themselves.** When a new version is out, click **Install** in the panel (or run `corral update`): Corral downloads it, replaces itself and reopens.
- **A proper installer window.** The disk image opens to Corral, an arrow and Applications, with a note for macOS's first-open check.

## 0.2.0

Safer and clearer to use.

- **Stop takes two clicks.** The first turns ✕ into a coral Stop; the second stops. Hibernate stays one click, with Undo.
- **Leaked servers card.** Dev servers that outlived their terminal or agent are listed at the top, with Stop all and Keep. Click the card to see each one.
- **Corral leaves alone what other tools own:** container VMs and sessions an app manages, such as Codex Desktop. Their rows say how to stop them, for example `colima stop`.
- **Agents in the middle of a task are never hibernated**, from the panel or the CLI (`--force` overrides in the CLI).
- **Activity log.** Every stop, hibernate and wake, with the processes involved: **Activity** in the panel, or `corral log`.
- **Read-only mode** in Settings → Safety, which IT can also turn on with a configuration profile.
- **Hibernate saves the way back before it stops anything**, so a crash part way through never loses a session.
- **A proper download.** Releases are a `.dmg`: open it and drag Corral onto Applications.
- **Update notices.** Once a day Corral checks whether a newer version is out, and says so in the panel. **Check for Updates** is in the ⋯ menu.
- **Set up from the welcome card:** one click each for opening at login and adding the `corral` command.
- A welcome card on first open. Toasts name what changed, and results arrive as notifications when the panel is closed. The menu bar menu lists the agents Hibernate will stop.
- Fixes: background daemons such as git-ai's aren't flagged as leaked; renamed app helpers (Raycast's backend) count as their app; the Colima VM is one row.

## 0.1.0

First release: memory by worktree, agent titles and idle times, Hibernate and Wake, pressure alerts, auto-hibernate, the `corral` CLI and the ⌃⌥⌘M shortcut.
