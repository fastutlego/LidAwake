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

    private func visudo(_ text: String) throws -> (status: Int32, stderr: String)? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lidawake-sudoers-\(UUID().uuidString)")
        try text.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }
        return runProcess("/usr/sbin/visudo", ["-cf", url.path], timeout: 10).map { ($0.status, $0.stderr) }
    }

    private func permissionProblem(_ r: (status: Int32, stderr: String)?) -> Bool {
        guard let r else { return true }
        let e = r.stderr.lowercased()
        return e.contains("permission denied") || e.contains("must be root") || e.contains("operation not permitted")
    }

    @Test func sudoersPassesVisudo() throws {
        let r = try visudo(InstallFiles.sudoers(user: "hasung.jung"))
        if permissionProblem(r) {
            withKnownIssue("visudo needs privileges here") { #expect(r?.status == 0) }
        } else {
            #expect(r?.status == 0)
        }
    }

    @Test func sudoersMalformedFailsVisudo() throws {
        let r = try visudo("x ALL=(root NOPASSWD\n")
        if permissionProblem(r) {
            withKnownIssue("visudo needs privileges here") { #expect(r?.status != 0 && r != nil) }
        } else {
            #expect(r?.status != 0)
        }
    }

    @Test func plistsAreValid() throws {
        let w = try #require(try PropertyListSerialization.propertyList(
            from: Data(InstallFiles.watchdogPlist(cliPath: "/opt/bin/lidawake").utf8),
            format: nil) as? [String: Any])
        #expect(w["Label"] as? String == "com.fastutle.lidawake.watchdog")
        #expect(w["ProgramArguments"] as? [String] == ["/opt/bin/lidawake", "enforce"])
        #expect(w["StartInterval"] as? Int == InstallFiles.watchdogInterval)
        #expect(w["StartInterval"] as? Int == 20)
        #expect(w["RunAtLoad"] as? Bool == true)

        let b = try #require(try PropertyListSerialization.propertyList(
            from: Data(InstallFiles.bootResetPlist().utf8), format: nil) as? [String: Any])
        #expect(b["Label"] as? String == "com.fastutle.lidawake.bootreset")
        #expect(b["ProgramArguments"] as? [String] == ["/usr/bin/pmset", "-a", "disablesleep", "0"])
        #expect(b["RunAtLoad"] as? Bool == true)
        #expect((b["KeepAlive"] as? [String: Any])?["SuccessfulExit"] as? Bool == false)
        #expect(b["ThrottleInterval"] as? Int == 10)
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
        #expect(InstallFiles.hookEvents.count == 11)
        for e in InstallFiles.hookEvents { #expect(lidawakeCount(m, e) == 1) }
        let group = pre.first { ($0["matcher"] as? String) == "*" }
        #expect(group != nil)
        let stop = ((m["hooks"] as? [String: Any])?["Stop"] as? [[String: Any]])?.first
        #expect(stop?["matcher"] == nil)
        let h = (stop?["hooks"] as? [[String: Any]])?.first
        #expect(h?["command"] as? String == "'/opt/bin/lidawake' hook")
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
        for path in ["/Users/a b/lidawake", "/Users/o'brien/lidawake"] {
            let m = InstallFiles.mergeHooks(into: [:], cliPath: path)
            #expect(lidawakeCount(m, "Stop") == 1)
            #expect(NSDictionary(dictionary: InstallFiles.removeHooks(from: m)).isEqual(to: [:]))
        }
        #expect(InstallFiles.hookCommand(cliPath: "/a'b/lidawake") == "'/a'\\''b/lidawake' hook")
        #expect(InstallFiles.isLidAwakeHook(["command": "'/opt/bin/lidawake' hook --agent antigravity"]))
    }

    private func agyOriginal() -> [String: Any] {
        [
            "orca-status": [
                "PreInvocation": [["type": "command", "command": "orca.sh"]],
            ],
            "fastutle-pipeline": [
                "Stop": [["type": "command", "command": "pipeline.py"]],
            ],
        ]
    }

    @Test func mergeAntigravityHooksPreservesExistingAndIsIdempotent() {
        let m1 = InstallFiles.mergeAntigravityHooks(into: agyOriginal(), cliPath: "/opt/bin/lidawake")
        let m2 = InstallFiles.mergeAntigravityHooks(into: m1, cliPath: "/opt/bin/lidawake")
        #expect(NSDictionary(dictionary: m1).isEqual(to: m2))
        #expect(m1["orca-status"] != nil)
        #expect(m1["fastutle-pipeline"] != nil)

        let entry = m1[InstallFiles.antigravityHookKey] as? [String: Any]
        #expect(entry != nil)
        let expectedCmd = "'/opt/bin/lidawake' hook --agent antigravity"
        for ev in InstallFiles.antigravityFlatEvents {
            let handlers = entry?[ev] as? [[String: Any]]
            #expect(handlers?.count == 1)
            #expect(handlers?.first?["command"] as? String == expectedCmd)
            #expect(handlers?.first?["timeout"] as? Int == 5)
        }
        for ev in InstallFiles.antigravityMatcherEvents {
            let groups = entry?[ev] as? [[String: Any]]
            #expect(groups?.count == 1)
            #expect(groups?.first?["matcher"] as? String == "*")
            let handlers = groups?.first?["hooks"] as? [[String: Any]]
            #expect(handlers?.first?["command"] as? String == expectedCmd)
        }
    }

    @Test func removeAntigravityHooksRestoresOriginal() {
        for orig in [agyOriginal(), [:]] as [[String: Any]] {
            let merged = InstallFiles.mergeAntigravityHooks(into: orig, cliPath: "/Users/o'brien/lidawake")
            let removed = InstallFiles.removeAntigravityHooks(from: merged)
            #expect(NSDictionary(dictionary: removed).isEqual(to: orig))
        }
    }
}
