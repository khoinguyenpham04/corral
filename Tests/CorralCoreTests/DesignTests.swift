import Foundation
import Testing

/// The design rules in docs/DEVELOPING.md that a machine can check, held against the source of
/// everything people see: the panel, the app around it and the command line.
struct DesignTests {
    static let sources: [(name: String, text: String)] = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return ["CorralUI", "Corral", "CorralCLI"].flatMap { target in
            let folder = root.appendingPathComponent("Sources/\(target)")
            return ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".swift") }.sorted().map {
                ("\(target)/\($0)", (try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8)) ?? "")
            }
        }
    }()

    /// Lines of code that match, as "file:line: code". Comments don't count.
    private func lines(matching pattern: String, except allowed: Set<String> = []) throws -> [String] {
        let regex = try Regex(pattern)
        return Self.sources.filter { !allowed.contains($0.name) }.flatMap { name, text in
            text.split(separator: "\n", omittingEmptySubsequences: false).enumerated().compactMap { index, line in
                let code = line.trimmingCharacters(in: .whitespaces)
                return !code.hasPrefix("//") && code.firstMatch(of: regex) != nil ? "\(name):\(index + 1): \(code)" : nil
            }
        }
    }

    @Test func findsTheSource() {
        #expect(Self.sources.count > 25)
        #expect(Self.sources.allSatisfy { !$0.text.isEmpty })
    }

    /// `word · word`, `a | b` and dashes between words: a row or a second line instead.
    @Test func neverJoinsWordsWithSeparators() throws {
        #expect(try lines(matching: #""[^"]*( [·•|—–/] )[^"]*""#) == [])
        #expect(try lines(matching: #"joined\(separator: "\s*[·•|—–/]"#) == [])
    }

    /// Plain words: no slogans' contrasts, and no apologies or cheering.
    @Test func writesPlainly() throws {
        #expect(try lines(matching: #""[^"]*(, not |Oops|[Ss]orry|[Pp]lease|[Ss]uccessfully|!")"#) == [])
    }

    /// It’s, like the “quotes” around names, in every string people read.
    @Test func setsApostrophesLikeQuotes() throws {
        #expect(try lines(matching: #""[^"]*[A-Za-z]'(s|t|re|ll|ve|d|m)\b"#) == [])
    }

    /// Flat colour only, as the sky's pixels are too, no sparkles, and nothing set in capitals.
    @Test func decoratesNothing() throws {
        #expect(try lines(matching: #"(Linear|Radial|Angular|Elliptical|Mesh)Gradient|\.blur\(|\.repeatForever|sparkle(s)?""#) == [])
        #expect(try lines(matching: #"textCase\(\.uppercase\)|[sS]mallCaps"#) == [])
    }

    /// Monospace is for what a machine reads, which is only ever a port.
    @Test func keepsMonospaceForPorts() throws {
        #expect(try lines(matching: #"design: \.monospaced|\.monospaced\(\)"#, except: ["CorralUI/Theme.swift"]) == [])
    }
}
