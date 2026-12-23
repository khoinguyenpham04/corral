import Foundation

/// What Claude Code called the session that worked in a folder, for naming idle worktrees.
/// Claude Code keeps each folder's transcripts in `~/.claude/projects/<slug>`, where the slug is
/// the folder's path with every character other than a letter or digit turned into "-". A
/// transcript notes the session's title as it goes: a `custom-title` line, an `agent-name`
/// line, and in older versions a `summary` line. The newest transcript with any of them names
/// the worktree, and a title someone set wins over the others. A side chat branched off a
/// session in the same folder ("btw: …") names it only when nothing else does.
///
/// A folder's name can be used again, by a later worktree or, since the slug drops punctuation,
/// by another one ("app-v1.2" and "app-v1-2"). So a transcript last written before the worktree
/// was made is someone else's, and so is one that says it worked in other folders only.
///
/// Transcripts run to many megabytes, so only the first and last 64 KB of each are read, and
/// what a file said is kept until it changes.
final class WorktreeTitles: @unchecked Sendable {
    /// What one transcript says about itself.
    struct Transcript: Equatable {
        var title: String?
        /// The session it was branched off, when it starts with another session's history.
        var branchedFrom: String?
        /// The folders it says it worked in, as far as its two ends show.
        var folders = Set<String>()
        /// `folders` has where it started, so what's missing from it isn't just unread.
        var knowsStart = false

        /// Whether it's about the worktree at `path`, as far as it says.
        func isAbout(_ path: String) -> Bool {
            if folders.isEmpty || folders.contains(where: { Paths.contains(path, $0) }) { return true }
            guard !knowsStart else { return false }
            // Unread in between: only a folder that shares the slug is certainly another one.
            let slug = WorktreeTitles.slug(path)
            return !folders.contains { WorktreeTitles.slug($0) == slug || WorktreeTitles.slug($0).hasPrefix(slug + "-") }
        }
    }

    private let projects: String
    private let lock = NSLock()
    private var cache: [String: (modified: Date, transcript: Transcript)] = [:]
    /// How much of each end of a transcript is read.
    static let window = 64 * 1024
    /// How many transcripts are tried, newest first, before giving up on a folder.
    static let tries = 5

    init(home: String = Paths.home) {
        projects = home + "/.claude/projects"
    }

    /// The title of the newest session in this worktree that has one, or nil.
    func title(for worktree: LinkedWorktree) -> String? {
        title(for: worktree.path, since: Self.made(worktree.adminDir))
    }

