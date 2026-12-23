# What happens when you delete a worktree

Corral moves worktrees to the Trash. It never deletes a commit or a branch.

## What gets saved

Before a worktree moves, Corral copies everything in it that git doesn't have:

- changed and new files, including what you've staged
- ignored files that nothing would make again, like `.env` or a local database, up to 5 MB each

It looks again after the move and adds anything written in the meantime. If a file can't be copied, or there's new work in the worktree since you looked, the worktree stays where it is.

The copies are ordinary files in `~/Library/Application Support/Corral/Saved`. Each one stays until its worktree is back or you delete it, so they take up a little disk space.

## What doesn't get saved

These go to the Trash with the worktree, and they're gone once you empty it:

- ignored files over 5 MB. Corral lists them before you confirm
- folders your tools can rebuild, like `node_modules`
- the worktree's own git settings and its sparse checkout

## Getting one back

Until you empty the Trash, use **Undo** in Corral or **Put Back** in Finder. The worktree returns to where it was, on its branch if nothing else has that branch checked out.

After that, use **Restore** under **Recently deleted**. Corral checks the worktree out again and puts your files back. In a partial clone, git may need to download files for this.

If the worktree had a sleeping agent, waking the agent brings the worktree back first.

## When a worktree is finished

A finished worktree has every commit in the main branch, including through a squash merge. Nothing in it is uncommitted, apart from files that tools leave behind, and nobody has edited it for a day. Finished worktrees start out selected. Unfinished ones don't.

## Why some can't be moved

A worktree stays put when it has:

- something running in it
- commits that aren't on any branch
- a git lock
- a merge or rebase in progress
- submodules with history or files of their own
- another checkout inside it
- more than 100 MB of changed and new files

Open its row to see which one it is. Depending on the reason, you can create a branch, unlock it, or open it in Terminal or Finder.

## Why the sizes look small

Corral shows the space you'd actually get back. Packages that pnpm and bun share between projects barely count, so the number is often about a quarter of what Finder shows. If it's off, it's usually too low.

## If you uninstall Corral

Your saved copies stay, and Corral tells you where they are. Worktrees still in the Trash keep their git entries, locked, with a note that says how to bring them back.
