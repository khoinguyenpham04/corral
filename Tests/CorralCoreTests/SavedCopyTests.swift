@testable import CorralCore
import Darwin
import Foundation
import Testing

/// A real repository with a worktree on `feature`, a Trash, and Corral's folder, all in a sandbox.
private final class Meadow {
    let sandbox: Sandbox
    /// As git spells it: /private/var, not /var.
    let root: String
    var main: String { root + "/meadow" }
    var store: WorktreeStore { WorktreeStore(url: URL(fileURLWithPath: root + "/Corral/worktrees.json")) }
    var copies: SavedCopies { SavedCopies(folder: URL(fileURLWithPath: root + "/Corral/Saved")) }
    /// The worktree's folder; its parent holds nothing else.
    var path: String { root + "/wt/feature" }

    static let ready: Bool = {
        guard let git = Subprocess.git, let sandbox = try? Sandbox() else { return false }
        return Subprocess.run(git, ["init", "-q", sandbox.root + "/probe"], timeout: 20) != nil
    }()

    init(_ files: [String: String] = ["README.md": "read me\n"], root: String? = nil) throws {
        sandbox = try Sandbox()
        if let root { try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true) }
        let real = try #require(realpath(root ?? sandbox.root, nil))
        self.root = String(cString: real)
        free(real)
        try git("init", "-q", "-b", "main", main)
        for (path, text) in files { try write(path, text, in: main) }
        try git("-C", main, "add", "-A")
        try git("-C", main, "commit", "-q", "-m", "init")
        try git("-C", main, "worktree", "add", "-q", path, "-b", "feature")
    }

    @discardableResult
    func git(_ arguments: String...) throws -> String {
        let git = try #require(Subprocess.git)
        let identity = ["-c", "user.name=Corral", "-c", "user.email=corral@example.com"]
        return try #require(Subprocess.run(git, identity + arguments, timeout: 30), "git \(arguments.joined(separator: " "))")
    }

    @discardableResult
    func inside(_ arguments: String...) throws -> String {
        let git = try #require(Subprocess.git)
        return try #require(Subprocess.run(git, ["-C", path] + arguments, timeout: 30), "git \(arguments.joined(separator: " "))")
    }

    func write(_ file: String, _ text: String) throws { try write(file, text, in: path) }
    func write(_ file: String, _ text: String, in folder: String) throws {
        try FileManager.default.createDirectory(atPath: ((folder + "/" + file) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try text.write(toFile: folder + "/" + file, atomically: false, encoding: .utf8)
    }
    func read(_ file: String) -> String? { try? String(contentsOfFile: path + "/" + file, encoding: .utf8) }
    func remove(_ file: String) throws { try FileManager.default.removeItem(atPath: path + "/" + file) }
    func exists(_ path: String) -> Bool { Found.at(path) != .missing }

    func worktree(at path: String? = nil) throws -> LinkedWorktree {
        let path = path ?? self.path
        return try #require(WorktreeCatalog.worktrees(in: [main + "/.git"]).first { $0.path == path })
    }

    func item(at path: String? = nil) throws -> IdleWorktree { IdleWorktree(worktree: try worktree(at: path), usage: DiskUsage(), git: nil) }

    func moveToTrash(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(atPath: root + "/.Trash", withIntermediateDirectories: true)
        var name = url.lastPathComponent
        while exists(root + "/.Trash/" + name) { name += " 2" }
        try FileManager.default.moveItem(atPath: url.path, toPath: root + "/.Trash/" + name)
        return URL(fileURLWithPath: root + "/.Trash/" + name)
    }

    struct Crash: Error {}

    func clean(
        _ checked: WorktreeTrash.Checked? = nil, at path: String? = nil, changed: Bool = true, crashAfter: WorktreeTrash.Step? = nil,
        meanwhile: () throws -> Void = {}, trash: ((URL) throws -> URL)? = nil
    ) throws -> WorktreeTrash.Outcome {
        try WorktreeTrash.clean(
            checked ?? WorktreeTrash.Checked(item: item(at: path)), changed: changed, store: store, copies: copies, dotGit: ".git", entries: .git,
            trash: { url in
                Result {
                    try meanwhile()
                    return try (trash ?? moveToTrash)(url)
                }
            },
            after: { if $0 == crashAfter { throw Crash() } }
        )
    }

    func emptyTrash() throws {
        try FileManager.default.removeItem(atPath: root + "/.Trash")
        WorktreeTrash.settle(store: store)
    }

    /// The only copy there is.
    func copy() throws -> SavedCopy {
        let all = copies.list(trashed: store.trashed)
        try #require(all.count == 1)
        return all[0]
    }

    func saved() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: copies.folder.path)) ?? [] }
    func savedText(_ file: String) throws -> String? {
        try? String(contentsOfFile: copies.folder.path + "/" + copy().folder + "/files/" + file, encoding: .utf8)
    }

    /// All git has to say about what's changed, staged and marked, and which branch it's on.
    func state(at path: String? = nil) throws -> [String] {
        let git = try #require(Subprocess.git)
        return try [
            ["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all", "--no-renames"], ["ls-files", "-v", "-s", "-z"],
        ].map { try #require(Subprocess.run(git, ["-C", path ?? self.path] + $0, timeout: 30)).replacingOccurrences(of: "\0", with: "\n") }
    }

    /// Every file in the worktree but git's and what tools rebuild: contents, or where a link
    /// leads, whether it can be run, and unless `dated` is off when it was last modified.
    func files(dated: Bool = true) throws -> [String: String] {
        var found: [String: String] = [:]
        let walk = try #require(FileManager.default.enumerator(atPath: path))
        for case let file as String in walk {
            let full = path + "/" + file
            switch Found.at(full) {
            case .folder: if SavePlan.rebuiltFolders.contains(Paths.name(file)) { walk.skipDescendants() }
            case .link: found[file] = "-> " + (try FileManager.default.destinationOfSymbolicLink(atPath: full))
            case let .file(stamp):
                guard file != ".git" else { continue }
                let bytes = try Data(contentsOf: URL(fileURLWithPath: full)).base64EncodedString()
                found[file] = "\(access(full, X_OK) == 0) \(dated ? "\(stamp.seconds).\(stamp.nanoseconds) " : "")\(bytes)"
            default: continue
            }
        }
        return found
    }

    func refs() throws -> String { try git("-C", main, "for-each-ref", "--format=%(refname)") }
    func objects() throws -> String { try git("-C", main, "count-objects", "-v") }
}

@Suite(.enabled(if: Meadow.ready))
struct SavePlanTests {
    func paths(_ files: [SavePlan.File]) -> Set<String> { Set(files.map(\.path)) }

    /// Changed, new and deleted files, told apart the way git does, whatever git status hides or
    /// the ignore rules say.
    @Test func listsEveryKindOfChange() throws {
        let meadow = try Meadow([
            ".gitignore": "*.log\n.env\n", "edited.txt": "1\n", "gone.txt": "1\n", "hidden.txt": "1\n", "skipped.txt": "1\n", "untracked.txt": "1\n",
            "folder/a.txt": "1\n", "swap": "1\n", "Case.txt": "1\n", "same.txt": "1\n",
        ])
        try meadow.write("edited.txt", "2\n")
        try meadow.remove("gone.txt")
        try meadow.write("forced.log", "one\n")
        try meadow.inside("add", "-f", "forced.log")
        try meadow.write("forced.log", "two\n")
        try meadow.write("noted.log", "noted\n")
        try meadow.inside("add", "-N", "-f", "noted.log")
        try meadow.inside("update-index", "--assume-unchanged", "hidden.txt")
        try meadow.write("hidden.txt", "local\n")
        try meadow.inside("update-index", "--skip-worktree", "skipped.txt")
        try meadow.write("skipped.txt", "local\n")
        try meadow.inside("rm", "-q", "--cached", "untracked.txt")
        try FileManager.default.removeItem(atPath: meadow.path + "/folder")
        try meadow.write("folder", "a file now\n")
        try meadow.remove("swap")
        try meadow.write("swap/inner.txt", "a folder now\n")
        try meadow.inside("mv", "Case.txt", "case.txt")
        try meadow.write("new/deep/er.txt", "new\n")

        let plan = try #require(SavePlan.plan(for: meadow.worktree()))
        #expect(paths(plan.files.filter { $0.kind == .changed }) == ["edited.txt", "forced.log", "noted.log", "hidden.txt", "skipped.txt", "untracked.txt", "case.txt"])
        #expect(paths(plan.files.filter { $0.kind == .new }) == ["folder", "swap/inner.txt", "new/deep/er.txt"])
        #expect(Set(plan.deleted) == ["gone.txt", "folder/a.txt", "swap", "Case.txt"])
        #expect(plan.ignored == 0 && plan.leftOut.isEmpty)
        #expect(plan.changes == 14)
    }

