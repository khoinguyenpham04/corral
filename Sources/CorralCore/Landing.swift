import Darwin
import Foundation

/// What Corral found out about a worktree's commit, kept until the commit or the default
/// branch moves.
public struct LandingRecord: Codable, Sendable, Hashable {
    /// The commit the worktree was on.
    public var head: String
    /// The commits of the branches it was compared with, local first.
    public var targets: [String]
    /// What's written down is only ever `landed` or `open`, which every Corral that shares the
    /// file can read. Whether anything was committed there is read from its logs each time.
    public var landing: Landing

    public init(head: String, targets: [String], landing: Landing) {
        self.head = head
        self.targets = targets
        self.landing = landing
    }
}

extension WorktreeStore {
    var landings: [String: LandingRecord] { withState { $0.landings }.value }

    /// Writes down what was just found for `checked`, forgets what was known about those of
    /// them git couldn't answer for, and drops worktrees whose folders are gone.
    func saveLandings(_ found: [String: LandingRecord], checked: [String]) {
        withState { state in
            for path in checked { state.landings[path] = found[path] }
            state.landings = state.landings.filter { WorktreeCatalog.isDirectory($0.key) }
        }
    }
}

/// Whether each worktree's commit is already in its repository's default branch, merged,
/// rebased or squashed in. Asks the repositories on disk only: it never fetches, so it's as
/// current as the last pull.
enum LandingCheck {
    /// Runs git in a repository with extra environment variables, giving the exit status and
    /// output; nil when git couldn't run or ran out of time. Tests count the calls.
    typealias Run = @Sendable (_ repoPath: String, _ arguments: [String], _ environment: [String: String]) -> (status: Int32, output: String)?

    /// The installed git, with core.fsmonitor off so no file-watching daemon starts.
    static let git: Run = { repoPath, arguments, environment in
        guard let git = Subprocess.git else { return nil }
        return Subprocess.runStatus(git, ["-C", repoPath, "-c", "core.fsmonitor=false"] + arguments, environment: environment, timeout: 30)
    }

    /// A branch a worktree's commit is compared with.
    struct Target: Hashable, Sendable {
        /// How a row names it: "main", or "origin/main" for the remote's.
        var name: String
        var commit: String
        var tree: String
    }

    /// One repository: its worktrees' commits, by path, and the branches to compare them with.
    struct Repository: Sendable {
        var path: String
        var objects: String
        var heads: [String: String]
        var targets: [Target]
        /// The settings that name its merge drivers.
        var drivers: [String] = []
    }

    /// Where each worktree's commit stands, by path, reusing what `store` remembers while
    /// neither the commit nor the default branch has moved, and saving what's new. Worktrees
    /// git can't answer for are left out.
    static func landings(_ worktrees: [LinkedWorktree], store: WorktreeStore, run: Run = git) -> [String: LandingRecord] {
        var records = records(worktrees, cached: store.landings, run: run)
        store.saveLandings(records.filter { $0.value.landing != .noBase }, checked: worktrees.map(\.path))
        // One that's all in the default branch may never have had anything committed in it.
        let landed = worktrees.filter { records[$0.path]?.landing.isDone == true }
        for (worktree, made) in zip(landed, concurrentMap(landed) { madeCommits(in: $0, run: run) }) where made == false {
            if case let .landed(into: base)? = records[worktree.path]?.landing { records[worktree.path]?.landing = .empty(base: base) }
        }
        return records
    }