    /// When git made its entry for the worktree, which it does with the worktree.
    static func made(_ adminDir: String) -> Date? {
        var status = stat()
        guard stat(adminDir, &status) == 0, status.st_birthtimespec.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(status.st_birthtimespec.tv_sec))
    }

    /// The title of the newest session in the folder that has one, leaving out sessions last
    /// written before `since`.
    func title(for path: String, since: Date? = nil) -> String? {
        let folder = projects + "/" + Self.slug(path)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        let sessions = Set(names.filter { $0.hasSuffix(".jsonl") }.map { String($0.dropLast(6)) })
        let transcripts = sessions.compactMap { session -> (path: String, modified: Date)? in
            let file = folder + "/" + session + ".jsonl"
            guard let modified = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date else { return nil }
            if let since, modified < since { return nil }
            return (file, modified)
        }
        var branch: String?
        for file in transcripts.sorted(by: { $0.modified > $1.modified }).prefix(Self.tries) {
            let transcript = transcript(file.path, modified: file.modified)
            guard transcript.isAbout(path), let title = transcript.title else { continue }
            if let parent = transcript.branchedFrom, sessions.contains(parent) {
                branch = branch ?? title
                continue
            }
            return title
        }
        return branch
    }

    private func transcript(_ file: String, modified: Date) -> Transcript {
        if let cached = lock.withLock({ cache[file] }), cached.modified == modified { return cached.transcript }
        let transcript = Self.read(file)
        lock.withLock { cache[file] = (modified, transcript) }
        return transcript
    }

    /// "/Users/me/app/.claude/worktrees/x" → "-Users-me-app--claude-worktrees-x".
    static func slug(_ path: String) -> String {
        String(path.unicodeScalars.map { scalar -> Character in
            scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) ? Character(scalar) : "-"
        })
    }

    /// Reads the start of a transcript, for the session its history begins with, and the end,
    /// where the latest title is. The start's title counts too when the end has no title
    /// someone set.
    static func read(_ file: String) -> Transcript {
        guard let handle = FileHandle(forReadingAtPath: file), let size = try? handle.seekToEnd() else { return Transcript() }
        defer { try? handle.close() }
        let window = UInt64(Self.window)
        let whole = size <= 2 * window
        try? handle.seek(toOffset: 0)
        let head = handle.readData(ofLength: Int(whole ? size : window))
        let own = String(Paths.name(file).dropLast(6))
        let session = firstSession(in: head)
        let start = folders(in: head)
        var transcript = Transcript(branchedFrom: session == own ? nil : session, folders: start, knowsStart: whole || !start.isEmpty)
        if whole {
            transcript.title = best(in: head, cutStart: false)?.title
            return transcript
        }
        // One byte more than the window, to tell whether it starts at the start of a line.
        try? handle.seek(toOffset: size - window - 1)
        let tail = handle.readData(ofLength: Int(window) + 1)
        transcript.folders.formUnion(folders(in: tail))
        let latest = best(in: tail, cutStart: true)
        let first = latest?.rank == 0 ? nil : best(in: head, cutStart: false)
        // The end is newer, so it wins a tie.
        switch (latest, first) {
        case let (latest?, first?): transcript.title = first.rank < latest.rank ? first.title : latest.title
        case let (latest, first): transcript.title = (latest ?? first)?.title
        }
        return transcript
    }

    private static let folderKey = Data(#""cwd":""#.utf8)

    /// Every folder a stretch of a transcript says it was in. Inside a message's text the
    /// quotes are escaped, so only the transcript's own `cwd` fields match.
    static func folders(in data: Data) -> Set<String> {
        var found = Set<String>()
        var rest = data[...]
        while let key = rest.range(of: folderKey) {
            rest = rest[key.upperBound...]
            guard let end = rest.firstIndex(of: UInt8(ascii: "\"")) else { break }
            let folder = String(decoding: rest[..<end], as: UTF8.self)
            // One with an escape in it, like a quote, is rare and says nothing here.
            if folder.hasPrefix("/"), !folder.contains("\\") { found.insert(folder) }
            rest = rest[end...]
        }
        return found
    }

    /// The session id on a transcript's first line.
    static func firstSession(in data: Data) -> String? {
        guard let newline = data.firstIndex(of: UInt8(ascii: "\n")),
              let object = try? JSONSerialization.jsonObject(with: data[data.startIndex..<newline]) as? [String: Any]
        else { return nil }
        return object["sessionId"] as? String
    }

    /// The best title in a stretch of a transcript: the latest custom title (rank 0), else the
    /// latest agent name (1), else the latest summary (2). When the stretch was cut from the
    /// middle of the file, whatever comes before its first line break is part of an earlier
    /// line and is skipped; a line cut off at the end doesn't parse and is skipped too.
    static func best(in data: Data, cutStart: Bool) -> (rank: Int, title: String)? {
        var lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        if cutStart, !lines.isEmpty { lines.removeFirst() }
        var found: (rank: Int, title: String)?
        for line in lines.reversed() {
            guard let rank = rank(of: line), rank < (found?.rank ?? kinds.count) else { continue }
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  object["type"] as? String == kinds[rank].type,
                  let text = (object[kinds[rank].key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
            else { continue }
            found = (rank, text)
            if rank == 0 { break }
        }
        return found
    }

    /// The lines that carry a title, best first, and the field that holds it.
    private static let kinds = [("custom-title", "customTitle"), ("agent-name", "agentName"), ("summary", "summary")].map { (type: $0.0, key: $0.1) }

    private static let markers = kinds.map { Data("\"type\":\"\($0.type)\"".utf8) }

    /// Which kind of title line this is, without parsing every line of tool output.
    private static func rank(of line: Data) -> Int? {
        markers.firstIndex { line.range(of: $0) != nil }
    }
}
