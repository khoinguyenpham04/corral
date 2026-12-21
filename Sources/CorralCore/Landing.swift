import Darwin
import Foundation

/// What Corral found out about a worktree's commit, kept until the commit or the default
/// branch moves.
public struct LandingRecord: Codable, Sendable, Hashable {
    /// The commit the worktree was on.
    public var head: String
    /// The commits of the branches it was compared with, local first.
    public var targets: [String]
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
        let command = ["-C", repoPath, "-c", "core.fsmonitor=false"] + arguments
        // Subprocess keeps git's repository variables out, so these go through env.
        if environment.isEmpty { return Subprocess.runStatus(git, command, timeout: 30) }
        let variables = environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        return Subprocess.runStatus("/usr/bin/env", variables + [git] + command, timeout: 30)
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
    }

    /// Where each worktree's commit stands, by path, reusing what `store` remembers while
    /// neither the commit nor the default branch has moved, and saving what's new.
    static func landings(_ worktrees: [LinkedWorktree], store: WorktreeStore, run: Run = git) -> [String: Landing] {
        let records = records(worktrees, cached: store.landings, run: run)
        store.saveLandings(records, checked: worktrees.map(\.path))
        return records.mapValues(\.landing)
    }

    /// The records for `worktrees`, from `cached` where nothing moved and from git otherwise.
    /// Worktrees git can't answer for, or whose repository has no default branch, are left out.
    static func records(_ worktrees: [LinkedWorktree], cached: [String: LandingRecord], run: Run) -> [String: LandingRecord] {
        let groups = Dictionary(grouping: worktrees, by: \.repoPath).sorted { $0.key < $1.key }
        let repositories = concurrentMap(groups) { repoPath, worktrees in repository(repoPath, worktrees, run: run) }

        // Only commits Corral hasn't compared with these branches yet are asked about again.
        struct Question: Hashable { var repository: Int; var head: String }
        var questions = Set<Question>()
        for (index, repository) in repositories.enumerated() {
            guard let repository else { continue }
            let targets = repository.targets.map(\.commit)
            for (path, head) in repository.heads where cached[path].map({ $0.head != head || $0.targets != targets }) ?? true {
                questions.insert(Question(repository: index, head: head))
            }
        }
        let asked = Array(questions)
        // One folder per repository for the objects a trial merge writes, so the repository
        // itself is left as it was.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("corral-landing-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let answers = concurrentMap(asked) { question -> Landing? in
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
                if let record = cached[path], record.head == head, record.targets == targets {
                    records[path] = record
                } else if let landing = found[Question(repository: index, head: head)] {
                    records[path] = LandingRecord(head: head, targets: targets, landing: landing)
                }
            }
        }
        return records
    }

    /// The commits `worktrees` are on and the branches to compare them with: two git calls.
    /// Nil when git didn't answer or the repository has no default branch.
    static func repository(_ path: String, _ worktrees: [LinkedWorktree], run: Run) -> Repository? {
        guard let first = worktrees.first,
              let listed = run(path, ["worktree", "list", "--porcelain", "-z"], [:]), listed.status == 0,
              let targets = targets(path, run: run), !targets.isEmpty
        else { return nil }
        let commits = heads(inPorcelain: listed.output)
        var heads: [String: String] = [:]
        for worktree in worktrees {
            if let head = commits[worktree.path] ?? commits.first(where: { WorktreeCatalog.same($0.key, worktree.path) })?.value {
                heads[worktree.path] = head
            }
        }
        // The repository's git directory, from the worktree's entry in it.
        let objects = Paths.parent(Paths.parent(first.adminDir)) + "/objects"
        return Repository(path: path, objects: objects, heads: heads, targets: targets)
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
                if isCommitID(head), head.contains(where: { $0 != "0" }) { heads[path] = head }
            }
        }
        return heads
    }

    /// The default branch, local first: the branch origin/HEAD names, both the local one and
    /// the remote's; without origin/HEAD, main, or else master. Empty when there's none.
    static func targets(_ repoPath: String, run: Run) -> [Target]? {
        func refs(_ patterns: [String]) -> [String: (commit: String, tree: String, symref: String)]? {
            guard let result = run(repoPath, ["for-each-ref", "--format=%(refname)%00%(objectname)%00%(tree)%00%(symref)"] + patterns, [:]),
                  result.status == 0
            else { return nil }
            var found: [String: (commit: String, tree: String, symref: String)] = [:]
            for line in result.output.split(separator: "\n") {
                let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
                // A tag or a tree has no tree of its own to compare with.
                guard fields.count == 4, isCommitID(fields[1]), isCommitID(fields[2]) else { continue }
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
            return []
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
        let environment = ["GIT_OBJECT_DIRECTORY": scratch, "GIT_ALTERNATE_OBJECT_DIRECTORIES": quoted(repository.objects)]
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

    static func isCommitID(_ text: String) -> Bool {
        [40, 64].contains(text.count) && text.allSatisfy(\.isHexDigit)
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
