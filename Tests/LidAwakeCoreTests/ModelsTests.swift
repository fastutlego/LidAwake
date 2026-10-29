import Testing
import Foundation
@testable import LidAwakeCore

@Suite struct ModelsTests {
    @Test func configDefaults() {
        let c = Config.default
        #expect(c.staleNoTool == 900)
        #expect(c.staleWithTool == 3600)
        #expect(c.stopGrace == 300)
        #expect(c.maxOnBattery == 7200)
        #expect(c.maxOnAC == 28800)
        #expect(c.batteryFloorPercent == 10)
    }

    private func tempFile(_ contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lidawake-\(UUID().uuidString).json")
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func configPartialFileKeepsDefaults() throws {
        let url = try tempFile(#"{"batteryFloorPercent": 15}"#)
        defer { try? FileManager.default.removeItem(at: url) }
        let c = Config.load(from: url)
        #expect(c.batteryFloorPercent == 15)
        #expect(c.staleNoTool == 900)
    }

    @Test func configCorruptFileIsDefault() throws {
        let url = try tempFile("not json")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(Config.load(from: url) == .default)
    }

    @Test func configMissingFileIsDefault() {
        let url = URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).json")
        #expect(Config.load(from: url) == .default)
    }

    @Test func stateRoundTrip() throws {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        var s = State()
        s.leases["s1"] = Lease(session: "s1", agent: "claude", startedAt: t, lastSeen: t,
                               runningTools: ["tool1": t], graceSince: t)
        s.awakeSince = t
        s.lastRelease = ReleaseRecord(reason: .stale, at: t)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let back = try dec.decode(State.self, from: enc.encode(s))
        #expect(back == s)
    }

    @Test func pathsHonorLidawakeHome() {
        let p = Paths.current(env: ["LIDAWAKE_HOME": "/tmp/x"])
        #expect(p.state.path == "/tmp/x/state.json")
        #expect(p.config.path == "/tmp/x/config.json")
        #expect(p.log.path == "/tmp/x/LidAwake.log")
        #expect(p.lock.path == "/tmp/x/state.lock")
    }

    @Test func pathsDefault() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let p = Paths.current(env: [:])
        #expect(p.state.path == home + "/Library/Application Support/LidAwake/state.json")
        #expect(p.log.path == home + "/Library/Logs/LidAwake.log")
    }
}