    /// Whether anything was ever committed in a worktree or on the branch it's on, from the
    /// logs git keeps of both. Nil when git couldn't read them.
    static func madeCommits(in worktree: LinkedWorktree, run: Run) -> Bool? {
        let common = Paths.parent(Paths.parent(worktree.adminDir))
        let head = WorktreeCatalog.read(worktree.adminDir + "/HEAD") ?? ""
        let branch = head.hasPrefix("ref: ") ? String(head.dropFirst("ref: ".count)) : nil
        // A reftable repository keeps its logs in tables only git can read.
        if WorktreeCatalog.isDirectory(common + "/reftable") {
            var refs = ["HEAD"]
            if let named = run(worktree.path, ["symbolic-ref", "-q", "HEAD"], [:]), named.status == 0 {
                refs.append(named.output.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            for ref in refs {
                guard let log = run(worktree.path, ["reflog", "show", "--format=%gs", ref], [:]), log.status == 0 else { return nil }
                if log.output.split(separator: "\n").contains(where: madeCommit) { return true }
            }
            return false
        }
        // Each line: the old and new commit, who and when, a tab, and what was done.
        let logs = [worktree.adminDir + "/logs/HEAD"] + (branch.map { [common + "/logs/" + $0] } ?? [])
        for log in logs {
            guard let data = FileManager.default.contents(atPath: log) else {
                // No log is a branch nothing has happened to since it was fetched or packed.
                if access(log, F_OK) == 0 { return nil }
                continue
            }
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                if let tab = line.firstIndex(of: "\t"), madeCommit(line[line.index(after: tab)...]) { return true }
            }
        }
        return false
    }

    /// Whether a log entry is a commit being made: a commit, amend, cherry-pick, revert, a
    /// patch applied, a merge, or a rebase copying one. Moving to a commit someone else made (a
    /// checkout, a reset, a fast-forward, a rebase's start and finish) isn't.
    static func madeCommit(_ entry: Substring) -> Bool {
        guard let colon = entry.firstIndex(of: ":") else { return false }
        let action = entry[..<colon]
        // The message can be anything, but a commit is a commit.
        let command = action.prefix { $0 != " " }
        if command == "commit" { return true }
        if entry.lowercased().hasSuffix(": fast-forward") { return false }
        switch command {
        case "cherry-pick", "revert", "am", "merge": return true
        // git pull logs what it did: a merge, or a rebase's steps.
        case "rebase", "pull": return !["(start)", "(finish)", "(abort)", "finished"].contains { action.hasSuffix($0) }
        default: return false
        }
    }

    /// The records for `worktrees`, from `cached` where nothing moved and from git otherwise.
    /// Worktrees git can't answer for are left out; ones whose repository has no default branch
    /// say so.
    static func records(_ worktrees: [LinkedWorktree], cached: [String: LandingRecord], run: Run) -> [String: LandingRecord] {
        let groups = Dictionary(grouping: worktrees, by: \.repoPath).sorted { $0.key < $1.key }
        var repositories = concurrentMap(groups) { repoPath, worktrees in repository(repoPath, worktrees, run: run) }

        // Only commits Corral hasn't compared with these branches yet are asked about again.
        struct Question: Hashable { var repository: Int; var head: String }
        var questions = Set<Question>()
        for (index, repository) in repositories.enumerated() {
            guard let repository else { continue }
            let targets = repository.targets.map(\.commit)
            for (path, head) in repository.heads where !targets.isEmpty && cached[path].map({ $0.head != head || $0.targets != targets }) ?? true {
                questions.insert(Question(repository: index, head: head))
            }
        }
        for index in Set(questions.map(\.repository)) {
            guard let path = repositories[index]?.path, let drivers = drivers(path, run: run) else {
                repositories[index] = nil
                continue
            }
            repositories[index]?.drivers = drivers
        }
        let asked = Array(questions).filter { repositories[$0.repository] != nil }
        // One folder per repository for the objects a trial merge writes, so the repository
        // itself is left as it was.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("corral-landing-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let answers = concurrentMap(asked) { [repositories] question -> Landing? in
            guard let repository = repositories[question.repository] else { return nil }
            return landing(of: question.head, in: repository, scratch: scratch + "/\(question.repository)", run: run)
        }
        var found: [Question: Landing] = [:]
        for (question, answer) in zip(asked, answers) { found[question] = answer }

        var records: [String: LandingRecord] = [:]
        for (index, repository) in repositories.enumerated() {
            guard let repository else { continue }
            let targets = repository.targets.map(\.commit)
            for (path, head) in repository.heads {
                if targets.isEmpty {
                    records[path] = LandingRecord(head: head, targets: [], landing: .noBase)
                } else if let record = cached[path], record.head == head, record.targets == targets {
                    records[path] = record
                } else if let landing = found[Question(repository: index, head: head)] {
                    records[path] = LandingRecord(head: head, targets: targets, landing: landing)
                }
            }
        }
        return records
    }

