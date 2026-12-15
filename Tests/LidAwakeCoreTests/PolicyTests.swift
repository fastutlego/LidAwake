import Testing
import Foundation
@testable import LidAwakeCore

@Suite struct PolicyTests {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    var env: Environment { Environment(batteryPercent: 80, onAC: false, thermal: .nominal, bootTime: t0 - 3600) }
    var start: State { var s = State(); s.bootTime = env.bootTime; return s }
    let cfg = Config.default

    func run(_ s: State, _ c: Command, at dt: TimeInterval = 0, env e: Environment? = nil) -> State {
        Policy.reduce(s, c, env: e ?? env, config: cfg, now: t0 + dt)
    }
    func acq(_ s: State, _ id: String = "a", at dt: TimeInterval = 0, env e: Environment? = nil) -> State {
        run(s, .acquire(session: id, agent: "claude"), at: dt, env: e)
    }

    @Test func acquireCreatesLeaseAndAwakeSince() {
        let s = acq(start)
        #expect(s.leases["a"] != nil)
        #expect(s.awakeSince == t0)
    }

    @Test func twoSessionsBothHeld() {
        var s = acq(start, "a")
        s = acq(s, "b", at: 5)
        s = run(s, .release(session: "a", grace: false), at: 10)
        #expect(s.leases["b"] != nil)
        #expect(s.leases["a"] == nil)
        #expect(s.awakeSince == t0)
    }

    @Test func staleNoToolAt900s() {
        let s = acq(start)
        #expect(run(s, .enforce, at: 899).leases["a"] != nil)
        let r = run(s, .enforce, at: 900)
        #expect(r.leases.isEmpty)
        #expect(r.lastRelease?.reason == .stale)
    }

    @Test func runningToolExtendsTo3600s() {
        let s = run(start, .renew(session: "a", agent: "claude", tool: .start("t1")))
        #expect(run(s, .enforce, at: 1800).leases["a"] != nil)
        #expect(run(s, .enforce, at: 3600).leases.isEmpty)
    }

    @Test func toolEndRestores900s() {
        var s = run(start, .renew(session: "a", agent: "claude", tool: .start("t1")))
        s = run(s, .renew(session: "a", agent: "claude", tool: .end("t1")), at: 10)
        #expect(run(s, .enforce, at: 910).leases.isEmpty)
    }

    @Test func graceExpiresAfter300s() {
        var s = acq(start)
        s = run(s, .release(session: "a", grace: true))
        #expect(run(s, .enforce, at: 299).leases["a"] != nil)
        let r = run(s, .enforce, at: 300)
        #expect(r.leases.isEmpty)
        #expect(r.lastRelease?.reason == .sessionsEnded)
    }

    @Test func renewDuringGraceCancelsGrace() {
        var s = acq(start)
        s = run(s, .release(session: "a", grace: true))
        s = run(s, .renew(session: "a", agent: "claude", tool: nil), at: 100)
        #expect(run(s, .enforce, at: 400).leases["a"] != nil)
    }

    @Test func renewWithoutLeaseCreatesLease() {
        let s = run(start, .renew(session: "a", agent: "claude", tool: nil))
        #expect(s.leases["a"] != nil)
    }

    @Test func maxDurationOnBattery() {
        var s = acq(start)
        var t: TimeInterval = 600
        while t <= 6600 {
            s = run(s, .renew(session: "a", agent: "claude", tool: nil), at: t)
            t += 600
        }
        #expect(s.leases["a"] != nil)
        s = run(s, .enforce, at: 7200)
        #expect(s.leases.isEmpty)
        #expect(s.lastRelease?.reason == .maxDuration)
        #expect(s.forcedRelease)
    }

    /// Renews session "a" every 600s in (from, to], each step on the env the closure picks.
    func renewEvery600(_ s0: State, from: TimeInterval, to: TimeInterval,
                       env pick: (TimeInterval) -> Environment) -> State {
        var s = s0
        var t = from + 600
        while t <= to {
            s = run(s, .renew(session: "a", agent: "claude", tool: nil), at: t, env: pick(t))
            t += 600
        }
        return s
    }
    var ac: Environment { Environment(batteryPercent: 80, onAC: true, thermal: .nominal, bootTime: env.bootTime) }

