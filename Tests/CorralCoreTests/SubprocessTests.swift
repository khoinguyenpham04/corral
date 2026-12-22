@testable import CorralCore
import Foundation
import Testing

struct SubprocessTests {
    @Test func givesUpAfterItsTimeout() {
        let start = Date()
        #expect(Subprocess.run("/bin/sleep", ["5"], timeout: 0.3) == nil)
        #expect(Date().timeIntervalSince(start) < 2)
    }

    /// Something a command leaves running can hold its output open for good. That's no answer,
    /// and no reason to wait for it.
    @Test func doesntWaitForWhatACommandLeftRunning() {
        let start = Date()
        #expect(Subprocess.runData("/bin/sh", ["-c", "sleep 20 & echo hi"], timeout: 10, grace: 0.3) == nil)
        #expect(Date().timeIntervalSince(start) < 5)
        #expect(Subprocess.run("/bin/sh", ["-c", "echo hi"], timeout: 10) == "hi\n")
    }

    /// A command that ignores being asked to stop is gone by the time it has given up on it.
    @Test func stopsWhatWontStop() {
        let start = Date()
        #expect(Subprocess.run("/bin/sh", ["-c", "trap '' TERM; while :; do :; done"], timeout: 0.3) == nil)
        #expect(Date().timeIntervalSince(start) < 6)
    }

    @Test func keepsBinaryOutputAsItIs() throws {
        let sandbox = try Sandbox()
        let bytes = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try bytes.write(to: URL(fileURLWithPath: sandbox.root + "/in"))
        #expect(Subprocess.runData("/bin/cat", [sandbox.root + "/in"], timeout: 10)?.output == bytes)
        #expect(Subprocess.runData("/bin/cat", [], input: bytes, timeout: 10)?.output == bytes)
        #expect(FileManager.default.createFile(atPath: sandbox.root + "/out", contents: nil))
        let file = try #require(FileHandle(forWritingAtPath: sandbox.root + "/out"))
        #expect(Subprocess.runData("/bin/cat", [sandbox.root + "/in"], output: file, timeout: 10)?.status == 0)
        try file.close()
        #expect(try Data(contentsOf: URL(fileURLWithPath: sandbox.root + "/out")) == bytes)
    }

    /// Looking never makes git fetch what a partial clone left out; making a worktree again may.
    @Test func lookingStaysOffline() {
        #expect(Subprocess.run("/usr/bin/printenv", ["GIT_NO_LAZY_FETCH"], timeout: 10) == "1\n")
        #expect(Subprocess.run("/usr/bin/printenv", ["GIT_NO_LAZY_FETCH"], environment: ["GIT_NO_LAZY_FETCH": "0"], timeout: 10) == "0\n")
    }
}
