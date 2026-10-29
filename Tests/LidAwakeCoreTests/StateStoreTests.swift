import Testing
import Foundation
@testable import LidAwakeCore

@Suite struct StateStoreTests {
    func makeStore() throws -> (StateStore, Paths) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lidawake-\(UUID().uuidString)")
        let paths = Paths.current(env: ["LIDAWAKE_HOME": dir.path])
        return (StateStore(paths: paths), paths)
    }

    func lease(_ id: String) -> Lease {
        Lease(session: id, agent: "claude", startedAt: Date(timeIntervalSince1970: 1000),
              lastSeen: Date(timeIntervalSince1970: 2000))
    }

    @Test func missingFileReadsAsEmpty() throws {
        let (store, _) = try makeStore()
        #expect(store.read() == State())
    }

    @Test func corruptFileReadsAsEmpty() throws {
        let (store, paths) = try makeStore()
        try FileManager.default.createDirectory(at: paths.base, withIntermediateDirectories: true)
        try Data("{{{".utf8).write(to: paths.state)
        #expect(store.read() == State())
        try store.update { $0.paused = true }
        #expect(store.read().paused == true)
    }

    @Test func updatePersists() throws {
        let (store, paths) = try makeStore()
        try store.update { $0.leases["a"] = lease("a") }
        let fresh = StateStore(paths: paths)
        #expect(fresh.read().leases["a"] == lease("a"))
    }

    @Test func fractionalDatesRoundTrip() throws {
        let (store, _) = try makeStore()
        let d = Date(timeIntervalSince1970: 1_800_000_000.123456)
        try store.update { $0.bootTime = d }
        #expect(store.read().bootTime == d)
    }

    @Test func concurrentUpdatesDoNotLoseWrites() throws {
        let (store, _) = try makeStore()
        DispatchQueue.concurrentPerform(iterations: 200) { i in
            try? store.update { $0.leases["s\(i)"] = lease("s\(i)") }
        }
        #expect(store.read().leases.count == 200)
    }

    @Test func lockTimeoutThrows() throws {
        let (store, paths) = try makeStore()
        try FileManager.default.createDirectory(at: paths.base, withIntermediateDirectories: true)
        let fd = open(paths.lock.path, O_CREAT | O_RDWR, 0o644)
        #expect(fd >= 0)
        defer { close(fd) }
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        let start = Date()
        #expect(throws: (any Error).self) { try store.update { $0.paused = true } }
        #expect(Date().timeIntervalSince(start) < 2.5)
    }
}
