import Darwin
import Foundation

/// Runs the few commands Corral needs (git, xcode-select) without letting them ask anything or
/// contact a remote on their own, and gives up on them after a timeout.
enum Subprocess {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var found: String?
    nonisolated(unsafe) private static var lookedAt: Date?

    /// A real git, never /usr/bin/git: on a Mac without developer tools that one asks to
    /// install them. While there's none, it's looked for again at most once a minute, so
    /// installing the developer tools while Corral runs works.
    static var git: String? {
        lock.withLock {
            if let found { return found }
            if let lookedAt, Date().timeIntervalSince(lookedAt) < 60 { return nil }
            lookedAt = Date()
            let candidates = ["/opt/homebrew/bin/git", "/usr/local/bin/git"] + (developerDirectory.map { [$0 + "/usr/bin/git"] } ?? [])
            found = candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
            return found
        }
    }

    /// What a git hook or a direnv shell can set to point git at another repository than the
    /// one asked about. Everything else in the environment, like GIT_SSH_COMMAND, stays.
    static let repositoryVariables: Set<String> = [
        "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES",
        "GIT_NAMESPACE", "GIT_PREFIX", "GIT_CEILING_DIRECTORIES", "GIT_DISCOVERY_ACROSS_FILESYSTEM", "GIT_QUARANTINE_PATH",
    ]

    private static var developerDirectory: String? {
        let output = run("/usr/bin/xcode-select", ["-p"], timeout: 5)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return output?.isEmpty == false ? output : nil
    }

    /// Runs a command without letting git or a credential manager ask anything, and gives up
    /// after `timeout`. Returns standard output when it exits cleanly. `environment` is added on
    /// top, and is the only way a repository variable like GIT_INDEX_FILE gets through.
    static func run(
        _ path: String, _ arguments: [String], input: String? = nil, environment: [String: String] = [:], timeout: TimeInterval
    ) -> String? {
        guard let (status, output) = runStatus(path, arguments, input: input, environment: environment, timeout: timeout), status == 0 else { return nil }
        return output
    }

    /// Like `run`, with the exit status, for commands whose status is the answer
    /// (`git symbolic-ref -q` exits 1 for a detached HEAD). Nil when it couldn't run or timed out.
    static func runStatus(
        _ path: String, _ arguments: [String], input: String? = nil, environment: [String: String] = [:], timeout: TimeInterval
    ) -> (status: Int32, output: String)? {
        runData(path, arguments, input: input.map { Data($0.utf8) }, environment: environment, timeout: timeout)
            .map { ($0.status, String(decoding: $0.output, as: UTF8.self)) }
    }

    /// Like `runStatus`, for output that isn't text. With `output`, what it writes goes straight
    /// into that file instead. What it complains about is only read when `withErrors` asks for
    /// it. `grace` is how long to wait, once it has exited, for everything it started to let go
    /// of its output: past that there's no telling whether all of it arrived, so it counts as no
    /// answer.
    static func runData(
        _ path: String, _ arguments: [String], input: Data? = nil, output: FileHandle? = nil, withErrors: Bool = false,
        environment extra: [String: String] = [:], timeout: TimeInterval, grace: TimeInterval = 5
    ) -> (status: Int32, output: Data, errors: Data)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment.filter { !repositoryVariables.contains($0.key) }
        // Looking at a partial clone never fetches what it's missing. Making a worktree again may.
        environment["GIT_NO_LAZY_FETCH"] = "1"
        environment.merge(extra) { $1 }
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_ASKPASS"] = "/usr/bin/false"
        environment["SSH_ASKPASS"] = "/usr/bin/false"
        environment["GCM_INTERACTIVE"] = "never"
        // Looking at a repo shouldn't change it: git status otherwise rewrites the index.
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        process.environment = environment
        // As low a priority as the caller's, so git asked about a worktree measured in the
        // background doesn't run ahead of it; but no lower than utility, where it would often
        // run out of time on a busy Mac and leave the worktree unchecked.
        let caller = Thread.current.qualityOfService
        process.qualityOfService = caller == .background ? .utility : caller
        let pipe = output == nil ? Pipe() : nil
        if let output { process.standardOutput = output } else { process.standardOutput = pipe }
        let errors = withErrors ? Pipe() : nil
        if let errors { process.standardError = errors } else { process.standardError = FileHandle.nullDevice }
        let stdin = input.map { _ in Pipe() }
        process.standardInput = stdin ?? FileHandle.nullDevice
        // Told the moment it exits, rather than looking every so often.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return nil }
        if let stdin, let input {
            // Written while it runs, without SIGPIPE if it exits before reading it all.
            let handle = stdin.fileHandleForWriting
            _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
            Thread.detachNewThread {
                try? handle.write(contentsOf: input)
                try? handle.close()
            }
        }
        let readers = (output: pipe.map { Reader($0) }, errors: errors.map { Reader($0) })
        defer {
            readers.output?.stop()
            readers.errors?.stop()
        }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            // Gone before this returns, so whoever tidies up after it isn't racing it.
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 2)
            }
            return nil
        }
        guard let written = readers.output.map({ $0.finish(within: grace) }) ?? Data(),
              let complaints = readers.errors.map({ $0.finish(within: grace) }) ?? Data()
        else { return nil }
        return (process.terminationStatus, written, complaints)
    }

    /// Reads what a command writes while it runs, so a full pipe can never stall it. On a thread
    /// of its own: the caller blocks until it's done, and callers running many at once (a check
    /// of every worktree) can fill Dispatch's pool, where a reader would wait for a free thread
    /// forever. A process the command left behind can keep the pipe open, so it stops when told to.
    private final class Reader: @unchecked Sendable {
        private let pipe: Pipe
        private let lock = NSLock()
        private var stopped = false
        private var data = Data()
        private var failed = false
        private let ended = DispatchSemaphore(value: 0)

        init(_ pipe: Pipe) {
            self.pipe = pipe
            Thread.detachNewThread { self.read() }
        }

        /// Everything it wrote, or nil if the end didn't come in time.
        func finish(within grace: TimeInterval) -> Data? {
            guard ended.wait(timeout: .now() + grace) == .success, !failed else { return nil }
            return data
        }

        func stop() { lock.withLock { stopped = true } }

        private func read() {
            let file = pipe.fileHandleForReading.fileDescriptor
            var buffer = [UInt8](repeating: 0, count: 64 << 10)
            while !lock.withLock({ stopped }) {
                var waiting = pollfd(fd: file, events: Int16(POLLIN), revents: 0)
                let ready = poll(&waiting, 1, 500)
                if ready == 0 || (ready < 0 && errno == EINTR) { continue }
                let count = ready < 0 ? -1 : Darwin.read(file, &buffer, buffer.count)
                if count > 0 {
                    data.append(contentsOf: buffer[..<count])
                } else if count == 0 || errno != EINTR {
                    failed = count < 0
                    ended.signal()
                    return
                }
            }
        }
    }
}
