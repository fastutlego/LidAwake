import Foundation

public enum ThermalLevel: Int, Codable, Sendable, Comparable {
    case nominal, fair, serious, critical

    public static func < (a: ThermalLevel, b: ThermalLevel) -> Bool { a.rawValue < b.rawValue }
}

public struct Environment: Sendable, Equatable {
    public var batteryPercent: Int?
    public var onAC: Bool
    public var thermal: ThermalLevel
    public var bootTime: Date

    public init(batteryPercent: Int?, onAC: Bool, thermal: ThermalLevel, bootTime: Date) {
        self.batteryPercent = batteryPercent
        self.onAC = onAC
        self.thermal = thermal
        self.bootTime = bootTime
    }
}

public enum ToolEvent: Equatable, Sendable { case start(String), end(String), endAll }

public enum Command: Equatable, Sendable {
    case acquire(session: String, agent: String)
    case renew(session: String, agent: String, tool: ToolEvent?)
    case release(session: String, grace: Bool)
    case releaseAll, pause, resume, enforce
}

/// Pure release policy. No I/O, no `Date()`: `now` is the only clock.
/// Does not touch `engaged` or `lastError`; the Engine owns those.
public enum Policy {
    public static func reduce(
        _ s: State,
        _ c: Command,
        env: Environment,
        activeLocalAI: Set<String> = [],
        config: Config,
        now: Date
    ) -> State {
        var s = s
        var removalReason: ReleaseReason?

        func clearAll(_ reason: ReleaseReason) {
            if !s.leases.isEmpty { removalReason = reason }
            s.leases.removeAll()
        }

        // 1. Reboot detection.
        // Tolerate sub-second precision loss from state serialization.
        if let boot = s.bootTime, abs(boot.timeIntervalSince(env.bootTime)) > 1.0 {
            if !s.leases.isEmpty { s.lastRelease = ReleaseRecord(reason: .reboot, at: now) }
            clearAll(.reboot)
            s.awakeSince = nil
            s.onBatterySince = nil
            s.seenLocalAI = nil
            s.forcedRelease = false
        }
        s.bootTime = env.bootTime

        // 2. Apply command.
        let belowFloor = !env.onAC && (env.batteryPercent.map { $0 < config.batteryFloorPercent } ?? false)
        let blocked = s.paused || env.thermal == .critical || belowFloor

        func record(_ tool: ToolEvent?, on lease: inout Lease) {
            switch tool {
            case .start(let id): lease.runningTools[id] = now
            case .end(let id): lease.runningTools.removeValue(forKey: id)
            case .endAll: lease.runningTools.removeAll()
            case nil: break
            }
        }

        switch c {
        case .acquire(let session, let agent):
            if !blocked {
                s.forcedRelease = false
                var lease = s.leases[session]
                    ?? Lease(session: session, agent: agent, startedAt: now, lastSeen: now)
                lease.lastSeen = now
                lease.graceSince = nil
                lease.runningTools.removeAll()
                s.leases[session] = lease
            }
        case .renew(let session, let agent, let tool):
            if var lease = s.leases[session] {
                lease.lastSeen = now
                lease.graceSince = nil
                record(tool, on: &lease)
                s.leases[session] = lease
            } else if !(blocked || s.forcedRelease) {
                var lease = Lease(session: session, agent: agent, startedAt: now, lastSeen: now)
                record(tool, on: &lease)
                s.leases[session] = lease
            }
        case .release(let session, let grace):
            if grace {
                s.leases[session]?.graceSince = now
                s.leases[session]?.runningTools.removeAll()
            } else if s.leases.removeValue(forKey: session) != nil, s.leases.isEmpty {
                removalReason = .sessionsEnded
            }
        case .releaseAll:
            clearAll(.manual)
            s.forcedRelease = true
        case .pause:
            s.paused = true
            clearAll(.paused)
            s.forcedRelease = true
        case .resume:
            s.paused = false
        case .enforce:
            let prev = Set(s.seenLocalAI ?? [])
            for id in activeLocalAI.sorted() {
                if !prev.contains(id) {
                    if !blocked {
                        s.forcedRelease = false
                        var lease = s.leases[id]
                            ?? Lease(session: id, agent: "local-ai", startedAt: now, lastSeen: now)
                        lease.lastSeen = now
                        lease.graceSince = nil
                        lease.runningTools["job"] = now
                        s.leases[id] = lease
                    }
                } else if var lease = s.leases[id] {
                    lease.lastSeen = now
                    lease.graceSince = nil
                    lease.runningTools["job"] = now
                    s.leases[id] = lease
                } else if !(blocked || s.forcedRelease) {
                    s.leases[id] = Lease(session: id, agent: "local-ai", startedAt: now,
                                         lastSeen: now, runningTools: ["job": now])
                }
            }
            for id in prev.subtracting(activeLocalAI) {
                if var lease = s.leases[id], lease.graceSince == nil {
                    lease.graceSince = now
                    lease.runningTools.removeAll()
                    s.leases[id] = lease
                }
            }
            s.seenLocalAI = activeLocalAI.isEmpty ? nil : activeLocalAI.sorted()
        }

        // 3. Evaluate.
        for (id, lease) in s.leases {
            if let g = lease.graceSince, now.timeIntervalSince(g) >= config.stopGrace {
                s.leases.removeValue(forKey: id)
                removalReason = .sessionsEnded
            } else {
                let limit = lease.runningTools.isEmpty ? config.staleNoTool : config.staleWithTool
                if now.timeIntervalSince(lease.lastSeen) >= limit {
                    s.leases.removeValue(forKey: id)
                    removalReason = .stale
                }
            }
        }

        if !s.leases.isEmpty {
            if s.awakeSince == nil { s.awakeSince = now }
            // Battery budget counts only the current stretch on battery, so time spent
            // on AC before unplugging (e.g. before a commute) doesn't eat into it.
            if env.onAC { s.onBatterySince = nil } else if s.onBatterySince == nil { s.onBatterySince = now }
            let windowStart = env.onAC ? s.awakeSince : s.onBatterySince
            let maxDur = env.onAC ? config.maxOnAC : config.maxOnBattery
            var forced: ReleaseReason?
            if let since = windowStart, now.timeIntervalSince(since) >= maxDur {
                forced = .maxDuration
            } else if belowFloor {
                forced = .batteryLow
            } else if env.thermal == .critical {
                forced = .thermalCritical
            }
            if let reason = forced {
                clearAll(reason)
                s.forcedRelease = true
            }
        }

        if s.leases.isEmpty {
            s.awakeSince = nil
            s.onBatterySince = nil
            if let reason = removalReason { s.lastRelease = ReleaseRecord(reason: reason, at: now) }
        }
        return s
    }
}