    /// The commits `worktrees` are on and the branches to compare them with: two git calls, or
    /// a few more when the default branch isn't called main or master. Nil when git didn't answer.
    static func repository(_ path: String, _ worktrees: [LinkedWorktree], run: Run) -> Repository? {
        guard let first = worktrees.first,
              let listed = run(path, ["worktree", "list", "--porcelain", "-z"], [:]), listed.status == 0,
              let targets = targets(path, checkedOut: linkedBranches(inPorcelain: listed.output), run: run)
        else { return nil }
        let commits = heads(inPorcelain: listed.output)
        // Only when some path goes through a symlink, which git resolves.
        lazy var resolved = Dictionary(commits.map { (WorktreeCatalog.resolved($0.key), $0.value) }, uniquingKeysWith: { first, _ in first })
        var heads: [String: String] = [:]
        for worktree in worktrees {
            if let head = commits[worktree.path] ?? resolved[WorktreeCatalog.resolved(worktree.path)] {
                heads[worktree.path] = head
            }
        }
        // The repository's git directory, from the worktree's entry in it.
        let objects = Paths.parent(Paths.parent(first.adminDir)) + "/objects"
        return Repository(path: path, objects: objects, heads: heads, targets: targets)
    }

    /// The settings that name a repository's merge drivers. Nil when git didn't answer.
    static func drivers(_ path: String, run: Run) -> [String]? {
        // Exits 1 when there are none.
        guard let result = run(path, ["config", "--name-only", "-z", "--get-regexp", #"^merge\..*\.driver$"#], [:]), result.status <= 1 else { return nil }
        return Set(result.output.split(separator: "\0").map(String.init)).sorted()
    }

    /// Each worktree's commit, by path, from `git worktree list --porcelain -z`. Worktrees
    /// without a commit yet are left out.
    static func heads(inPorcelain output: String) -> [String: String] {
        var heads: [String: String] = [:]
        var path: String?
        for field in output.split(separator: "\0", omittingEmptySubsequences: false) {
            if field.isEmpty {
                path = nil
            } else if field.hasPrefix("worktree ") {
                path = String(field.dropFirst("worktree ".count))
            } else if field.hasPrefix("HEAD "), let path {
                let head = String(field.dropFirst("HEAD ".count))
                if WorktreeGit.isCommitID(head), head.contains(where: { $0 != "0" }) { heads[path] = head }
            }
        }
        return heads
    }

    /// The branches the linked worktrees have checked out: every one but the first listed, which
    /// is the main checkout's.
    static func linkedBranches(inPorcelain output: String) -> Set<String> {
        var worktrees = 0
        var branches = Set<String>()
        for field in output.split(separator: "\0") {
            if field.hasPrefix("worktree ") {
                worktrees += 1
            } else if worktrees > 1, field.hasPrefix("branch ") {
                branches.insert(String(field.dropFirst("branch ".count)))
            }
        }
        return branches
    }

    /// The default branch, local first: the branch origin/HEAD names, both the local one and
    /// the remote's; without origin/HEAD, main, or else master, or else the branch git is set
    /// to start repositories on, or else the only local branch, unless it's a linked worktree's
    /// (`checkedOut`), which would be comparing it with itself. Empty when there's none. Nil
    /// when git didn't answer.
    static func targets(_ repoPath: String, checkedOut: Set<String> = [], run: Run) -> [Target]? {
        func refs(_ patterns: [String]) -> [String: (commit: String, tree: String, symref: String)]? {
            guard let result = run(repoPath, ["for-each-ref", "--format=%(refname)%00%(objectname)%00%(tree)%00%(symref)"] + patterns, [:]),
                  result.status == 0
            else { return nil }
            var found: [String: (commit: String, tree: String, symref: String)] = [:]
            for line in result.output.split(separator: "\n") {
                let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
                // A tag or a tree has no tree of its own to compare with.
                guard fields.count == 4, WorktreeGit.isCommitID(fields[1]), WorktreeGit.isCommitID(fields[2]) else { continue }
                found[fields[0]] = (fields[1], fields[2], fields[3])
            }
            return found
        }
        let remoteHead = "refs/remotes/origin/HEAD"
        guard var found = refs([remoteHead] + ["main", "master"].flatMap { ["refs/heads/" + $0, "refs/remotes/origin/" + $0] }) else { return nil }
        let name: String
        if let symref = found[remoteHead]?.symref, symref.hasPrefix("refs/remotes/origin/") {
            name = String(symref.dropFirst("refs/remotes/origin/".count))
            if !["main", "master"].contains(name) {
                guard let more = refs(["refs/heads/" + name, symref]) else { return nil }
                found.merge(more) { $1 }
            }
        } else if let first = ["main", "master"].first(where: { found["refs/heads/" + $0] != nil || found["refs/remotes/origin/" + $0] != nil }) {
            name = first
        } else {
            // Exits 1 when it isn't set.
            guard let configured = run(repoPath, ["config", "--get", "init.defaultBranch"], [:]), configured.status <= 1 else { return nil }
            let initial = configured.output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let named = initial.isEmpty ? [:] : refs(["refs/heads/" + initial, "refs/remotes/origin/" + initial]) else { return nil }
            if !named.isEmpty {
                name = initial
                found.merge(named) { $1 }
            } else {
                guard let local = refs(["refs/heads"]) else { return nil }
                guard local.count == 1, let only = local.first, !checkedOut.contains(only.key) else { return [] }
                name = String(only.key.dropFirst("refs/heads/".count))
                found.merge(local) { $1 }
            }
        }
        var targets: [Target] = []
        for (ref, label) in [("refs/heads/" + name, name), ("refs/remotes/origin/" + name, "origin/" + name)] {
            guard let target = found[ref], !targets.contains(where: { $0.commit == target.commit }) else { continue }
            targets.append(Target(name: label, commit: target.commit, tree: target.tree))
        }
        return targets
    }

    /// Where `head` stands against the repository's targets. Landed when the target has every
    /// commit, or when merging it into the target would add nothing, as after a squash or a
    /// rebase; landed in any target is landed. Nil when git didn't answer.
    static func landing(of head: String, in repository: Repository, scratch: String, run: Run) -> Landing? {
        var open: Landing?
        for target in repository.targets {
            if head == target.commit { return .landed(into: target.name) }
            guard let counted = run(repository.path, ["rev-list", "--count", target.commit + ".." + head], [:]), counted.status == 0,
                  let commits = Int(counted.output.trimmingCharacters(in: .whitespacesAndNewlines))
            else { continue }
            if commits == 0 || mergesToNothing(head, into: target, in: repository, scratch: scratch, run: run) {
                return .landed(into: target.name)
            }
            if open == nil { open = .open(commits: commits, base: target.name) }
        }
        return open
    }

    /// Whether merging `head` into the target leaves the target's tree as it is. The merge
    /// writes its objects to `scratch`, reading the repository's own through it, so the
    /// repository gains nothing from being looked at.
    static func mergesToNothing(_ head: String, into target: Target, in repository: Repository, scratch: String, run: Run) -> Bool {
        try? FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        var environment = ["GIT_OBJECT_DIRECTORY": scratch, "GIT_ALTERNATE_OBJECT_DIRECTORIES": quoted(repository.objects)]
        // A driver like merge=ours can drop what the branch changed, which would pass for having
        // it. With every driver failing, a file that needs one counts as different.
        if !repository.drivers.isEmpty { environment["GIT_CONFIG_COUNT"] = String(repository.drivers.count) }
        for (index, driver) in repository.drivers.enumerated() {
            environment["GIT_CONFIG_KEY_\(index)"] = driver
            environment["GIT_CONFIG_VALUE_\(index)"] = "false"
        }
        guard let merged = run(repository.path, ["merge-tree", "--write-tree", "--no-messages", target.commit, head], environment),
              merged.status == 0
        else { return false }
        return merged.output.split(separator: "\n").first.map(String.init) == target.tree
    }

    /// A path for GIT_ALTERNATE_OBJECT_DIRECTORIES, which splits on colons unless it's quoted.
    static func quoted(_ path: String) -> String {
        guard path.contains(":") || path.hasPrefix("\"") else { return path }
        return "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// `transform` over `items`, several at once, in order.
    static func concurrentMap<T: Sendable, U: Sendable>(_ items: [T], _ transform: @Sendable (T) -> U?) -> [U?] {
        nonisolated(unsafe) let results = UnsafeMutableBufferPointer<U?>.allocate(capacity: items.count)
        results.initialize(repeating: nil)
        defer {
            results.deinitialize()
            results.deallocate()
        }
        DispatchQueue.concurrentPerform(iterations: items.count) { index in results[index] = transform(items[index]) }
        return Array(results)
    }
}
