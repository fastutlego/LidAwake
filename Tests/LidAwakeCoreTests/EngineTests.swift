import Testing
import Foundation
@testable import LidAwakeCore

final class FakeProbe: SystemProbe, @unchecked Sendable {
    private let lock = NSLock()
    private var _env = Environment(batteryPercent: 80, onAC: true, thermal: .nominal,
                                   bootTime: Date(timeIntervalSince1970: 1_000_000))
    private var _sleepDisabled: Bool?
    private var _lidClosed = false
    var env: Environment { get { lock.withLock { _env } } set { lock.withLock { _env = newValue } } }
    var sleepDisabledValue: Bool? { get { lock.withLock { _sleepDisabled } } set { lock.withLock { _sleepDisabled = newValue } } }
    var lidClosedValue: Bool { get { lock.withLock { _lidClosed } } set { lock.withLock { _lidClosed = newValue } } }
    func environment() -> Environment { env }
    func sleepDisabled() -> Bool? { sleepDisabledValue }
    func lidClosed() -> Bool { lidClosedValue }
}

final class RecordingPower: PowerControl, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    private var _fail = false
    var calls: [String] { lock.withLock { _calls } }
    var fail: Bool { get { lock.withLock { _fail } } set { lock.withLock { _fail = newValue } } }
    func setSleepDisabled(_ on: Bool) throws {
        try lock.withLock {
            if _fail { throw PowerError(description: "boom") }
            _calls.append("set(\(on))")
        }
    }
    func sleepNow() throws { lock.withLock { _calls.append("sleepNow") } }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var t: Date
    init(_ t: Date) { self.t = t }
    var now: Date { get { lock.withLock { t } } set { lock.withLock { t = newValue } } }
}

@Suite struct EngineTests {
    let t0 = Date(timeIntervalSince1970: 2_000_000)

    func make() -> (Engine, FakeProbe, RecordingPower, Clock, StateStore) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lidawake-\(UUID().uuidString)")
        let paths = Paths.current(env: ["LIDAWAKE_HOME": dir.path])
        let probe = FakeProbe(), power = RecordingPower(), clock = Clock(t0)
        let store = StateStore(paths: paths)
        let engine = Engine(store: store, probe: probe, power: power, log: EventLog(url: paths.log),
                            config: .default, now: { clock.now })
        return (engine, probe, power, clock, store)
    }

    @Test func firstAcquireEngagesOnce() {
        let (e, _, power, _, _) = make()
        e.run(.acquire(session: "a", agent: "claude"))
        let s = e.run(.acquire(session: "b", agent: "claude"))
        #expect(power.calls == ["set(true)"])
        #expect(s.engaged)
    }

    @Test func lastReleaseDisengagesAndSleepsWhenLidClosed() {
        let (e, probe, power, _, _) = make()
        probe.lidClosedValue = true
        e.run(.acquire(session: "a", agent: "claude"))
        e.run(.release(session: "a", grace: false))
        #expect(power.calls == ["set(true)", "set(false)", "sleepNow"])
    }

    @Test func noSleepNowWhenLidOpen() {
        let (e, probe, power, _, _) = make()
        probe.lidClosedValue = false
        e.run(.acquire(session: "a", agent: "claude"))
        e.run(.release(session: "a", grace: false))
        #expect(power.calls == ["set(true)", "set(false)"])
    }

    @Test func enforceFixesDrift() {
        let (e, probe, power, _, _) = make()
        probe.sleepDisabledValue = true
        e.run(.enforce)
        #expect(power.calls == ["set(false)"])
    }

    @Test func powerFailureRecordsError() {
        let (e, _, power, _, _) = make()
        power.fail = true
        let s = e.run(.acquire(session: "a", agent: "claude"))
        #expect(s.lastError != nil)
        #expect(s.engaged == false)
        power.fail = false
        let s2 = e.run(.enforce)
        #expect(power.calls == ["set(true)"])
        #expect(s2.lastError == nil)
        #expect(s2.engaged)
    }

    @Test func staleReleaseViaEnforce() {
        let (e, _, power, clock, _) = make()
        e.run(.acquire(session: "a", agent: "claude"))
        clock.now = t0.addingTimeInterval(900)
        e.run(.enforce)
        #expect(power.calls == ["set(true)", "set(false)"])
    }

    @Test func clockGoingBackwardsDoesNotExtendLease() {
        let (e, _, power, clock, _) = make()
        e.run(.acquire(session: "a", agent: "claude"))
        clock.now = t0.addingTimeInterval(-3600)
        e.run(.enforce)
        #expect(power.calls == ["set(true)"])
        clock.now = t0.addingTimeInterval(900)
        let s = e.run(.enforce)
        #expect(s.leases.isEmpty)
        #expect(power.calls == ["set(true)", "set(false)"])
    }
}