    // Commute case: engaged on AC for 3h, then unplugged. The 2h battery budget
    // starts at the unplug, not at awakeSince.
    @Test func batteryBudgetStartsWhenUnplugged() {
        var s = acq(start, env: ac)
        s = renewEvery600(s, from: 0, to: 10200) { _ in ac }
        s = run(s, .renew(session: "a", agent: "claude", tool: nil), at: 10800, env: env)   // unplugged
        #expect(s.leases["a"] != nil)
        s = renewEvery600(s, from: 10800, to: 17400) { _ in env }
        #expect(run(s, .enforce, at: 17999).leases["a"] != nil)
        let r = run(s, .enforce, at: 18000)   // 10800 + 7200
        #expect(r.leases.isEmpty)
        #expect(r.lastRelease?.reason == .maxDuration)
    }

    @Test func pluggingInResetsBatteryBudget() {
        var s = acq(start)                                            // battery from t0
        s = renewEvery600(s, from: 0, to: 3600) { _ in env }
        s = run(s, .renew(session: "a", agent: "claude", tool: nil), at: 4200, env: ac)     // plugged in
        s = run(s, .renew(session: "a", agent: "claude", tool: nil), at: 4800, env: env)    // unplugged again
        s = renewEvery600(s, from: 4800, to: 11400) { _ in env }
        #expect(run(s, .enforce, at: 11999).leases["a"] != nil)       // would be 7200 from t0 without reset
        #expect(run(s, .enforce, at: 12000).lastRelease?.reason == .maxDuration)   // 4800 + 7200
    }

    @Test func maxDurationOnAC() {
        var s = acq(start, env: ac)
        s = renewEvery600(s, from: 0, to: 28200) { _ in ac }
        #expect(s.leases["a"] != nil)
        let r = run(s, .enforce, at: 28800, env: ac)
        #expect(r.leases.isEmpty)
        #expect(r.lastRelease?.reason == .maxDuration)
    }

    @Test func onBatterySinceClearedWhenLeasesEnd() {
        var s = acq(start)
        #expect(s.onBatterySince == t0)
        s = run(s, .release(session: "a", grace: false), at: 10)
        #expect(s.onBatterySince == nil)
    }

    @Test func batteryBelowFloorReleases() {
        let s = acq(start)
        let low = Environment(batteryPercent: 9, onAC: false, thermal: .nominal, bootTime: env.bootTime)
        let ok = Environment(batteryPercent: 10, onAC: false, thermal: .nominal, bootTime: env.bootTime)
        #expect(run(s, .enforce, at: 1, env: ok).leases["a"] != nil)
        let r = run(s, .enforce, at: 1, env: low)
        #expect(r.leases.isEmpty)
        #expect(r.lastRelease?.reason == .batteryLow)
    }

    @Test func batteryFloorIgnoredOnAC() {
        let e = Environment(batteryPercent: 5, onAC: true, thermal: .nominal, bootTime: env.bootTime)
        #expect(acq(start, env: e).leases["a"] != nil)
    }

    @Test func nilBatteryTreatedAsNoFloor() {
        let e = Environment(batteryPercent: nil, onAC: false, thermal: .nominal, bootTime: env.bootTime)
        #expect(acq(start, env: e).leases["a"] != nil)
    }

    @Test func thermalSeriousKeeps_criticalReleases() {
        let s = acq(start)
        let serious = Environment(batteryPercent: 80, onAC: false, thermal: .serious, bootTime: env.bootTime)
        let crit = Environment(batteryPercent: 80, onAC: false, thermal: .critical, bootTime: env.bootTime)
        #expect(run(s, .enforce, at: 1, env: serious).leases["a"] != nil)
        let r = run(s, .enforce, at: 1, env: crit)
        #expect(r.leases.isEmpty)
        #expect(r.lastRelease?.reason == .thermalCritical)
    }

