import CorralCore
import Foundation

/// A believable machine for previews, screenshots and `Corral --demo`: a web app monorepo with
/// worktrees from Claude, Codex and a terminal, leaked dev servers and a container VM.
public enum PreviewData {
    static let home = NSHomeDirectory()
    static let mb: UInt64 = 1 << 20
    static let gb: UInt64 = 1 << 30

    public static func snapshot(now: Date = Date()) -> Snapshot {
        var pid: Int32 = 4000
        func group(
            _ bucket: Bucket, _ title: String, _ memory: UInt64, detail: String? = nil, agent: Agent? = nil,
            orphaned: Bool = false, age: TimeInterval = 3600, cwd: String = "\(home)/Developer/meadow", ports: [Int]? = nil
        ) -> ProcessGroup {
            pid += 17
            let proc = Proc(pid: pid, ppid: 1, pgid: pid, name: "node", command: title, memory: memory, startedAt: now.addingTimeInterval(-age))
            return ProcessGroup(
                id: "g:\(pid)", bucket: bucket, title: title, detail: detail, memory: memory, processes: [proc], rootPID: pid,
                cwd: cwd, agent: agent, isOrphaned: orphaned, startedAt: now.addingTimeInterval(-age),
                ports: ports ?? ProcessGroup.port(in: title).map { [$0] } ?? []
            )
        }
        let desktop = AgentHost(kind: .app, name: "Claude Desktop", bundleID: "com.anthropic.claudefordesktop")
        let iterm = AgentHost(kind: .terminal, name: "iTerm", bundleID: "com.googlecode.iterm2")
        let codexApp = AgentHost(kind: .app, name: "Codex Desktop", bundleID: "com.openai.codex")
        func agent(_ harness: Harness, _ title: String, _ host: AgentHost, idle: TimeInterval?, hibernate: Bool = true) -> Agent {
            Agent(
                harness: harness, host: host, sessionID: UUID().uuidString.lowercased(), title: title,
                state: idle == nil ? .working : .idle, lastActive: now.addingTimeInterval(-(idle ?? 0)),
                resume: .command(argv: ["claude", "--resume", "x"], cwd: home), canHibernate: hibernate
            )
        }

        let meadow = Checkout(
            path: "\(home)/Developer/meadow", name: "meadow", repoName: "meadow", repoPath: "\(home)/Developer/meadow",
            kind: .main, branch: "main",
            groups: [
                group(.shared, "Postgres", 820 * mb, detail: "postgres, 9 workers", ports: [5432]),
                group(.shared, "Redis", 96 * mb, detail: "redis-server", ports: [6379]),
                group(.agents, "Plugin settings page", 520 * mb, agent: agent(.claude, "Plugin settings page", desktop, idle: nil)),
                group(.agents, "Review PR 424: search filters", 610 * mb, agent: agent(.codex, "Review PR 424: search filters", codexApp, idle: 1400, hibernate: false)),
                group(.agents, "Onboarding email copy", 195 * mb, agent: agent(.claude, "Onboarding email copy", desktop, idle: 7400)),
                group(.agents, "Audit empty project states", 380 * mb, agent: agent(.opencode, "Audit empty project states", iterm, idle: 120_000)),
                group(.stacks, "vite dev :5173", 1740 * mb, detail: "node, esbuild", age: 10_800),
            ],
            lastEdited: now.addingTimeInterval(-420)
        )
        let tableColor = Checkout(
            path: "\(home)/Developer/meadow/.claude/worktrees/table-color-ui-design-99dc44", name: "table-color-ui-design",
            repoName: "meadow", repoPath: meadow.path, kind: .worktree, branch: "noah/table-color-ui-design", manager: "Claude",
            groups: [
                group(.agents, "Table color UI/UX design", 240 * mb, agent: agent(.claude, "Table color UI/UX design", desktop, idle: 1560)),
                group(.stacks, "vite dev :5174", 2610 * mb, detail: "pnpm, node", age: 25_200),
            ],
            lastEdited: now.addingTimeInterval(-25_000)
        )
        let visualEdits = Checkout(
            path: "\(home)/Developer/meadow-visual-edits", name: "visual-edits", repoName: "meadow", repoPath: meadow.path,
            kind: .worktree, branch: "noah/visual-edits",
            groups: [
                group(.agents, "Visual edits colour picker", 710 * mb, agent: agent(.claude, "Visual edits colour picker", iterm, idle: 118_000)),
                group(.build, "tsc --watch", 930 * mb),
                group(.build, "vitest watch", 420 * mb),
            ],
            lastEdited: now.addingTimeInterval(-130)
        )
        let publish = Checkout(
            path: "\(home)/Developer/studio-publish", name: "publish-dialog", repoName: "studio", repoPath: "\(home)/Developer/studio",
            kind: .worktree, branch: "publish-dialog", manager: "Codex",
            groups: [
                group(.agents, "Fix flaky publish test", 540 * mb, agent: agent(.codex, "Fix flaky publish test", iterm, idle: 11_000)),
                group(.stacks, "next dev :3000", 1180 * mb, detail: "node, next-server", age: 18_000),
            ],
            lastEdited: now.addingTimeInterval(-1440)
        )
        let postHaste = Checkout(
            path: "\(home)/Developer/misc/post-haste", name: "post-haste", repoName: "post-haste", repoPath: "\(home)/Developer/misc/post-haste",
            kind: .main, branch: "main",
            groups: [group(.leaked, "astro dev :4323", 2380 * mb, detail: "node, esbuild", orphaned: true, age: 950_000)]
        )
        let iframe = Checkout(
            path: "\(home)/Developer/meadow/.claude/worktrees/iframe-block", name: "iframe-block", repoName: "meadow", repoPath: meadow.path,
            kind: .worktree, branch: "noah/iframe-block", manager: "Claude",
            groups: [group(.leaked, "vite dev :5175", 1690 * mb, orphaned: true, age: 1_300_000)], isMissing: true
        )
        let corral = Checkout(
            path: "\(home)/Developer/utils/corral", name: "corral", repoName: "corral", repoPath: "\(home)/Developer/utils/corral", kind: .main,
            branch: "main", groups: [group(.agents, "Corral menu bar app", 210 * mb, agent: agent(.claude, "Corral menu bar app", desktop, idle: nil))],
            lastEdited: now.addingTimeInterval(-40)
        )
        let compassionate = Checkout(
            path: "\(home)/Developer/meadow/.claude/worktrees/compassionate-mclaren", name: "compassionate-mclaren", repoName: "meadow",
            repoPath: meadow.path, kind: .worktree,
            groups: [group(.agents, "Fix drafts leaking into search", 230 * mb, agent: agent(.claude, "Fix drafts leaking into search", desktop, idle: 4400))],
            lastEdited: now.addingTimeInterval(-5200)
        )
        let realtime = Checkout(
            path: "\(home)/.t3/worktrees/meadow/t3code-fab1a30d", name: "realtime-collaborative-editing", repoName: "meadow", repoPath: meadow.path,
            kind: .worktree, branch: "t3code/realtime-collaborative-editing", manager: "T3 Code",
            groups: [group(.leaked, "http.server :4471", 12 * mb, orphaned: true, age: 72_000)]
        )

        return Snapshot(
            takenAt: now,
            checkouts: [meadow, tableColor, postHaste, visualEdits, publish, iframe, compassionate, corral, realtime].sorted { $0.memory > $1.memory },
            shared: [
                group(.shared, "Linux VM (Colima)", 6300 * mb, age: 1_200_000, cwd: "/"),
                group(.shared, "Ollama", 48 * mb, cwd: "/"),
                group(.shared, "Watchman", 16 * mb, cwd: "/"),
            ],
            elsewhere: [
                AppUsage(name: "Google Chrome", bundleID: "com.google.Chrome", memory: 9200 * mb, processCount: 38),
                AppUsage(name: "Claude", bundleID: "com.anthropic.claudefordesktop", memory: 2700 * mb, processCount: 13),
                AppUsage(name: "macOS", memory: 2500 * mb, processCount: 273),
                AppUsage(name: "ChatGPT", bundleID: "com.openai.codex", memory: 2000 * mb, processCount: 19),
                AppUsage(name: "Safari", bundleID: "com.apple.Safari", memory: 1400 * mb, processCount: 6),
                AppUsage(name: "Mail", bundleID: "com.apple.mail", memory: 1100 * mb, processCount: 5),
                AppUsage(name: "Zoom", bundleID: "us.zoom.xos", memory: 690 * mb, processCount: 4),
            ],
            system: SystemMemory(physical: 48 * gb, used: 41 * gb, swapUsed: 6 * gb, swapTotal: 8 * gb, pressure: .normal)
        )
    }

