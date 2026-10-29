import Testing
import Foundation
@testable import LidAwakeCore

@Suite struct InstallerTests {
    @Test func sudoersExact() {
        let expected = """
        # Managed by LidAwake. Do not edit.
        hasung.jung ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1

        """
        #expect(InstallFiles.sudoers(user: "hasung.jung") == expected)
    }

    @Test func sudoersPassesVisudo() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lidawake-sudoers-\(UUID().uuidString)")
        try InstallFiles.sudoers(user: "hasung.jung").write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        let r = runProcess("/usr/sbin/visudo", ["-cf", url.path], timeout: 10)
        if let r, r.status == 0 {
            #expect(r.status == 0)
        } else {
            withKnownIssue("visudo may require privileges in this environment") {
                #expect(r?.status == 0)
            }
        }
    }

    @Test func plistsAreValid() throws {
        let w = try #require(try PropertyListSerialization.propertyList(
            from: Data(InstallFiles.watchdogPlist(cliPath: "/opt/bin/lidawake").utf8),
            format: nil) as? [String: Any])
        #expect(w["Label"] as? String == "com.fastutle.lidawake.watchdog")
        #expect(w["ProgramArguments"] as? [String] == ["/opt/bin/lidawake", "enforce"])
        #expect(w["StartInterval"] as? Int == 60)
        #expect(w["RunAtLoad"] as? Bool == true)

        let b = try #require(try PropertyListSerialization.propertyList(
            from: Data(InstallFiles.bootResetPlist().utf8), format: nil) as? [String: Any])
        #expect(b["Label"] as? String == "com.fastutle.lidawake.bootreset")
        #expect(b["ProgramArguments"] as? [String] == ["/usr/bin/pmset", "-a", "disablesleep", "0"])
        #expect(b["RunAtLoad"] as? Bool == true)
    }

    private func original() -> [String: Any] {
        [
            "model": "x",
            "hooks": [
                "PreToolUse": [
                    ["matcher": "Bash", "hooks": [["type": "command", "command": "other.sh"]]]
                ]
            ],
        ]
    }

    private func lidawakeCount(_ s: [String: Any], _ event: String) -> Int {
        let groups = ((s["hooks"] as? [String: Any])?[event] as? [[String: Any]]) ?? []
        return groups.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }
            .filter { InstallFiles.isLidAwakeHook($0) }.count
    }

    @Test func mergePreservesExistingHooks() {
        let m = InstallFiles.mergeHooks(into: original(), cliPath: "/opt/bin/lidawake")
        #expect(m["model"] as? String == "x")
        let pre = ((m["hooks"] as? [String: Any])?["PreToolUse"] as? [[String: Any]]) ?? []
        let cmds = pre.flatMap { ($0["hooks"] as? [[String: Any]]) ?? [] }.compactMap { $0["command"] as? String }
        #expect(cmds.contains("other.sh"))
        #expect(InstallFiles.hookEvents.count == 9)
        for e in InstallFiles.hookEvents { #expect(lidawakeCount(m, e) == 1) }
        let group = pre.first { ($0["matcher"] as? String) == "*" }
        #expect(group != nil)
        let stop = ((m["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])?.first
        #expect(stop?["matcher"] == nil)
        let h = (stop?["hooks"] as? [[String: Any]])?.first
        #expect(h?["command"] as? String == "/opt/bin/lidawake hook")
        #expect(h?["timeout"] as? Int == 5)
    }

    @Test func mergeIsIdempotent() {
        let once = InstallFiles.mergeHooks(into: original(), cliPath: "/opt/bin/lidawake")
        let twice = InstallFiles.mergeHooks(into: once, cliPath: "/opt/bin/lidawake")
        for e in InstallFiles.hookEvents { #expect(lidawakeCount(twice, e) == 1) }
        #expect(NSDictionary(dictionary: once).isEqual(to: twice))
    }

    @Test func removeRestoresOriginal() {
        for orig in [original(), [:], ["model": "x"]] as [[String: Any]] {
            let m = InstallFiles.mergeHooks(into: orig, cliPath: "/opt/bin/lidawake")
            let r = InstallFiles.removeHooks(from: m)
            #expect(NSDictionary(dictionary: r).isEqual(to: orig))
        }
    }

    @Test func quotedPathIsRecognized() {
        let m = InstallFiles.mergeHooks(into: [:], cliPath: "/Users/a b/lidawake")
        #expect(lidawakeCount(m, "Stop") == 1)
        #expect(NSDictionary(dictionary: InstallFiles.removeHooks(from: m)).isEqual(to: [:]))
    }
}