    @Test func forcedReleaseBlocksRenewButNotAcquire() {
        var s = acq(start)
        var t: TimeInterval = 600
        while t <= 6600 {
            s = run(s, .renew(session: "a", agent: "claude", tool: nil), at: t)
            t += 600
        }
        s = run(s, .enforce, at: 7200)
        #expect(s.forcedRelease)
        s = run(s, .renew(session: "a", agent: "claude", tool: nil), at: 7201)
        #expect(s.leases.isEmpty)
        s = acq(s, at: 7202)
        #expect(s.leases["a"] != nil)
        #expect(!s.forcedRelease)
    }

    @Test func acquireRejectedWhenBlocked() {
        let low = Environment(batteryPercent: 5, onAC: false, thermal: .nominal, bootTime: env.bootTime)
        let crit = Environment(batteryPercent: 80, onAC: false, thermal: .critical, bootTime: env.bootTime)
        #expect(acq(start, env: low).leases.isEmpty)
        #expect(acq(start, env: crit).leases.isEmpty)
        let paused = run(start, .pause)
        #expect(acq(paused).leases.isEmpty)
    }

    @Test func releaseAllIsManualAndForced() {
        let s = run(acq(start), .releaseAll, at: 1)
        #expect(s.leases.isEmpty)
        #expect(s.lastRelease?.reason == .manual)
        #expect(s.forcedRelease)
    }

    @Test func pauseThenResume() {
        var s = run(acq(start), .pause, at: 1)
        #expect(s.leases.isEmpty)
        #expect(s.lastRelease?.reason == .paused)
        s = acq(s, at: 2)
        #expect(s.leases.isEmpty)
        s = run(s, .resume, at: 3)
        s = acq(s, at: 4)
        #expect(s.leases["a"] != nil)
    }

    @Test func rebootClearsLeases() {
        let s = acq(start)
        let newBoot = Environment(batteryPercent: 80, onAC: false, thermal: .nominal, bootTime: t0 + 30)
        let r = run(s, .enforce, at: 60, env: newBoot)
        #expect(r.leases.isEmpty)
        #expect(r.lastRelease?.reason == .reboot)
        #expect(r.bootTime == newBoot.bootTime)
        #expect(r.awakeSince == nil)
        #expect(!r.forcedRelease)
    }

    @Test func rebootThenAcquireRecordsReboot() {
        let s = acq(start)
        let newBoot = Environment(batteryPercent: 80, onAC: false, thermal: .nominal, bootTime: t0 + 30)
        let r = run(s, .acquire(session: "b", agent: "claude"), at: 60, env: newBoot)
        #expect(r.lastRelease?.reason == .reboot)
        #expect(r.leases["b"] != nil)
        #expect(r.leases["a"] == nil)
    }

    @Test func fractionalBootTimeDriftIsNotReboot() {
        let e1 = Environment(batteryPercent: 80, onAC: false, thermal: .nominal, bootTime: t0 - 3600 + 0.9)
        let e2 = Environment(batteryPercent: 80, onAC: false, thermal: .nominal, bootTime: t0 - 3600 + 1.1)
        var s = State(); s.bootTime = e1.bootTime
        s = run(s, .acquire(session: "a", agent: "claude"), env: e1)
        let r = run(s, .enforce, at: 5, env: e2)
        #expect(r.leases["a"] != nil)
    }

    @Test func stopClearsRunningTools() {
        var s = run(start, .renew(session: "t", agent: "claude", tool: .start("t1")))
        s = run(s, .release(session: "t", grace: true), at: 10)
        #expect(s.leases["t"]?.runningTools.isEmpty == true)
    }

    @Test func acquireClearsRunningTools() {
        var s = run(start, .renew(session: "t", agent: "claude", tool: .start("t1")))
        s = run(s, .acquire(session: "t", agent: "claude"), at: 10)
        #expect(s.leases["t"]?.runningTools.isEmpty == true)
    }

    @Test func endAllClearsRunningTools() {
        var s = run(start, .renew(session: "t", agent: "claude", tool: .start("t1")))
        s = run(s, .renew(session: "t", agent: "claude", tool: .endAll), at: 10)
        #expect(s.leases["t"]?.runningTools.isEmpty == true)
        s = run(s, .enforce, at: 910)
        #expect(s.leases.isEmpty)
    }

