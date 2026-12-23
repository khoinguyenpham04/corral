@testable import CorralCore
import Foundation
import Testing

struct WorktreeTitlesTests {
    /// A transcript line of the given kind, the way Claude Code writes them.
    static func line(_ type: String, _ key: String, _ value: String) -> String {
        #"{"type":"\#(type)","\#(key)":"\#(value)","sessionId":"0c453dcb"}"#
    }

    static let filler = #"{"type":"assistant","message":{"content":"\#(String(repeating: "x", count: 900))"}}"#

    let sandbox: Sandbox
    let titles: WorktreeTitles
    let worktree = "/Users/me/meadow/.claude/worktrees/iframe-block"

    init() throws {
        sandbox = try Sandbox()
        titles = WorktreeTitles(home: sandbox.root + "/home")
    }

    func transcript(_ name: String, _ lines: [String], modified: Date = Date()) throws {
        let path = "home/.claude/projects/\(WorktreeTitles.slug(worktree))/\(name).jsonl"
        try sandbox.file(path, lines.joined(separator: "\n") + "\n")
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: sandbox.root + "/" + path)
    }

    @Test func slugTurnsEverythingButLettersAndDigitsIntoDashes() {
        #expect(WorktreeTitles.slug(worktree) == "-Users-me-meadow--claude-worktrees-iframe-block")
        #expect(WorktreeTitles.slug("/Users/me/my_app 2") == "-Users-me-my-app-2")
    }

    @Test func aTitleSomeoneSetWins() throws {
        try transcript("a", [
            Self.line("summary", "summary", "Old summary"),
            Self.line("agent-name", "agentName", "Agent name"),
            Self.line("custom-title", "customTitle", "First title"),
            Self.filler,
            Self.line("custom-title", "customTitle", "Renamed"),
            Self.line("agent-name", "agentName", "Later agent name"),
        ])
        #expect(titles.title(for: worktree) == "Renamed")
    }

    @Test func fallsBackToTheAgentNameThenTheSummary() throws {
        try transcript("a", [Self.line("summary", "summary", "Fix the iframe block"), Self.filler])
        #expect(titles.title(for: worktree) == "Fix the iframe block")
        try transcript("a", [Self.line("summary", "summary", "Fix the iframe block"), Self.line("agent-name", "agentName", "Iframe block")])
        #expect(titles.title(for: worktree) == "Iframe block")
    }

    @Test func noFolderOrNoTitleMeansNil() throws {
        #expect(titles.title(for: worktree) == nil)
        try transcript("a", [Self.filler, Self.filler])
        #expect(titles.title(for: worktree) == nil)
    }

    @Test func theNewestTranscriptWithATitleNamesIt() throws {
        let now = Date()
        try transcript("old", [Self.line("custom-title", "customTitle", "Older session")], modified: now.addingTimeInterval(-600))
        try transcript("new", [Self.line("custom-title", "customTitle", "Newer session")], modified: now.addingTimeInterval(-60))
        #expect(titles.title(for: worktree) == "Newer session")
        // A quick session since, with no title, doesn't blank the name.
        try transcript("newest", [Self.filler], modified: now)
        #expect(titles.title(for: worktree) == "Newer session")
    }

    /// A side chat starts with a copy of its session's history, so its first line carries the
    /// other session's id. It doesn't rename the worktree while that session is there.
    @Test func aSideChatDoesntRenameItsSession() throws {
        let now = Date()
        let history = #"{"type":"queue-operation","sessionId":"main"}"#
        try transcript("main", [history, Self.line("custom-title", "customTitle", "Read-only mode")], modified: now.addingTimeInterval(-5))
        try transcript("side", [history, Self.line("custom-title", "customTitle", "btw: why so big?")], modified: now)
        #expect(titles.title(for: worktree) == "Read-only mode")
        // Branched off a session somewhere else: it's this folder's own work.
        try FileManager.default.removeItem(atPath: sandbox.root + "/home/.claude/projects/\(WorktreeTitles.slug(worktree))/main.jsonl")
        #expect(titles.title(for: worktree) == "btw: why so big?")
    }

    /// Only the two ends of a long transcript are read: the latest title is near the end, and a
    /// set title can be found at the start when the end only has a summary.
    @Test func readsBothEndsOfALongTranscript() throws {
        let middle = Array(repeating: Self.filler, count: 300)
        try transcript("a", [Self.line("custom-title", "customTitle", "From the start")] + middle + [Self.line("summary", "summary", "From the end")])
        #expect(titles.title(for: worktree) == "From the start")
        try transcript("a", [Self.line("agent-name", "agentName", "Stale name")] + middle + [Self.line("custom-title", "customTitle", "Latest name")] + middle.prefix(10))
        #expect(titles.title(for: worktree) == "Latest name")
        // A title only in the middle isn't looked for.
        try transcript("a", middle + [Self.line("custom-title", "customTitle", "In the middle")] + middle)
        #expect(titles.title(for: worktree) == nil)
    }

    @Test func remembersATranscriptUntilItChanges() throws {
        let modified = Date(timeIntervalSince1970: 1_800_000_000)
        try transcript("a", [Self.line("custom-title", "customTitle", "First")], modified: modified)
        #expect(titles.title(for: worktree) == "First")
        // Same modification time: not read again.
        try transcript("a", [Self.line("custom-title", "customTitle", "Second")], modified: modified)
        #expect(titles.title(for: worktree) == "First")
        try transcript("a", [Self.line("custom-title", "customTitle", "Second")], modified: modified.addingTimeInterval(1))
        #expect(titles.title(for: worktree) == "Second")
    }

    static func at(_ folder: String) -> String { #"{"type":"user","cwd":"\#(folder)","message":{"content":"in \"cwd\":\"/not/this\""}}"# }

    /// A path used again: the session that worked in the worktree there before isn't this one's.
    @Test func aSessionFromBeforeTheWorktreeIsNotIts() throws {
        let main = try sandbox.repo("meadow", worktrees: [("meadow/wt/iframe-block", "noah/iframe-block")])
        let worktree = try #require(WorktreeCatalog.worktrees(in: [main + "/" + Sandbox.dotGit], dotGit: Sandbox.dotGit).first)
        let made = try #require(WorktreeTitles.made(worktree.adminDir))
        #expect(abs(made.timeIntervalSinceNow) < 60)
        func write(_ name: String, _ title: String, _ modified: Date) throws {
            let path = "home/.claude/projects/\(WorktreeTitles.slug(worktree.path))/\(name).jsonl"
            try sandbox.file(path, Self.line("custom-title", "customTitle", title) + "\n")
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: sandbox.root + "/" + path)
        }
        try write("old", "Ninety days ago", made.addingTimeInterval(-90 * 86_400))
        #expect(titles.title(for: worktree) == nil)
        #expect(titles.title(for: worktree.path) == "Ninety days ago")
        try write("new", "This one", made.addingTimeInterval(5))
        #expect(titles.title(for: worktree) == "This one")
    }

    /// "app-v1.2" and "app-v1-2" keep their transcripts in the same folder. What a transcript
    /// says about where it ran tells them apart.
    @Test func foldersWithTheSameSlugAreToldApart() throws {
        let dotted = "/Users/me/app-v1.2", dashed = "/Users/me/app-v1-2"
        let folder = "home/.claude/projects/\(WorktreeTitles.slug(dotted))"
        #expect(WorktreeTitles.slug(dashed) == WorktreeTitles.slug(dotted))
        try sandbox.file(folder + "/a.jsonl", [Self.at(dotted + "/src"), Self.line("custom-title", "customTitle", "Dotted")].joined(separator: "\n") + "\n")
        #expect(titles.title(for: dotted) == "Dotted")
        #expect(titles.title(for: dashed) == nil)
        try sandbox.file(folder + "/b.jsonl", [Self.at(dashed), Self.line("custom-title", "customTitle", "Dashed")].joined(separator: "\n") + "\n")
        #expect(titles.title(for: dotted) == "Dotted" && titles.title(for: dashed) == "Dashed")
        // Started somewhere else and moved into it: still its own.
        try sandbox.file(folder + "/a.jsonl", [Self.at("/Users/me/app"), Self.at(dotted), Self.line("custom-title", "customTitle", "Moved in")].joined(separator: "\n") + "\n")
        #expect(titles.title(for: dotted) == "Moved in")
        // Not said near either end of a long one, except where the other folder is.
        let middle = Array(repeating: Self.filler, count: 300)
        try sandbox.file(folder + "/a.jsonl", (middle + [Self.at(dotted + "/src"), Self.line("custom-title", "customTitle", "Long")]).joined(separator: "\n") + "\n")
        try FileManager.default.removeItem(atPath: sandbox.root + "/" + folder + "/b.jsonl")
        #expect(titles.title(for: dotted) == "Long" && titles.title(for: dashed) == nil)
    }

    @Test func discoverNamesEachWorktree() throws {
        let main = try sandbox.repo("meadow", worktrees: [("meadow/.claude/worktrees/iframe-block", "noah/iframe-block"), ("meadow/.claude/worktrees/plain", "noah/plain")])
        let named = sandbox.root + "/meadow/.claude/worktrees/iframe-block"
        try sandbox.file("home/.claude/projects/\(WorktreeTitles.slug(named))/a.jsonl", Self.line("custom-title", "customTitle", "Iframe block") + "\n")
        let store = WorktreeStore(url: URL(fileURLWithPath: sandbox.root + "/Corral/worktrees.json"))
        let monitor = WorktreeMonitor(store: store, home: sandbox.root + "/home", dotGit: Sandbox.dotGit)
        let checkout = Checkout(path: main, name: "meadow", repoName: "meadow", repoPath: main, kind: .main)
        let found = Dictionary(uniqueKeysWithValues: monitor.discover([checkout]).map { (Paths.name($0.path), $0.title) })
        #expect(found["iframe-block"] == "Iframe block")
        #expect(found["plain"] == .some(nil))
    }
}