    /// Ignored files nobody makes again are kept, small ones; big ones are named. Folders tools
    /// rebuild are skipped, unless git tracks files there. A database and its log stay together.
    @Test func keepsIgnoredFilesNoToolMakesAgain() throws {
        let meadow = try Meadow([
            ".gitignore": ".env*\n*.log\nstate/\ndist/\nnode_modules/*\n/build/*\n!/build/config.js\n*.sqlite*\n", "build/config.js": "tracked\n",
        ])
        let big = String(repeating: "x", count: Int(SavePlan.ignoredFileLimit) + 1)
        try meadow.write(".env.local", "SECRET=1\n")
        try meadow.write("state/db/small.sqlite", "small")
        try meadow.write("state/db/small.sqlite-wal", big)
        try meadow.write("state/db/small.sqlite-shm", "shm")
        try meadow.write("state/db/large.sqlite", big)
        try meadow.write("state/db/large.sqlite-wal", "wal")
        try meadow.write("state/.DS_Store", "finder")
        try meadow.write("state/cache/node_modules/x.js", "x")
        try meadow.write("trace.log", big)
        try meadow.write("dist/app.js", "built")
        try meadow.write("node_modules/pkg/index.js", "installed")
        try meadow.write("build/local.env", "mine")
        try meadow.write("new/debug.log", "log")
        mkfifo(meadow.path + "/state/pipe", 0o600)
        try FileManager.default.createSymbolicLink(atPath: meadow.path + "/state/link", withDestinationPath: "/nowhere")

        let plan = try #require(SavePlan.plan(for: meadow.worktree()))
        #expect(paths(plan.files) == [
            ".env.local", "state/db/small.sqlite", "state/db/small.sqlite-wal", "state/db/small.sqlite-shm", "build/local.env", "new/debug.log", "state/link",
        ])
        #expect(plan.files.allSatisfy { $0.kind == .ignored })
        #expect(paths(plan.leftOut) == ["trace.log", "state/db/large.sqlite", "state/db/large.sqlite-wal"])
        #expect(plan.changes == 0 && plan.ignored == 7)
        #expect(plan.summary == "7 files git ignores")
    }

    /// What can't be read, or is a repository of its own, can't be promised to be in a copy.
    @Test func knowsWhenItCantTell() throws {
        let meadow = try Meadow([".gitignore": "secret/\nvendor/\n"])
        try meadow.write("notes.txt", "notes")
        chmod(meadow.path + "/notes.txt", 0)
        #expect(try SavePlan.plan(for: meadow.worktree()) == nil)
        chmod(meadow.path + "/notes.txt", 0o644)
        #expect(try SavePlan.plan(for: meadow.worktree())?.files.count == 1)

        // One git ignores, and one it leaves out of its list without a word.
        for folder in ["secret", "drafts"] {
            try meadow.write(folder + "/key", "key")
            chmod(meadow.path + "/" + folder, 0)
            #expect(try SavePlan.plan(for: meadow.worktree()) == nil, "\(folder)")
            chmod(meadow.path + "/" + folder, 0o755)
        }

        // An ignored repository, then one git status lists.
        for folder in ["vendor/lib", "lib"] {
            try meadow.git("init", "-q", meadow.path + "/" + folder)
            try meadow.write(folder + "/x", "x")
            #expect(try SavePlan.plan(for: meadow.worktree()) == nil, "\(folder)")
            try FileManager.default.removeItem(atPath: meadow.path + "/" + folder)
        }
        #expect(try SavePlan.plan(for: meadow.worktree()) != nil)
    }

    /// Never through a symlink: what's behind one isn't in the worktree.
    @Test func neverFollowsSymlinks() throws {
        let meadow = try Meadow(["docs/a.md": "a\n", "docs/b.md": "b\n"])
        try meadow.sandbox.file("elsewhere/a.md", "someone else's")
        try FileManager.default.removeItem(atPath: meadow.path + "/docs")
        try FileManager.default.createSymbolicLink(atPath: meadow.path + "/docs", withDestinationPath: meadow.root + "/elsewhere")
        let plan = try #require(SavePlan.plan(for: meadow.worktree()))
        #expect(paths(plan.files) == ["docs"])
        #expect(Set(plan.deleted) == ["docs/a.md", "docs/b.md"])
    }

    /// A manifest another version of Corral wrote still reads.
    @Test func readsOtherVersionsManifests() throws {
        let text = """
        {"id":"\(UUID().uuidString)","name":"x","repoName":"r","repoPath":"/r","path":"/r/x","commit":"c","cleanedAt":1,"later":true,
         "plan":{"files":[{"path":"a","kind":"novel","bytes":1,"seconds":1,"nanoseconds":2}]},"index":{"entries":"odd"}}
        """
        let manifest = try JSONDecoder().decode(SavedCopies.Manifest.self, from: Data(text.utf8))
        #expect(manifest.copy.plan.files.first?.kind == .changed)
        #expect(manifest.copy.plan.deleted.isEmpty && manifest.index == SavedIndex())
    }
}

@Suite(.enabled(if: Meadow.ready))
struct SavedCopyTests {
    /// A worktree with a bit of everything in it.
    private func busy() throws -> Meadow {
        let meadow = try Meadow([
            ".gitignore": "*.log\n.env\n/state/\nnode_modules/\n", "edited.txt": "1\n", "staged.txt": "1\n", "both.txt": "1\n", "gone.txt": "1\n",
            "dropped.txt": "1\n", "hidden.txt": "1\n", "skipped.txt": "1\n", "untracked.txt": "1\n", "run.sh": "#!/bin/sh\n", "folder/a.txt": "1\n",
            "swap": "1\n", "Case.txt": "1\n", "same.txt": "1\n", "deep/er/file.txt": "1\n",
        ])
        try meadow.write("edited.txt", "2\n")
        try meadow.write("staged.txt", "2\n")
        try meadow.inside("add", "staged.txt")
        try meadow.write("both.txt", "staged\u{0}\u{1}\n")
        try meadow.inside("add", "both.txt")
        try meadow.write("both.txt", "on disk\n")
        try meadow.remove("gone.txt")
        try meadow.inside("rm", "-q", "dropped.txt")
        try meadow.inside("update-index", "--assume-unchanged", "hidden.txt")
        try meadow.write("hidden.txt", "local\n")
        try meadow.inside("update-index", "--skip-worktree", "skipped.txt")
        try meadow.write("skipped.txt", "local\n")
        try meadow.inside("rm", "-q", "--cached", "untracked.txt")
        chmod(meadow.path + "/run.sh", 0o755)
        try FileManager.default.removeItem(atPath: meadow.path + "/folder")
        try meadow.write("folder", "a file now\n")
        try meadow.remove("swap")
        try meadow.write("swap/inner.txt", "a folder now\n")
        try meadow.inside("mv", "Case.txt", "case.txt")
        try meadow.write("forced.log", "one\n")
        try meadow.inside("add", "-f", "forced.log")
        try meadow.write("forced.log", "two\n")
        try meadow.write("noted.log", "noted\n")
        try meadow.inside("add", "-N", "-f", "noted.log")
        // Staged, then deleted.
        try meadow.write("fleeting.txt", "only in the index\n")
        try meadow.inside("add", "fleeting.txt")
        try meadow.remove("fleeting.txt")
        for name in ["with space.txt", "two\nlines.txt", "\"quoted\" \\ back.txt", "café/naïve 日本語 🌾.txt", "-dash", ":(glob)*", "\u{301}accent/\u{301}first.txt"] {
            try meadow.write("names/" + name, name)
            try meadow.write("staged names/" + name, name)
        }
        try meadow.inside("add", "staged names")
        try meadow.write("staged names/two\nlines.txt", "edited since")
        try FileManager.default.createSymbolicLink(atPath: meadow.path + "/link", withDestinationPath: "edited.txt")
        try FileManager.default.createSymbolicLink(atPath: meadow.path + "/dangling", withDestinationPath: "/no/where")
        try meadow.write(".env", "SECRET=1\n")
        try meadow.write("state/v3/d1/db.sqlite", "database")
        try meadow.write("node_modules/pkg/index.js", "installed")
        return meadow
    }

