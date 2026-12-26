@testable import Bridge
import Foundation
import Shared
import Testing

/// Text from a cloned repository in commands Bridge writes: the shell has to read back exactly the text.
@Suite struct ShellQuotingTests {
    @Test(arguments: [
        "", "plain/path-1.0_x", "with space", "it's", "a;b", "$HOME", "`id`", "æøå", "line\nbreak",
        // A letter that joins with the character after it, and a quote with an accent on it.
        "\u{0D4E};echo injected", "\u{0D4E}$HOME", "\u{0D4E} b", "a'\u{0301};echo injected", "\u{0D4E}'x",
    ])
    func comesBackAsOneWord(text: String) {
        for quoted in [DevWorkspace.quoted(text), DevWorkspace.alwaysQuoted(text)] {
            let result = Subprocess.run("/bin/sh", ["-c", "printf '%s|' \(quoted)"], in: "/", environment: nil, timeout: 10)
            // Scalar by scalar, so nothing hides in a joined character; decomposed, as `Process` hands
            // its arguments on that way.
            #expect(Array(result.stdout.decomposedStringWithCanonicalMapping.unicodeScalars)
                == Array((text + "|").decomposedStringWithCanonicalMapping.unicodeScalars))
        }
    }

    @Test func plainTextIsLeftAsItIs() {
        #expect(DevWorkspace.quoted("src/app-1.0") == "src/app-1.0")
    }
}

/// An update is installed only when it's signed by the same team.
@Suite struct UpdateSignatureTests {
    private func signedCopy(identifier: String) throws -> URL {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("BridgeTests-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/echo"), to: copy)
        let sign = Subprocess.run("/usr/bin/codesign", ["-f", "-s", "-", "-i", identifier, copy.path], in: "/", environment: nil, timeout: 30)
        #expect(sign.succeeded)
        return copy
    }

    @Test func aTeamNamedInTheIdentifierIsNotBelieved() throws {
        let fake = try signedCopy(identifier: "com.example.app\nTeamIdentifier=ABCDE12345")
        defer { try? FileManager.default.removeItem(at: fake) }
        #expect(!AppUpdate.isSigned(fake, byTeam: "ABCDE12345", identifier: "com.example.app"))
    }

    @Test func anAdHocSignatureIsNotEnough() throws {
        let fake = try signedCopy(identifier: "com.example.app")
        defer { try? FileManager.default.removeItem(at: fake) }
        #expect(!AppUpdate.isSigned(fake, byTeam: "ABCDE12345", identifier: "com.example.app"))
    }
}