    public static func hibernated(now: Date = Date()) -> [HibernationRecord] {
        [
            HibernationRecord(
                harness: .claude, host: AgentHost(kind: .terminal, name: "iTerm"), sessionID: "b78d0274", title: "Speed up preview reloads",
                cwd: "\(home)/Developer/meadow", checkout: "meadow",
                resume: .command(argv: ["claude", "--resume", "b78d0274"], cwd: "\(home)/Developer/meadow"),
                tty: "ttys008", memory: 820 * mb, hibernatedAt: now.addingTimeInterval(-7300)
            ),
            HibernationRecord(
                harness: .claude, host: AgentHost(kind: .app, name: "Claude Desktop", bundleID: "com.anthropic.claudefordesktop"), sessionID: "54a5abbb",
                title: "Plan mode copy pass", cwd: "\(home)/Developer/meadow", checkout: "meadow",
                resume: .url("claude://code/continue?session=local_54a5abbb"), tty: nil, memory: 690 * mb, hibernatedAt: now.addingTimeInterval(-26_000)
            ),
        ]
    }

    public static func activity(now: Date = Date()) -> [ActivityEntry] {
        [
            ActivityEntry(date: now.addingTimeInterval(-600), action: .stopped, source: .panel, title: "astro dev :4323", checkout: "post-haste", memory: 2380 * mb),
            ActivityEntry(date: now.addingTimeInterval(-7300), action: .hibernated, source: .panel, title: "Speed up preview reloads", checkout: "meadow", memory: 820 * mb),
            ActivityEntry(date: now.addingTimeInterval(-26_000), action: .hibernated, source: .auto, title: "Plan mode copy pass", checkout: "meadow", memory: 690 * mb),
            ActivityEntry(date: now.addingTimeInterval(-200_000), action: .woke, source: .cli, title: "Fix flaky publish test", checkout: "publish-dialog", memory: 540 * mb),
        ]
    }