    @Test func bootTimeWithinOneSecondIsNotReboot() {
        let s = acq(start)
        let e = Environment(batteryPercent: 80, onAC: false, thermal: .nominal, bootTime: env.bootTime + 0.6)
        #expect(run(s, .enforce, at: 10, env: e).leases["a"] != nil)
    }

    @Test func localAINewJobAcquiresAndClearsForcedRelease() {
        var s = run(acq(start), .releaseAll, at: 1)
        #expect(s.forcedRelease)
        s = Policy.reduce(s, .enforce, env: env, activeLocalAI: ["local-ai:comfyui"], config: cfg, now: t0 + 10)
        #expect(!s.forcedRelease)
        #expect(s.leases["local-ai:comfyui"]?.agent == "local-ai")
        #expect(s.leases["local-ai:comfyui"]?.runningTools["job"] == t0 + 10)
        #expect(s.seenLocalAI == ["local-ai:comfyui"])
    }

    @Test func localAIContinuingJobRespectsForcedReleaseAndPause() {
        var s = Policy.reduce(start, .enforce, env: env, activeLocalAI: ["local-ai:ollama"], config: cfg, now: t0)
        #expect(s.leases["local-ai:ollama"] != nil)

        var t: TimeInterval = 600
        while t <= 6600 {
            s = Policy.reduce(s, .enforce, env: env, activeLocalAI: ["local-ai:ollama"], config: cfg, now: t0 + t)
            t += 600
        }
        s = Policy.reduce(s, .enforce, env: env, activeLocalAI: ["local-ai:ollama"], config: cfg, now: t0 + 7200)
        #expect(s.leases.isEmpty)
        #expect(s.forcedRelease)
        #expect(s.lastRelease?.reason == .maxDuration)

        // Still running at 7220s: must NOT re-acquire.
        s = Policy.reduce(s, .enforce, env: env, activeLocalAI: ["local-ai:ollama"], config: cfg, now: t0 + 7220)
        #expect(s.leases.isEmpty)

        // Manual release while running also stays released.
        var s2 = Policy.reduce(start, .enforce, env: env, activeLocalAI: ["local-ai:ollama"], config: cfg, now: t0)
        s2 = Policy.reduce(s2, .releaseAll, env: env, activeLocalAI: [], config: cfg, now: t0 + 5)
        s2 = Policy.reduce(s2, .enforce, env: env, activeLocalAI: ["local-ai:ollama"], config: cfg, now: t0 + 20)
        #expect(s2.leases.isEmpty)

        // Paused rejects even new local AI jobs.
        let paused = Policy.reduce(start, .pause, env: env, activeLocalAI: [], config: cfg, now: t0)
        let after = Policy.reduce(paused, .enforce, env: env, activeLocalAI: ["local-ai:comfyui"], config: cfg, now: t0 + 20)
        #expect(after.leases.isEmpty)
    }

    @Test func localAIFinishEntersGraceAndReleases() {
        var s = Policy.reduce(start, .enforce, env: env, activeLocalAI: ["local-ai:llama-server"], config: cfg, now: t0)
        s = Policy.reduce(s, .enforce, env: env, activeLocalAI: [], config: cfg, now: t0 + 20)
        #expect(s.leases["local-ai:llama-server"]?.graceSince == t0 + 20)
        #expect(s.leases["local-ai:llama-server"]?.runningTools.isEmpty == true)
        #expect(s.seenLocalAI == nil)

        // Restarting before 300s cancels grace.
        let resumed = Policy.reduce(s, .enforce, env: env, activeLocalAI: ["local-ai:llama-server"], config: cfg, now: t0 + 100)
        #expect(resumed.leases["local-ai:llama-server"]?.graceSince == nil)

        // Letting grace expire releases with sessionsEnded.
        #expect(Policy.reduce(s, .enforce, env: env, activeLocalAI: [], config: cfg, now: t0 + 319).leases["local-ai:llama-server"] != nil)
        let ended = Policy.reduce(s, .enforce, env: env, activeLocalAI: [], config: cfg, now: t0 + 320)
        #expect(ended.leases.isEmpty)
        #expect(ended.lastRelease?.reason == .sessionsEnded)
    }
}