    /// The whole way round: cleaned up, the Trash emptied, and made again on its branch, with the
    /// same files to the byte and the same things staged. Saving it wrote nothing to git.
    @Test func comesBackTheSameOnceTheTrashIsEmptied() throws {
        let meadow = try busy()
        let (state, files, refs, objects) = try (meadow.state(), meadow.files(dated: false), meadow.refs(), meadow.objects())
        let index = try Data(contentsOf: URL(fileURLWithPath: meadow.worktree().adminDir + "/index"))

        let outcome = try meadow.clean(changed: false, meanwhile: {
            // Saved by now, and the index and the repository are as they were.
            let admin = try #require(WorktreeCatalog.adminDir(ofGitFile: meadow.path + "/.git"))
            #expect(try Data(contentsOf: URL(fileURLWithPath: admin + "/index")) == index)
            #expect(try meadow.copy().plan.files.isEmpty == false)
        })
        let trashed = try #require(outcome.trashed)
        #expect(try meadow.objects() == objects)
        #expect(try meadow.refs() == refs)
        let copy = try meadow.copy()
        #expect(copy.isInTrash && copy.id == trashed.id && copy.branch == "feature")
        #expect(trashed.savedChanges == copy.plan.changes && trashed.savedIgnored == 2)
        #expect(ActivityEntry(.trashed, trashed, source: .panel).savedSummary == "saved \(copy.plan.changes) changed files and 2 others")
        // Only its owner can look inside.
        #expect(try FileManager.default.attributesOfItem(atPath: meadow.copies.folder.path + "/" + copy.folder)[.posixPermissions] as? Int == 0o700)

        // Still in the Trash, it's put back rather than made again.
        guard case let .failed(reason) = meadow.copies.restore(copy) else { Issue.record("restored from under the Trash"); return }
        #expect(reason.hasPrefix("It’s still in the Trash"))

        try meadow.emptyTrash()
        #expect(meadow.store.trashed.isEmpty)
        #expect(!WorktreeCatalog.isDirectory(trashed.adminDir))
        #expect(try meadow.copy().isInTrash == false)
        // By then git may have thrown away what was only ever staged.
        try meadow.git("-C", meadow.main, "gc", "-q", "--prune=now")
        try FileManager.default.removeItem(atPath: meadow.root + "/wt")
        // What a hook does to a new worktree was done to this one long ago.
        let hook = meadow.main + "/.git/hooks/post-checkout"
        try meadow.write(".git/hooks/post-checkout", "#!/bin/sh\necho hooked > hooked.txt\n", in: meadow.main)
        chmod(hook, 0o755)

        #expect(meadow.copies.restore(copy) == .onBranch)
        #expect(try meadow.state() == state)
        #expect(try meadow.files(dated: false) == files)
        #expect(copy.plan.files.allSatisfy { Found.at(meadow.path + "/" + $0.path).stamp?.matches($0) == true })
        #expect(!meadow.exists(meadow.path + "/node_modules"))
        #expect(try meadow.refs() == refs)
        #expect(!(try meadow.refs()).contains("corral"))
        // All of it is back, so the copy goes; and once is enough.
        #expect(meadow.saved().isEmpty)
        #expect(meadow.copies.restore(copy) == .failed("It’s back where it was already."))
        #expect(!meadow.copies.delete(copy))
        #expect(try meadow.files(dated: false) == files)
    }

    /// Undo puts everything back, staged changes included, and the copy goes with it. So does
    /// Put Back in Finder, noticed later.
    @Test func undoTakesTheCopyWithIt() throws {
        let meadow = try busy()
        let (state, files) = try (meadow.state(), meadow.files())
        let trashed = try #require(try meadow.clean().trashed)
        #expect(WorktreeTrash.putBack([trashed.id], store: meadow.store).restored.count == 1)
        #expect(try meadow.state() == state)
        #expect(try meadow.files() == files)
        #expect(meadow.saved().isEmpty && meadow.store.trashed.isEmpty)

        let again = try #require(try meadow.clean().trashed)
        #expect(meadow.saved() == [again.saved])
        try FileManager.default.moveItem(atPath: again.trashedPath, toPath: meadow.path)
        // Put back and worked in before Corral looks again.
        try meadow.write("edited.txt", "3\n")
        #expect(WorktreeTrash.settle(store: meadow.store).map(\.outcome) == [.onBranch])
        #expect(meadow.saved().isEmpty && meadow.store.trashed.isEmpty)
        #expect(meadow.read("edited.txt") == "3\n")
    }

    /// A tag of the same name as the branch doesn't leave it detached.
    @Test func aTagOfTheSameNameDoesntConfuseUndo() throws {
        let meadow = try Meadow()
        try meadow.git("-C", meadow.main, "tag", "feature")
        let trashed = try #require(try meadow.clean().trashed)
        #expect(trashed.branch == "feature")
        #expect(WorktreeTrash.putBack([trashed.id], store: meadow.store).restored.count == 1)
        #expect(try meadow.inside("symbolic-ref", "HEAD") == "refs/heads/feature\n")
        let again = try #require(try meadow.clean().trashed)
        try meadow.emptyTrash()
        #expect(again.branch == "feature")
        #expect(try meadow.copies.restore(meadow.copy()) == .onBranch)
        #expect(try meadow.inside("symbolic-ref", "HEAD") == "refs/heads/feature\n")
    }