    /// Idle worktrees from Claude, Codex, T3 Code and a terminal in three repositories: some
    /// merged and quiet, some with work main doesn't have or edited today, and a few Corral
    /// keeps. Titles are long, short and in more than one script, as people's are.
    public static func disk(now: Date = Date()) -> DiskReport {
        let items = [
            // Finished: merged, nothing uncommitted but what tools leave behind, and quiet.
            item("edit-reliability", "Claude", title: "Make edits survive a reload", 1.7, of: 5.0, edited: 21, now: now),
            item("admin-dropdown-transition", "Claude", title: "Admin dropdown transition", 0.7, of: 4.4, edited: 16, changes: [".claude/launch.json"], work: 0, now: now),
            item("comments-page-header", "Codex", 0.32, of: 3.8, edited: 23, now: now),
            item("publish-preview", "Codex", repo: "studio", title: "Fix flaky publish test", 1.4, of: 3.1, edited: 4, landing: .landed(into: "origin/main"), now: now),
            item("calendar-polish", "T3 Code", repo: "studio", title: "カレンダーの週表示を直す", 0.2, of: 0.9, edited: 2, now: now),
            // Unfinished: work main doesn't have, uncommitted files, or edited today.
            item(
                "sync-blog-demos", "Claude", title: "Sync the blog’s interactive demos with the docs site and its search index", 1.6, of: 4.8, edited: 1.8,
                landing: .open(commits: 3, base: "main"), changes: ["demos/index.ts", "demos/search.ts"], now: now
            ),
            item("playground-toolbar", "Claude", 1.1, of: 4.3, edited: 7, changes: ["src/playground/Toolbar.tsx", "src/playground/toolbar.css"], now: now),
            item(
                "media-usage-reconcile", nil, 1.0, of: 3.8, edited: 3, landing: .open(commits: 12, base: "main"),
                changes: ["src/media/usage.ts", "src/media/reconcile.ts", "src/media/usage.test.ts", "migrations/0042_media_usage.sql"], now: now
            ),
            item("marketing-template", "Claude", title: "Marketing site template", 0.6, of: 3.9, edited: 0.3, now: now),
            item(
                "rss-feed", nil, repo: "post-haste", 0.45, of: 1.2, edited: 30, landing: .empty(base: "main"),
                changes: ["src/pages/rss.xml.ts", "src/lib/feed.ts", "astro.config.mjs", "package.json", "pnpm-lock.yaml", "src/content/config.ts",
                          "src/layouts/Base.astro", "README.md", "src/pages/index.astro"],
                extra: 31, now: now
            ),
            item("cache-headers", "Claude", title: "Cache headers for the media route", 0.3, of: 2.4, edited: 9, holds: [.hibernated], now: now),
            item("theme-tokens", "Codex", repo: "studio", 0.5, of: 2.9, edited: 5, landing: .noBase, now: now),
            item("image-toolbar", "Claude", 0.15, of: 0.9, edited: 0.001, landing: .landed(into: "main"), stale: true, now: now),
            // Can't be moved.
            item("search-rebase", nil, repo: "studio", 0.9, of: 2.6, edited: 1.1, landing: .open(commits: 6, base: "main"), holds: [.busy("rebase")], now: now),
            item("review-pr3582", "Codex", 0.24, of: 3.7, edited: 17, landing: nil, holds: [.unsavedCommits(7)], now: now),
            item("epic-sanderson", "Claude", title: "Trim the changelog", 0.03, of: 0.8, edited: 1.2, holds: [.inUse("zsh")], now: now),
            item("release-notes", "Claude", title: "Draft the release notes", 0.4, of: 2.2, edited: 6, holds: [.locked], now: now),
        ]
        return DiskReport(worktrees: items.sorted { ($0.usage?.freeable ?? 0) > ($1.usage?.freeable ?? 0) })
    }

