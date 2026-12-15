import Foundation

public struct Engine: Sendable {
    let store: StateStore
    let probe: SystemProbe
    let power: PowerControl
    let log: EventLog
    let config: Config
    let now: @Sendable () -> Date

    public init(store: StateStore, probe: SystemProbe, power: PowerControl, log: EventLog,
                config: Config, now: @Sendable @escaping () -> Date = { Date() }) {
        self.store = store
        self.probe = probe
        self.power = power
        self.log = log
        self.config = config
        self.now = now
    }

    public static func live(env: [String: String] = ProcessInfo.processInfo.environment) -> Engine {
        let paths = Paths.current(env: env)
        let power: PowerControl = env["LIDAWAKE_POWER"] == "fake"
            ? FakePowerControl(logURL: paths.base.appendingPathComponent("power.log"))
            : SudoPmset()
        return Engine(store: StateStore(paths: paths), probe: MacProbe(), power: power,
                      log: EventLog(url: paths.log), config: Config.load(from: paths.config))
    }

    private struct Outcome {
        var state: State
        var lines: [String] = []
        var sleepNow = false
    }

    @discardableResult
    public func run(_ cmd: Command) -> State {
        let env = probe.environment()
        let activeLocal: Set<String>
        if case .enforce = cmd { activeLocal = probe.activeLocalAI() } else { activeLocal = [] }
        let summary = "battery=\(env.batteryPercent.map { "\($0)%" } ?? "n/a") ac=\(env.onAC) thermal=\(env.thermal)"
        do {
            let outcome: Outcome = try store.update { s in
                var lines: [String] = []
                let t = now()
                let storedEngaged = s.engaged

                var n = Policy.reduce(s, cmd, env: env, activeLocalAI: activeLocal, config: config, now: t)
                let desired = !n.leases.isEmpty
                let actual: Bool
                if case .enforce = cmd { actual = probe.sleepDisabled() ?? n.engaged } else { actual = n.engaged }

                var needSleep = false
                if desired != actual {
                    do {
                        try power.setSleepDisabled(desired)
                        n.engaged = desired
                        n.lastError = nil
                        if desired {
                            lines.append("engage sessions=\(n.leases.count) \(summary)")
                        } else {
                            // Only sleep the machine if LidAwake itself had kept it awake.
                            needSleep = storedEngaged && n.lastRelease?.reason != .reboot
                            let reason = storedEngaged ? (n.lastRelease?.reason ?? .manual).rawValue : "drift"
                            lines.append("release reason=\(reason) \(summary)")
                        }
                    } catch {
                        let d = "\(error)"
                        n.lastError = d
                        if d != s.lastError { lines.append("error \(d)") }
                    }
                } else {
                    n.engaged = desired
                    n.lastError = nil
                }

                if env.thermal >= .serious, (s.lastThermal ?? 0) < ThermalLevel.serious.rawValue {
                    lines.append("thermal serious \(summary)")
                }
                n.lastThermal = env.thermal.rawValue
                s = n
                return Outcome(state: n, lines: lines, sleepNow: needSleep)
            }
            for l in outcome.lines { log.write(l) }
            if outcome.sleepNow, probe.lidClosed() { try? power.sleepNow() }
            return outcome.state
        } catch {
            log.write("error \(error)")
            return store.read()
        }
    }
}