    /// The review can be minutes old: what's saved is what's there when it goes, and new work
    /// nobody has looked at keeps it.
    @Test func savesWhatChangedSinceTheReview() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "first")
        let checked = try WorktreeTrash.check(meadow.item(), dotGit: ".git", entries: .git)
        #expect(checked.problem == nil && checked.plan.files.map(\.path) == ["notes.txt"])
        try meadow.write("notes.txt", "second")
        for (undo, make) in [
            ({ try meadow.remove("later.txt") }, { try meadow.write("later.txt", "later") }),
            ({ try meadow.git("-C", meadow.path, "checkout", "-q", "README.md") }, { try meadow.remove("README.md") }),
            ({ try meadow.remove("big.log") }, {
                try meadow.write(".git/info/exclude", "*.log\n", in: meadow.main)
                try meadow.write("big.log", String(repeating: "x", count: Int(SavePlan.ignoredFileLimit) + 1))
            }),
            ({ try meadow.git("-C", meadow.path, "reset", "-q", "--soft", "HEAD~1") }, { try meadow.git("-C", meadow.path, "commit", "-q", "--allow-empty", "-m", "later") }),
        ] as [(() throws -> Void, () throws -> Void)] {
            try make()
            #expect(try meadow.clean(checked).kept?.reason == WorktreeTrash.changedReason)
            #expect(meadow.exists(meadow.path) && meadow.saved().isEmpty)
            try undo()
        }
        // Small ignored files come and go, and are copied like the rest.
        try meadow.write("small.log", "log")
        let trashed = try #require(try meadow.clean(checked, changed: false).trashed)
        #expect(trashed.savedChanges == 1 && trashed.savedIgnored == 1)
        #expect(try meadow.savedText("notes.txt") == "second")

        // Another checkout made in it since keeps it, once files are known to have changed.
        _ = WorktreeTrash.putBack([trashed.id], store: meadow.store)
        let before = try WorktreeTrash.check(meadow.item(), dotGit: ".git", entries: .git)
        try meadow.git("init", "-q", meadow.path + "/node_modules/inner")
        #expect(try meadow.clean(before, changed: true).kept?.reason == Hold.nested(meadow.path + "/node_modules/inner").reason)
        #expect(meadow.saved().isEmpty)
    }

    /// Written while macOS was moving it: in the copy too, whether the file is new, was saved
    /// already, is staged, or has outgrown what's kept of ignored files.
    @Test func savesWhatIsWrittenDuringTheMove() throws {
        let meadow = try Meadow([".gitignore": "*.log\n", "a.txt": "1\n", "b.txt": "1\n"])
        try meadow.write("a.txt", "2\n")
        try meadow.write("run.log", "short")
        try meadow.write("temporary.txt", "about to go")
        let long = String(repeating: "x", count: Int(SavePlan.ignoredFileLimit) + 1)
        let outcome = try meadow.clean(meanwhile: {
            try meadow.write("a.txt", "3\n")
            try meadow.write("b.txt", "staged\n")
            try meadow.inside("add", "b.txt")
            try meadow.write("b.txt", "on disk\n")
            try meadow.write("late/new.txt", "late")
            try meadow.write("run.log", long)
            try meadow.remove("temporary.txt")
        })
        let trashed = try #require(outcome.trashed)
        #expect(try meadow.savedText("a.txt") == "3\n")
        #expect(try meadow.savedText("late/new.txt") == "late")
        #expect(try meadow.savedText("run.log") == long)
        #expect(trashed.unfinished == nil && trashed.savedChanges == 4)
        let copy = try meadow.copy()
        #expect(copy.plan.leftOut.isEmpty)
        #expect(copy.plan.files.first { $0.path == "run.log" }?.bytes == UInt64(long.utf8.count))
        try meadow.emptyTrash()
        // The change staged on the way is in the copy, so it doesn't keep the entry.
        #expect(!WorktreeCatalog.isDirectory(trashed.adminDir))
        #expect(meadow.copies.restore(copy) == .onBranch)
        #expect(try meadow.inside("show", ":b.txt") == "staged\n")
        #expect(meadow.read("b.txt") == "on disk\n" && meadow.read("late/new.txt") == "late")
        // Nothing leaves a copy once it's in it.
        #expect(meadow.read("temporary.txt") == "about to go")
    }

    /// When what's written during the move can't be saved, or it's a commit, the worktree goes
    /// back where it was and says why.
    @Test func comesBackWhenTheLastLookFails() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        let state = try meadow.state()
        let unreadable = try meadow.clean(meanwhile: {
            try meadow.write("late.txt", "late")
            chmod(meadow.path + "/late.txt", 0)
        })
        #expect(unreadable.kept?.reason == WorktreeTrash.writtenReason)
        chmod(meadow.path + "/late.txt", 0o644)
        #expect(meadow.read("late.txt") == "late" && meadow.read("notes.txt") == "notes")
        #expect(meadow.saved().isEmpty && meadow.store.trashed.isEmpty)
        try meadow.remove("late.txt")
        #expect(try meadow.state() == state)
        #expect(try !meadow.exists(meadow.worktree().adminDir + "/locked"))

        let committed = try meadow.clean(meanwhile: { try meadow.git("-C", meadow.path, "commit", "-q", "--allow-empty", "-m", "meanwhile") })
        #expect(committed.kept?.reason == WorktreeTrash.writtenReason)
        #expect(try meadow.inside("log", "-1", "--format=%s") == "meanwhile\n")
        #expect(meadow.saved().isEmpty)
    }

    /// When macOS can't move it, there's no copy and nothing about it has changed.
    @Test func aFailedMoveLeavesNothingBehind() throws {
        let meadow = try busy()
        let (state, files) = try (meadow.state(), meadow.files())
        let admin = try meadow.worktree().adminDir
        let pointer = meadow.read(".git")
        let outcome = try meadow.clean(trash: { _ in
            #expect(meadow.saved().count == 1)
            throw CocoaError(.fileWriteNoPermission)
        })
        #expect(outcome.kept?.reason.hasPrefix("macOS couldn’t move it") == true)
        #expect(meadow.saved().isEmpty && meadow.store.trashed.isEmpty)
        #expect(try meadow.state() == state)
        #expect(try meadow.files() == files)
        #expect(meadow.read(".git") == pointer)
        #expect(try meadow.worktree().adminDir == admin && !meadow.exists(admin + "/locked"))
    }

    /// Stopped dead after each step, then looked at again: it's either where it was, with no
    /// copy and nothing changed, or in the Trash with a copy of everything, what was written on
    /// the way included.
    @Test(arguments: WorktreeTrash.Step.allCases) func aCrashAfterAnyStepIsPutRight(_ step: WorktreeTrash.Step) throws {
        let meadow = try Meadow([".gitignore": ".env\n", "a.txt": "1\n", "b.txt": "1\n"])
        try meadow.write("a.txt", "staged\n")
        try meadow.inside("add", "a.txt")
        try meadow.write("a.txt", "on disk\n")
        try meadow.write(".env", "SECRET=1\n")
        try meadow.write("new.txt", "new\n")
        let (state, files, pointer) = try (meadow.state(), meadow.files(dated: false), meadow.read(".git"))
        let admin = try meadow.worktree().adminDir
        #expect(throws: Meadow.Crash.self) {
            _ = try meadow.clean(crashAfter: step, meanwhile: { try meadow.write("late.txt", "late\n") })
        }
        #expect(meadow.saved().count == 1)
        if step == .found, let name = meadow.store.trashed.first?.saved {
            // The last look had got part way too: files copied, and the manifest not written yet.
            for file in ["files/late.txt", "incoming", "manifest.new", "objects"] {
                try meadow.write(name + "/" + file, "half", in: meadow.copies.folder.path)
            }
        }
        // Twice: what one look leaves, the next leaves alone.
        WorktreeTrash.settle(store: meadow.store)
        let records = meadow.store.trashed
        WorktreeTrash.settle(store: meadow.store)
        #expect(meadow.store.trashed == records)

        if [.trashed, .found, .looked].contains(step) {
            let record = try #require(records.first)
            #expect(record.unfinished == nil && record.parked == true)
            #expect(record.savedChanges == 3 && record.savedIgnored == 1)
            #expect(try meadow.savedText("late.txt") == "late\n")
            // Undo, and the way back once it's gone for good, both have it all.
            #expect(WorktreeTrash.putBack([record.id], store: meadow.store).restored.count == 1)
            #expect(meadow.saved().isEmpty)
            #expect(try meadow.clean().trashed != nil)
            try meadow.emptyTrash()
            #expect(try meadow.copies.restore(meadow.copy()) == .onBranch)
            #expect(meadow.read("late.txt") == "late\n")
            try meadow.remove("late.txt")
        } else {
            #expect(records.isEmpty)
            #expect(meadow.read(".git") == pointer)
            #expect(try meadow.worktree().adminDir == admin && !meadow.exists(admin + "/locked"))
            if step == .copied {
                // Nobody wrote down that it was moving, so its half-made copy waits its hour.
                #expect(meadow.saved().allSatisfy { $0.hasSuffix(".partial") } && meadow.copies.list().isEmpty)
                WorktreeTrash.settle(store: meadow.store, entries: .git, now: Date().addingTimeInterval(3700))
            }
            #expect(meadow.saved().isEmpty)
        }
        #expect(try meadow.state() == state)
        #expect(try meadow.files(dated: false) == files)
        #expect(!(try meadow.git("-C", meadow.main, "worktree", "list", "--porcelain")).contains("locked"))
    }

    /// When the last look can't be finished after a crash either, it's tried again later, and the
    /// worktree waits in the Trash with everything in it.
    @Test func anUnfinishedLookIsTriedAgain() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        #expect(throws: Meadow.Crash.self) {
            _ = try meadow.clean(crashAfter: .trashed, meanwhile: {
                try meadow.write("late.txt", "late")
                chmod(meadow.path + "/late.txt", 0)
            })
        }
        let now = Date()
        WorktreeTrash.settle(store: meadow.store, entries: .git, now: now)
        let waiting = try #require(meadow.store.trashed.first)
        #expect(waiting.unfinished == true && waiting.retryAt != nil && waiting.parked == true)
        chmod(waiting.trashedPath + "/late.txt", 0o644)
        WorktreeTrash.settle(store: meadow.store, entries: .git, now: now.addingTimeInterval(60))
        #expect(meadow.store.trashed == [waiting])
        WorktreeTrash.settle(store: meadow.store, entries: .git, now: now.addingTimeInterval(16 * 60))
        #expect(meadow.store.trashed.first?.unfinished == nil && meadow.store.trashed.first?.retryAt == nil)
        #expect(try meadow.savedText("late.txt") == "late")
    }

    /// The next clean-up of a worktree puts right what a crash left of the last one first.
    @Test func cleansUpAgainRightAfterACrash() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        let item = try meadow.item()
        #expect(throws: Meadow.Crash.self) { _ = try meadow.clean(crashAfter: .renamed) }
        let trashed = try #require(try meadow.clean(WorktreeTrash.Checked(item: item)).trashed)
        #expect(meadow.store.trashed.map(\.id) == [trashed.id])
        #expect(meadow.saved() == [trashed.saved])
    }

    /// While the app or the command line is half way through something, the other waits.
    @Test func oneAtATimeAcrossProcesses() throws {
        let sandbox = try Sandbox()
        let store = WorktreeStore(url: URL(fileURLWithPath: sandbox.root + "/Corral/worktrees.json"))
        WorktreeTrash.settle(store: store)
        let other = open(sandbox.root + "/Corral/.trash.lock", O_RDWR)
        #expect(other >= 0 && flock(other, LOCK_EX | LOCK_NB) == 0)
        let settled = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            WorktreeTrash.settle(store: store)
            settled.signal()
        }
        #expect(settled.wait(timeout: .now() + 0.3) == .timedOut)
        close(other)
        #expect(settled.wait(timeout: .now() + 20) == .success)
    }

    /// The same for coming back: stopped between the entry's return and the copy's end.
    @Test func aPutBackCutShortIsPutRight() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        let state = try meadow.state()
        let trashed = try #require(try meadow.clean().trashed)
        try FileManager.default.moveItem(atPath: trashed.trashedPath, toPath: meadow.path)
        #expect(WorktreeTrash.unpark(try #require(meadow.store.trashed.first), .git, dotGit: ".git") == .onBranch)
        WorktreeTrash.settle(store: meadow.store)
        #expect(meadow.saved().isEmpty && meadow.store.trashed.isEmpty)
        #expect(try meadow.state() == state)
    }

    /// Emptied right after a crash, before anything could look again: the copy made before the
    /// move is still enough to make it again.
    @Test func aCrashAndAnEmptiedTrashStillLeaveACopy() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        #expect(throws: Meadow.Crash.self) { _ = try meadow.clean(crashAfter: .trashed) }
        try meadow.emptyTrash()
        #expect(meadow.store.trashed.isEmpty)
        #expect(try meadow.copies.restore(meadow.copy()) == .onBranch)
        #expect(meadow.read("notes.txt") == "notes")
    }

    /// A required filter nobody installed, like Git LFS's, can't get in the way: the bytes on
    /// disk are what's kept.
    @Test func aMissingFilterDoesntStopASave() throws {
        let meadow = try Meadow(["big.bin": "1\n"])
        try meadow.write(".gitattributes", "*.bin filter=corral-test\n")
        try meadow.inside("add", ".gitattributes")
        try meadow.git("-C", meadow.path, "commit", "-q", "-m", "attributes")
        try meadow.git("-C", meadow.main, "config", "filter.corral-test.clean", "corral-no-such-filter clean")
        try meadow.git("-C", meadow.main, "config", "filter.corral-test.smudge", "cat")
        try meadow.git("-C", meadow.main, "config", "filter.corral-test.required", "true")
        try meadow.write("big.bin", "a longer version\n")
        try meadow.write("new.bin", "new\n")
        #expect(try meadow.clean().trashed != nil)
        #expect(try meadow.savedText("big.bin") == "a longer version\n")
        try meadow.emptyTrash()
        #expect(try meadow.copies.restore(meadow.copy()) == .onBranch)
        #expect(meadow.read("big.bin") == "a longer version\n" && meadow.read("new.bin") == "new\n")

        // Git itself gives up on a changed file of the same size. No answer keeps the worktree.
        try meadow.write("big.bin", "2\n")
        #expect(try meadow.clean().kept?.reason == Hold.unchecked.reason)
        #expect(meadow.read("big.bin") == "2\n" && meadow.saved().isEmpty)
    }

    /// A conflict left by `git stash pop` has no operation in progress to hold the worktree, and
    /// one side of it may be nowhere but in the index.
    @Test func aConflictComesBackAsAConflict() throws {
        let meadow = try Meadow(["a.txt": "base\n"])
        try meadow.write("a.txt", "mine\n")
        try meadow.git("-C", meadow.path, "stash", "-q")
        try meadow.write("a.txt", "theirs\n")
        try meadow.git("-C", meadow.path, "commit", "-q", "-am", "theirs")
        let git = try #require(Subprocess.git)
        #expect(Subprocess.runStatus(git, ["-C", meadow.path, "stash", "pop", "-q"], timeout: 30)?.status == 1)
        try meadow.git("-C", meadow.path, "stash", "drop", "-q")
        let (state, files) = try (meadow.state(), meadow.files(dated: false))
        #expect(state[0].contains("\nu UU "))
        #expect(try meadow.clean().trashed != nil)
        try meadow.emptyTrash()
        try meadow.git("-C", meadow.main, "gc", "-q", "--prune=now")
        #expect(try meadow.copies.restore(meadow.copy()) == .onBranch)
        #expect(try meadow.state() == state)
        #expect(try meadow.files(dated: false) == files)
        #expect(try meadow.inside("show", ":3:a.txt") == "mine\n")
    }

    /// A sparse checkout goes too: what it leaves out isn't deleted, and what's changed is saved.
    @Test func aSparseCheckoutIsSaved() throws {
        let meadow = try Meadow(["in/a.txt": "1\n", "out/b.txt": "1\n", "top.txt": "1\n"])
        try meadow.inside("sparse-checkout", "set", "in")
        #expect(!meadow.exists(meadow.path + "/out"))
        try meadow.write("in/a.txt", "2\n")
        try meadow.write("in/new.txt", "new\n")
        // Written outside the part that's checked out.
        try meadow.write("out/b.txt", "local\n")
        let plan = try #require(SavePlan.plan(for: meadow.worktree()))
        #expect(Set(plan.files.map(\.path)) == ["in/a.txt", "in/new.txt", "out/b.txt"] && plan.deleted.isEmpty)
        #expect(try meadow.clean().trashed != nil)
        try meadow.emptyTrash()
        #expect(try meadow.copies.restore(meadow.copy()) == .onBranch)
        #expect(meadow.read("in/a.txt") == "2\n" && meadow.read("in/new.txt") == "new\n" && meadow.read("out/b.txt") == "local\n")
        #expect(meadow.read("top.txt") == "1\n")
    }

    /// The branch moved on, is checked out elsewhere, or is gone: it comes back at its commit,
    /// off the branch, with everything in it. A worktree that was off any branch comes back so.
    @Test func comesBackOffABranchThatIsntFree() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        let commit = try meadow.inside("rev-parse", "HEAD")
        #expect(try meadow.clean().trashed != nil)
        try meadow.emptyTrash()
        let copy = try meadow.copy()
        let saved = meadow.copies.url(of: copy).path
        func restored(_ expected: SavedCopies.Restored) throws {
            // The copy goes each time, so there's another for the next.
            try FileManager.default.copyItem(atPath: saved, toPath: meadow.root + "/spare")
            #expect(meadow.copies.restore(copy) == expected)
            #expect(meadow.saved().isEmpty)
            try FileManager.default.moveItem(atPath: meadow.root + "/spare", toPath: saved)
            #expect(try meadow.inside("rev-parse", "HEAD") == commit)
            #expect(try meadow.inside("status", "--porcelain", "-b") == "## HEAD (no branch)\n?? notes.txt\n")
            #expect(meadow.read("notes.txt") == "notes")
            try meadow.git("-C", meadow.main, "worktree", "remove", "--force", meadow.path)
        }
        try meadow.git("-C", meadow.main, "switch", "-q", "feature")
        try restored(.offBranch(.taken))
        try meadow.git("-C", meadow.main, "commit", "-q", "--allow-empty", "-m", "moves on")
        try meadow.git("-C", meadow.main, "switch", "-q", "main")
        try restored(.offBranch(.moved))
        try meadow.git("-C", meadow.main, "branch", "-q", "-D", "feature")
        try restored(.offBranch(.gone))

        let detached = meadow.root + "/wt/detached"
        try meadow.git("-C", meadow.main, "worktree", "add", "-q", "--detach", detached)
        #expect(try meadow.clean(at: detached).trashed?.branch == nil)
        try meadow.emptyTrash()
        let second = try #require(meadow.copies.list().first { $0.name == "detached" })
        #expect(meadow.copies.restore(second) == .onBranch)
    }

    /// Whatever stops it part way, only what it made is taken away, and it says the files are
    /// still in the copy.
    @Test func aRestoreThatFailsLeavesNothingBehind() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        try meadow.write("sub/more.txt", "more")
        #expect(try meadow.clean().trashed != nil)
        try meadow.emptyTrash()
        try FileManager.default.removeItem(atPath: meadow.root + "/wt")
        let copy = try meadow.copy()
        let folder = meadow.copies.folder.path + "/" + copy.folder
        func fails(_ reason: String) throws {
            guard case let .failed(said) = meadow.copies.restore(copy) else { Issue.record("restored: \(reason)"); return }
            #expect(said == reason + " What Corral saved from it is still in the copy.")
            #expect(!meadow.exists(meadow.root + "/wt"))
            #expect(try meadow.git("-C", meadow.main, "worktree", "list").split(separator: "\n").count == 1)
            #expect(meadow.saved() == [copy.folder])
        }
        // A file someone took out of the copy.
        try FileManager.default.moveItem(atPath: folder + "/files/sub/more.txt", toPath: meadow.root + "/more.txt")
        try fails("sub/more.txt is missing from the copy.")
        try FileManager.default.moveItem(atPath: meadow.root + "/more.txt", toPath: folder + "/files/sub/more.txt")
        // Git can't check it out.
        try meadow.git("-C", meadow.main, "config", "filter.broken.smudge", "corral-no-such-filter")
        try meadow.git("-C", meadow.main, "config", "filter.broken.required", "true")
        try meadow.sandbox.file("meadow/.git/info/attributes", "* filter=broken\n")
        try fails("Git couldn’t check it out again.")
        // Someone makes a worktree there at that very moment: theirs stays.
        let gitPath = try #require(Subprocess.git)
        var racing = WorktreeTrash.Entries.git
        let (main, there) = (meadow.main, meadow.path)
        racing.checkedOut = { _, _ in
            _ = Subprocess.run(gitPath, ["-C", main, "-c", "filter.broken.required=false", "worktree", "add", "-q", there, "-b", "theirs"], timeout: 30)
            return false
        }
        #expect(SavedRestore(copies: meadow.copies, store: meadow.store, entries: racing).restore(copy) == .failed("Git couldn’t check it out again. What Corral saved from it is still in the copy."))
        #expect(try meadow.inside("symbolic-ref", "HEAD") == "refs/heads/theirs\n" && meadow.read("README.md") == "read me\n")
        try meadow.git("-C", meadow.main, "worktree", "remove", "--force", meadow.path)
        try FileManager.default.removeItem(atPath: meadow.root + "/wt")
        try FileManager.default.removeItem(atPath: meadow.main + "/.git/info/attributes")
        // The repository has moved.
        try FileManager.default.moveItem(atPath: meadow.main, toPath: meadow.root + "/moved")
        guard case let .failed(said) = meadow.copies.restore(copy) else { Issue.record("restored without a repository"); return }
        #expect(said.hasPrefix("Its repository isn’t at") && said.hasSuffix("What Corral saved from it is still in the copy."))
        try FileManager.default.moveItem(atPath: meadow.root + "/moved", toPath: meadow.main)
        // Its commit is gone.
        let manifest = try String(contentsOfFile: folder + "/manifest.json", encoding: .utf8)
        try manifest.replacingOccurrences(of: copy.commit, with: String(repeating: "a", count: 40)).write(toFile: folder + "/manifest.json", atomically: true, encoding: .utf8)
        try fails("Its commit, aaaaaaaa, is no longer in meadow.")
        try manifest.write(toFile: folder + "/manifest.json", atomically: true, encoding: .utf8)
        #expect(meadow.copies.restore(copy) == .onBranch)
        #expect(meadow.read("sub/more.txt") == "more")
    }

    /// A restore stopped part way leaves a worktree locked with Corral's mark. Someone may have
    /// used it since, so it's theirs to remove; once its folder is gone, it's in nobody's way.
    @Test func aRestoreCutShortCanBeTriedAgain() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        #expect(try meadow.clean().trashed != nil)
        try meadow.emptyTrash()
        let copy = try meadow.copy()
        try meadow.git("-C", meadow.main, "worktree", "add", "-q", "--lock", "--reason", SavedRestore.making + "x", meadow.path, "feature")
        guard case let .failed(reason) = meadow.copies.restore(copy) else { Issue.record("made over a half-made worktree"); return }
        #expect(reason.hasPrefix("Corral stopped part way"))
        try FileManager.default.removeItem(atPath: meadow.path)
        #expect(meadow.copies.restore(copy) == .onBranch)
        #expect(meadow.read("notes.txt") == "notes")
        #expect(try meadow.git("-C", meadow.main, "worktree", "list").split(separator: "\n").count == 2)
    }

    /// An entry Corral kept for the worktree, because a copy of the folder committed through it,
    /// stands in git's way. It's kept all the same, and the worktree still comes back.
    @Test func anEntryCorralKeptMakesRoom() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        let trashed = try #require(try meadow.clean().trashed)
        let elsewhere = meadow.root + "/copy"
        try FileManager.default.copyItem(atPath: trashed.trashedPath, toPath: elsewhere)
        try meadow.git("-C", elsewhere, "commit", "-q", "--allow-empty", "-m", "made in the copy")
        let made = try meadow.git("-C", elsewhere, "rev-parse", "HEAD")
        try meadow.emptyTrash()
        #expect(WorktreeCatalog.read(trashed.adminDir + "/locked") == WorktreeTrash.keptReason)
        let copy = try meadow.copy()
        let saved = meadow.copies.url(of: copy).path
        try FileManager.default.copyItem(atPath: saved, toPath: meadow.root + "/spare")
        #expect(meadow.copies.restore(copy) == .onBranch)
        #expect(try !meadow.exists(meadow.worktree().adminDir + "/locked"))
        #expect(meadow.read("notes.txt") == "notes")
        #expect(WorktreeCatalog.read(trashed.adminDir + "/locked") == WorktreeTrash.keptReason)
        #expect(try meadow.git("-C", elsewhere, "rev-parse", "HEAD") == made)
        #expect(try meadow.git("-C", meadow.main, "worktree", "list").contains("feature (kept by Corral"))

        // Someone else's entry for a folder that's gone is theirs to clear up.
        try FileManager.default.removeItem(atPath: meadow.path)
        try FileManager.default.moveItem(atPath: meadow.root + "/spare", toPath: saved)
        guard case let .failed(reason) = meadow.copies.restore(copy) else { Issue.record("took over an entry"); return }
        #expect(reason.contains("git worktree prune"))
        #expect(!meadow.exists(meadow.path))
    }

    /// A deleted file that was in a folder a symlink has since replaced: the symlink leads out of
    /// the worktree, and what's there isn't the worktree's to delete.
    @Test func restoringNeverReachesThroughASymlink() throws {
        let meadow = try Meadow()
        let shared = meadow.root + "/shared"
        try meadow.write("x.csv", "somebody's", in: shared)
        try meadow.write("data/x.csv", "local")
        try meadow.git("-C", meadow.path, "add", "-A")
        try meadow.remove("data")
        try FileManager.default.createSymbolicLink(atPath: meadow.path + "/data", withDestinationPath: shared)
        #expect(try meadow.clean().trashed != nil)
        try meadow.emptyTrash()
        guard case .onBranch = try meadow.copies.restore(meadow.copy()) else { Issue.record("not restored"); return }
        #expect(try String(contentsOfFile: shared + "/x.csv", encoding: .utf8) == "somebody's")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: meadow.path + "/data") == shared)
    }

    /// A commit no branch has keeps a worktree even when the main checkout looked at it once: git
    /// clears it from that log after a month.
    @Test func aLogIsntABranch() throws {
        let meadow = try Meadow()
        try meadow.git("-C", meadow.path, "switch", "-q", "--detach")
        try meadow.git("-C", meadow.path, "commit", "-q", "--allow-empty", "-m", "a day's work")
        let commit = try meadow.inside("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        try meadow.git("-C", meadow.main, "checkout", "-q", commit)
        try meadow.git("-C", meadow.main, "checkout", "-q", "main")
        #expect(try meadow.clean().kept?.reason == Hold.unsavedCommits(1).reason)
        // An amended commit is still in its branch's log, and that's no reason to stay.
        try meadow.git("-C", meadow.path, "switch", "-q", "feature")
        try meadow.git("-C", meadow.main, "branch", "-q", "work", commit)
        try meadow.git("-C", meadow.path, "commit", "-q", "--allow-empty", "-m", "first try")
        try meadow.git("-C", meadow.path, "commit", "-q", "--allow-empty", "--amend", "-m", "second try")
        #expect(try meadow.clean().trashed != nil)
    }

    /// Put back in Finder and committed in before Corral noticed: the branch hasn't moved, and
    /// saying it has would have someone leave the new commit behind.
    @Test func saysWhyItsNotOnItsBranch() throws {
        let meadow = try Meadow()
        func putBack(_ change: () throws -> Void) throws -> WorktreeTrash.Unparked? {
            let trashed = try #require(try meadow.clean().trashed)
            try FileManager.default.moveItem(atPath: trashed.trashedPath, toPath: meadow.path)
            try change()
            return WorktreeTrash.settle(store: meadow.store).first?.outcome
        }
        #expect(try putBack {} == .onBranch)
        #expect(try putBack { try meadow.git("-C", meadow.main, "branch", "-f", "feature", "main~0"); try meadow.git("-C", meadow.main, "branch", "-m", "feature", "renamed") } == .offBranch(.gone))
        try meadow.git("-C", meadow.path, "switch", "-q", "renamed")
        #expect(try putBack { try meadow.git("-C", meadow.path, "commit", "-q", "--allow-empty", "-m", "after") } == .offBranch(.ahead))
    }

    /// The copy stays while there's anything in it that isn't back: a file a last look copied and
    /// had no time to list is put back too, and what someone put in the copy's folder stays.
    @Test func letsGoOnlyOfWhatsBack() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        #expect(throws: Meadow.Crash.self) { _ = try meadow.clean(crashAfter: .found) }
        let folder = try meadow.copies.url(of: meadow.copy()).path
        try meadow.write("files/late/file.txt", "late", in: folder)
        try meadow.emptyTrash()
        #expect(try meadow.copies.restore(meadow.copy()) == .onBranch)
        #expect(meadow.read("late/file.txt") == "late" && meadow.read("notes.txt") == "notes")
        #expect(meadow.saved().isEmpty)

        let trashed = try #require(try meadow.clean().trashed)
        let next = try meadow.copies.url(of: meadow.copy()).path
        try meadow.write("mine.txt", "mine", in: next)
        #expect(WorktreeTrash.putBack([trashed.id], store: meadow.store).restored.count == 1)
        #expect(try String(contentsOfFile: next + "/mine.txt", encoding: .utf8) == "mine")
    }

    /// What's staged, written down in a way this Corral doesn't know: nothing is made, and nothing is lost.
    @Test func aNewerCorralsCopyWaits() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        #expect(try meadow.clean().trashed != nil)
        try meadow.emptyTrash()
        let copy = try meadow.copy()
        let manifest = meadow.copies.url(of: copy).appendingPathComponent("manifest.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        json["index"] = ["entries": "in some other way"]
        try JSONSerialization.data(withJSONObject: json).write(to: manifest)
        guard case let .failed(reason) = meadow.copies.restore(copy) else { Issue.record("restored half of it"); return }
        #expect(reason.hasPrefix("A newer Corral made this copy"))
        #expect(try meadow.copy().id == copy.id && !meadow.exists(meadow.path))
    }

    /// Git deletes a repository's `worktrees` folder with the last one, and a bare repository is
    /// still one without it.
    @Test func restoresTheOnlyWorktreeOfABareRepository() throws {
        let meadow = try Meadow()
        let bare = meadow.root + "/bare.git"
        try meadow.git("clone", "-q", "--bare", meadow.main, bare)
        let path = meadow.root + "/only/feature"
        try meadow.git("-C", bare, "worktree", "add", "-q", path, "feature")
        try meadow.write("notes.txt", "notes", in: path)
        let worktree = try #require(WorktreeCatalog.worktrees(in: [bare]).first)
        #expect(try meadow.clean(.init(item: IdleWorktree(worktree: worktree, usage: DiskUsage(), git: nil))).trashed != nil)
        try meadow.emptyTrash()
        try? FileManager.default.removeItem(atPath: bare + "/worktrees")
        #expect(try meadow.copies.restore(meadow.copy()) == .onBranch)
        #expect(try String(contentsOfFile: path + "/notes.txt", encoding: .utf8) == "notes")
    }

    /// A new Mac, or a new disk in this one: the folder can't be in its Trash any more.
    @Test func restoresOnAnotherHomeDisk() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        #expect(try meadow.clean().trashed != nil)
        var record = try #require(meadow.store.trashed.first)
        record.identity?.volume = "00000000-0000-0000-0000-000000000000"
        meadow.store.updateTrashed([record])
        #expect(WorktreeTrash.place(of: record) == .trash(record.trashedPath), "copied over with the Trash")
        try meadow.emptyTrash()
        #expect(try meadow.copies.restore(meadow.copy()) == .onBranch)
        #expect(meadow.read("notes.txt") == "notes")
    }

    /// Undo while its repository is away: the folder is back at once, and its entry as soon as
    /// the repository is.
    @Test func waitsForItsRepository() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        let trashed = try #require(try meadow.clean().trashed)
        try FileManager.default.moveItem(atPath: meadow.main, toPath: meadow.root + "/away")
        #expect(WorktreeTrash.putBack([trashed.id], store: meadow.store).unlinked.count == 1)
        #expect(meadow.read("notes.txt") == "notes")
        try FileManager.default.moveItem(atPath: meadow.root + "/away", toPath: meadow.main)
        #expect(WorktreeTrash.settle(store: meadow.store).first?.outcome == .onBranch)
        #expect(try meadow.inside("symbolic-ref", "HEAD") == "refs/heads/feature\n")
        #expect(meadow.saved().isEmpty && meadow.store.trashed.isEmpty)
    }

    /// Git lists a worktree by the path it was given. A process in it says where that really is.
    @Test func noticesWhatRunsThroughASymlink() throws {
        let meadow = try Meadow()
        try FileManager.default.moveItem(atPath: meadow.root + "/wt", toPath: meadow.root + "/disk")
        try FileManager.default.createSymbolicLink(atPath: meadow.root + "/wt", withDestinationPath: meadow.root + "/disk")
        let worktree = try meadow.worktree()
        let real = meadow.root + "/disk/feature"
        #expect(worktree.realPath == real)
        let server = ProcessRecord(pid: 7, ppid: 1, path: "/bin/node", cwd: real + "/src")
        #expect(IdleWorktrees.holds(worktree, usage: DiskUsage(), git: nil, processes: [server], hibernated: []) == [.inUse("node")])
        #expect(IdleWorktrees.holds(worktree, usage: DiskUsage(), git: nil, processes: [], hibernated: [], running: [real: "vite"]) == [.inUse("vite")])
        #expect(IdleWorktrees.report([worktree], measured: [:], running: [real], processes: [], hibernated: []).worktrees.isEmpty)
    }

    /// Undo after the Trash was emptied, before Corral noticed: it says so, and the copy is what
    /// brings the worktree back.
    @Test func undoAfterTheTrashWasEmptied() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        let trashed = try #require(try meadow.clean().trashed)
        try FileManager.default.removeItem(atPath: meadow.root + "/.Trash")
        let failure = try #require(WorktreeTrash.putBack([trashed.id], store: meadow.store).failed.first)
        #expect(failure.isGone)
        #expect(try meadow.copies.restore(meadow.copy()) == .onBranch)
        #expect(meadow.read("notes.txt") == "notes")
        #expect(meadow.saved().isEmpty)
    }

    /// Another worktree made and cleaned up at the same path is still in the Trash when the
    /// first is made again: its entry steps aside, and it can still be dragged back out.
    @Test func makesRoomForOneStillInTheTrash() throws {
        let meadow = try Meadow()
        try meadow.write("first.txt", "first")
        #expect(try meadow.clean().trashed != nil)
        try meadow.emptyTrash()
        let first = try meadow.copy()
        try meadow.git("-C", meadow.main, "worktree", "add", "-q", meadow.path, "-b", "second")
        try meadow.write("second.txt", "second")
        let second = try #require(try meadow.clean().trashed)
        #expect(meadow.copies.restore(first) == .onBranch)
        #expect(meadow.read("first.txt") == "first")
        // In its place for now; then it's gone, and Undo works as ever.
        #expect(WorktreeTrash.putBack([second.id], store: meadow.store).failed.count == 1)
        try meadow.git("-C", meadow.main, "worktree", "remove", "--force", meadow.path)
        #expect(WorktreeTrash.putBack([second.id], store: meadow.store).restored.count == 1)
        #expect(meadow.read("second.txt") == "second")
        #expect(try meadow.inside("symbolic-ref", "HEAD") == "refs/heads/second\n")
        #expect(meadow.saved().isEmpty)
    }

    /// Two worktrees whose folders have the same name, cleaned up in the same second, each get a
    /// copy of their own.
    @Test func sameNameSameSecond() throws {
        let meadow = try Meadow()
        try meadow.git("-C", meadow.main, "worktree", "add", "-q", meadow.root + "/other/feature", "-b", "other")
        try meadow.write("notes.txt", "one")
        try meadow.sandbox.file("other/feature/notes.txt", "two")
        let contents = try #require(WorktreeContents.read(meadow.worktree()))
        let now = Date()
        let names = (0..<2).compactMap { _ in
            try? meadow.copies.save(meadow.worktree(), id: UUID(), branch: nil, commit: "c", contents: contents, now: now)?.folder
        }
        #expect(Set(names).count == 2)
        names.forEach { meadow.copies.discard($0) }

        let one = try #require(try meadow.clean().trashed)
        let two = try #require(try meadow.clean(at: meadow.root + "/other/feature").trashed)
        #expect(one.saved != two.saved)
        try meadow.emptyTrash()
        for copy in meadow.copies.list() { #expect(meadow.copies.restore(copy) == .onBranch) }
        #expect(meadow.read("notes.txt") == "one")
        #expect(try String(contentsOfFile: meadow.root + "/other/feature/notes.txt", encoding: .utf8) == "two")
    }

    /// Two spellings of one name are one file on most Macs' disks, and one copy is enough. (On a
    /// disk where they're two files, see `aDiskOfItsOwn`.)
    @Test func twoSpellingsOfOneFileAreOneCopy() throws {
        let meadow = try Meadow(["Read.txt": "1\n"])
        try meadow.write("Read.txt", "2\n")
        var contents = try #require(WorktreeContents.read(meadow.worktree()))
        var other = contents.plan.files[0]
        other.path = "read.txt"
        contents.plan.files.append(other)
        #expect(try meadow.copies.save(meadow.worktree(), id: UUID(), branch: nil, commit: "c", contents: contents) != nil)
    }

    /// A repository on another disk, one that tells upper from lower case: copies are whole
    /// copies then, and two files the Saved folder can't hold side by side keep the worktree.
    /// Runs where CORRAL_TEST_DISK names such a disk:
    /// hdiutil create -size 64m -fs 'Case-sensitive APFS' -volname corral-test -attach /tmp/corral-test.dmg
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CORRAL_TEST_DISK"] != nil)) func aDiskOfItsOwn() throws {
        let disk = try #require(ProcessInfo.processInfo.environment["CORRAL_TEST_DISK"])
        let meadow = try Meadow([".gitignore": ".env\n", "a.txt": "1\n"], root: disk + "/corral-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(atPath: meadow.root) }
        let store = WorktreeStore(url: URL(fileURLWithPath: meadow.sandbox.root + "/Corral/worktrees.json"))
        func clean() throws -> WorktreeTrash.Outcome {
            WorktreeTrash.clean(
                WorktreeTrash.Checked(item: try meadow.item()), store: store, copies: SavedCopies(beside: store), dotGit: ".git", entries: .git,
                trash: { url in Result { try meadow.moveToTrash(url) } }, after: { _ in }
            )
        }
        try meadow.write("a.txt", "2\n")
        try meadow.write(".env", "SECRET=1\n")
        try FileManager.default.createSymbolicLink(atPath: meadow.path + "/link", withDestinationPath: "a.txt")
        try meadow.write("Notes.txt", "one")
        try meadow.write("notes.txt", "two, and longer")
        #expect(try clean().kept?.reason == WorktreeTrash.saveFailedReason)
        #expect(SavedCopies(beside: store).list().isEmpty)
        try meadow.remove("Notes.txt")
        let (state, files) = try (meadow.state(), meadow.files(dated: false))
        #expect(try clean().trashed != nil)
        try FileManager.default.removeItem(atPath: meadow.root + "/.Trash")
        WorktreeTrash.settle(store: store)
        #expect(store.trashed.isEmpty)
        let copy = try #require(SavedCopies(beside: store).list().first)
        #expect(SavedCopies(beside: store).restore(copy) == .onBranch)
        #expect(try meadow.state() == state)
        #expect(try meadow.files(dated: false) == files)
        #expect(copy.plan.files.allSatisfy { Found.at(meadow.path + "/" + $0.path).stamp?.matches($0) == true })
    }

    /// Staged changes made in a copy of the folder aren't in the saved copy, so they keep the
    /// entry; the ones it had when it went don't.
    @Test func onlyStagedChangesTheCopyHasLetTheEntryGo() throws {
        let meadow = try Meadow()
        try meadow.write("staged.txt", "staged")
        try meadow.inside("add", "staged.txt")
        let trashed = try #require(try meadow.clean().trashed)
        #expect(meadow.copies.holds(try #require(WorktreeTrash.Entries.git.staged(trashed.adminDir)), in: try #require(trashed.saved)))
        let elsewhere = meadow.root + "/copy"
        try FileManager.default.copyItem(atPath: trashed.trashedPath, toPath: elsewhere)
        try "more".write(toFile: elsewhere + "/staged.txt", atomically: false, encoding: .utf8)
        try meadow.git("-C", elsewhere, "add", "staged.txt")
        try FileManager.default.removeItem(atPath: elsewhere)
        try meadow.emptyTrash()
        #expect(WorktreeCatalog.read(trashed.adminDir + "/locked") == WorktreeTrash.keptReason)
        #expect(try meadow.git("--git-dir=" + trashed.adminDir, "show", ":staged.txt") == "more")
    }

    /// Deleting reaches only a copy, by its exact folder.
    @Test func deletesOnlyCopies() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        #expect(try meadow.clean().trashed != nil)
        var copy = try meadow.copy()
        let folder = copy.folder
        for name in ["", ".", "..", "../Corral", folder + "/files", "/" + folder, "no-such"] {
            copy.folder = name
            #expect(!meadow.copies.delete(copy), "\(name)")
        }
        var other = copy
        other.folder = folder
        other.id = UUID()
        #expect(!meadow.copies.delete(other))
        #expect(try meadow.savedText("notes.txt") == "notes")
        copy.folder = folder
        #expect(meadow.copies.delete(copy))
        #expect(meadow.saved().isEmpty)
        #expect(meadow.exists(meadow.root + "/Corral/worktrees.json"))
        // The worktree is still in the Trash, and Undo doesn't need the copy.
        #expect(WorktreeTrash.putBack(Set(meadow.store.trashed.map(\.id)), store: meadow.store).restored.count == 1)
        #expect(meadow.read("notes.txt") == "notes")
    }

    /// Uninstalling deletes Corral's data but not the copies, and a Corral installed later
    /// restores them.
    @Test func uninstallingKeepsTheCopies() throws {
        let meadow = try Meadow()
        try meadow.write("notes.txt", "notes")
        let trashed = try #require(try meadow.clean().trashed)
        try meadow.sandbox.file("Corral/activity.jsonl", "{}\n")
        try meadow.sandbox.file("Corral/Saved/20261221-120000-x-11111111.partial/files/x", "half made")
        WorktreeTrash.release(store: meadow.store)
        #expect(meadow.saved() == [trashed.saved])
        #expect(WorktreeCatalog.read(trashed.adminDir + "/locked") == WorktreeTrash.releasedReason("feature"))
        let result = meadow.copies.deleteEverythingElse()
        #expect(result.failed.isEmpty && result.kept == meadow.copies.folder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: meadow.root + "/Corral") == ["Saved"])

        try FileManager.default.removeItem(atPath: meadow.root + "/.Trash")
        #expect(try meadow.copies.restore(meadow.copy()) == .onBranch)
        #expect(meadow.read("notes.txt") == "notes")
        #expect(meadow.copies.deleteEverythingElse().kept == nil)
        #expect(!meadow.exists(meadow.root + "/Corral"))
    }
}