    static func item(
        _ name: String, _ manager: String?, repo repoName: String = "meadow", title: String? = nil, _ freeable: Double, of allocated: Double,
        edited days: Double, landing: Landing? = .landed(into: "main"), changes: [String] = [], extra: Int = 0, work: Int? = nil,
        holds: [Hold] = [], stale: Bool = false, now: Date
    ) -> IdleWorktree {
        let repo = repoName == "post-haste" ? "\(home)/Developer/misc/post-haste" : "\(home)/Developer/\(repoName)"
        let path = switch manager {
        case "Codex": "\(home)/.codex/worktrees/\(name)/\(repoName)"
        case "T3 Code": "\(home)/.t3/worktrees/\(repoName)/t3code-\(name.prefix(4))f1a3"
        case nil: "\(repo)-\(name)"
        default: "\(repo)/.claude/worktrees/\(name)"
        }
        let worktree = LinkedWorktree(
            path: path, adminDir: "\(repo)/.git/worktrees/\(name)", repoPath: repo, repoName: repoName, name: name,
            branch: manager == "Codex" ? nil : "noah/\(name)", detached: manager == "Codex", manager: manager, title: title
        )
        let usage = DiskUsage(
            allocated: UInt64(allocated * Double(gb)), freeable: UInt64(freeable * Double(gb)), files: 138_000,
            lastEdited: now.addingTimeInterval(-days * 86_400), device: 1
        )
        let count = changes.count + extra
        let unsaved = holds.compactMap { if case let .unsavedCommits(n) = $0 { n } else { nil } }.first ?? 0
        let git = GitState(changes: count, unsavedCommits: unsaved, changedFiles: changes.isEmpty ? nil : changes, work: work ?? count, checkedAt: now)
        return IdleWorktree(
            worktree: worktree, usage: usage, git: git, landing: landing, holds: (count > 0 ? [.changes(count)] : []) + holds, isStale: stale
        )
    }

    /// `count` worktrees in `repositories` repositories, in every state there is, to see and time
    /// the list at a size nobody would make by hand.
    public static func disk(count: Int, repositories: Int = 12, now: Date = Date()) -> DiskReport {
        let titles = ["Fix login redirect", "Speed up the build", "Dark mode for charts", "Rename billing plans", nil, "Upgrade React", nil, "Retry failed uploads"]
        let items = (0..<count).map { index -> IdleWorktree in
            let landing: Landing = index % 5 == 0 ? .open(commits: index % 9 + 1, base: "main") : index % 11 == 0 ? .empty(base: "main") : .landed(into: "main")
            let changes = index % 7 == 0 ? ["src/index.ts", "src/app.ts"] : []
            return item(
                "task-\(index)", index % 3 == 0 ? nil : "Claude", repo: "repo-\(index % repositories)",
                title: titles[index % titles.count].map { "\($0) \(index)" }, Double((index * 37) % 190 + 5) / 100, of: 3,
                edited: Double((index * 13) % 60) + 1.5, landing: landing, changes: changes, holds: index % 17 == 0 ? [.inUse("node")] : [], now: now
            )
        }
        return DiskReport(worktrees: items.sorted { ($0.usage?.freeable ?? 0) > ($1.usage?.freeable ?? 0) })
    }

    /// What doing something about one of these would come to.
    public static func outcome(of fix: WorktreeFix, _ worktree: LinkedWorktree) -> WorktreeFix.Outcome {
        switch fix {
        case .branch: .branched([worktree.name])
        case .unlock: .unlocked
        case .check: .checked
        }
    }

    /// The report after that: nothing keeps the worktree any more.
    public static func fixed(_ report: DiskReport, _ item: IdleWorktree) -> DiskReport {
        var report = report
        guard let index = report.worktrees.firstIndex(where: { $0.id == item.id }) else { return report }
        report.worktrees[index].holds.removeAll(where: \.keepsIt)
        if report.worktrees[index].git?.unsavedCommits ?? 0 > 0 { report.worktrees[index].landing = .open(commits: item.git?.unsavedCommits ?? 1, base: "main") }
        report.worktrees[index].git?.unsavedCommits = 0
        return report
    }

    /// What a careful look at one of these would find.
    public static func check(_ item: IdleWorktree) -> CleanUpReview.Check {
        if item.worktree.name == "comments-page-header" { return .stays(Hold.inUse("zsh").reason) }
        var files = (item.git?.changedFiles ?? []).enumerated().map { index, path in
            SavePlan.File(path: path, kind: index % 4 == 3 ? .new : .changed, bytes: UInt64(path.count * 731))
        }
        if let changes = item.git?.changes, changes > files.count {
            files += (files.count..<changes).map { SavePlan.File(path: "src/content/posts/2025-\($0)-field-notes.mdx", kind: .new, bytes: 6200 + UInt64($0) * 40) }
        }
        var leftOut: [SavePlan.File] = []
        if item.worktree.manager == "Claude" {
            files += [
                SavePlan.File(path: ".dev.vars", kind: .ignored, bytes: 612),
                SavePlan.File(path: ".wrangler/state/v3/d1/miniflare-D1DatabaseObject/7f2a.sqlite", kind: .ignored, bytes: 3 << 20),
            ]
        }
        if item.worktree.name == "edit-reliability" {
            leftOut = [
                SavePlan.File(path: "recordings/reload-before.mov", kind: .ignored, bytes: 184 << 20),
                SavePlan.File(path: "recordings/reload-after.mov", kind: .ignored, bytes: 97 << 20),
            ]
        }
        return .ready(SavePlan(files: files, deleted: item.worktree.name == "playground-toolbar" ? ["src/playground/OldToolbar.tsx"] : [], leftOut: leftOut))
    }

    /// Worktrees cleaned up lately: two still in the Trash, three from before it was emptied.
    public static func savedCopies(now: Date = Date()) -> [SavedCopy] {
        func copy(_ name: String, title: String?, repo: String = "meadow", hours: Double, files: Int, bytes: UInt64, inTrash: Bool) -> SavedCopy {
            SavedCopy(
                name: name, title: title, repoName: repo, repoPath: "\(home)/Developer/\(repo)", path: "\(home)/Developer/\(repo)/.claude/worktrees/\(name)",
                branch: "noah/\(name)", commit: "4f0c2d9", cleanedAt: now.addingTimeInterval(-hours * 3600),
                plan: SavePlan(files: (0..<files).map { SavePlan.File(path: "src/file-\($0).ts", kind: .changed, bytes: bytes / UInt64(max(files, 1))) }),
                folder: name, isInTrash: inTrash
            )
        }
        return [
            copy("oauth-callback", title: "Handle a cancelled sign-in", hours: 2, files: 12, bytes: 840 << 10, inTrash: true),
            copy("docs-nav", title: nil, hours: 5, files: 0, bytes: 0, inTrash: true),
            copy("import-csv", title: "Import contacts from a CSV file", repo: "studio", hours: 50, files: 41, bytes: 21 << 20, inTrash: false),
            copy("gallery-lightbox", title: "Lightbox for the gallery", hours: 170, files: 3, bytes: 9 << 10, inTrash: false),
        ]
    }

    /// A shorter machine for the README's hero image.
    public static func hero(now: Date = Date()) -> Snapshot {
        let full = snapshot(now: now)
        let keep = ["meadow", "table-color-ui-design", "post-haste", "visual-edits", "publish-dialog"]
        var checkouts = full.checkouts.filter { keep.contains($0.name) }
        if let index = checkouts.firstIndex(where: { $0.name == "meadow" }) {
            // Agents and the dev server only, so the open checkout tells the story in a few rows.
            checkouts[index].groups.removeAll { $0.bucket == .shared }
        }
        var hero = full
        hero.checkouts = checkouts.sorted { $0.memory > $1.memory }
        hero.shared = Array(full.shared.prefix(2))
        return hero
    }
}