struct FileCopyTests {
    /// The same either way: the same bytes, mode, date to the nanosecond and extended
    /// attributes, a link as a link, and nothing left when it can't be copied.
    @Test(arguments: [true, false]) func keepsEverythingAboutAFile(cloning: Bool) throws {
        let sandbox = try Sandbox()
        try sandbox.file("a", "contents")
        let (source, copy) = (sandbox.root + "/a", sandbox.root + "/b")
        chmod(source, 0o640)
        #expect(setxattr(source, "com.example.note", "hello", 5, 0, 0) == 0)
        var times = [timespec(tv_sec: 1_700_000_000, tv_nsec: 123_456_789), timespec(tv_sec: 1_700_000_000, tv_nsec: 123_456_789)]
        #expect(utimensat(AT_FDCWD, source, &times, 0) == 0)
        chflags(source, UInt32(UF_IMMUTABLE))
        defer { chflags(source, 0) }
        #expect(FileCopy.copy(source, to: copy, cloning: cloning))
        let (before, after) = (try #require(Found.at(source).stamp), try #require(Found.at(copy).stamp))
        #expect((before.bytes, before.seconds, before.nanoseconds) == (after.bytes, after.seconds, after.nanoseconds))
        #expect(try String(contentsOfFile: copy, encoding: .utf8) == "contents")
        var status = stat()
        #expect(lstat(copy, &status) == 0 && status.st_mode & 0o777 == 0o640)
        #expect(getxattr(copy, "com.example.note", nil, 0, 0, 0) == 5)
        // Not over something that's there, and not a locked file nobody could delete again.
        #expect(!FileCopy.copy(source, to: copy, cloning: cloning))
        #expect(unlink(copy) == 0)

        try FileManager.default.createSymbolicLink(atPath: sandbox.root + "/link", withDestinationPath: "a")
        #expect(FileCopy.copy(sandbox.root + "/link", to: sandbox.root + "/link2", cloning: cloning))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: sandbox.root + "/link2") == "a")
        #expect(!FileCopy.copy(sandbox.root + "/none", to: copy, cloning: cloning))
        #expect(Found.at(copy) == .missing)
    }

    @Test func makesFoldersOnlyInsideRealOnes() throws {
        let sandbox = try Sandbox()
        _ = try sandbox.directory("from/a/b")
        _ = try sandbox.directory("to")
        _ = try sandbox.directory("elsewhere")
        chmod(sandbox.root + "/from/a/b", 0o500)
        defer { chmod(sandbox.root + "/from/a/b", 0o700) }
        #expect(FileCopy.makeFolders(for: "a/b/c.txt", under: sandbox.root + "/to", like: sandbox.root + "/from"))
        var status = stat()
        #expect(lstat(sandbox.root + "/to/a/b", &status) == 0 && status.st_mode & 0o777 == 0o700)
        try FileManager.default.createSymbolicLink(atPath: sandbox.root + "/to/link", withDestinationPath: sandbox.root + "/elsewhere")
        #expect(!FileCopy.makeFolders(for: "link/x/y.txt", under: sandbox.root + "/to", like: sandbox.root + "/from"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: sandbox.root + "/elsewhere").isEmpty)
    }
}
