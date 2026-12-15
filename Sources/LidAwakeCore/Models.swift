import Foundation

public struct Config: Codable, Equatable, Sendable {
    public var staleNoTool: TimeInterval
    public var staleWithTool: TimeInterval
    public var stopGrace: TimeInterval
    public var maxOnBattery: TimeInterval
    public var maxOnAC: TimeInterval
    public var batteryFloorPercent: Int

    public init(staleNoTool: TimeInterval = 900, staleWithTool: TimeInterval = 3600,
                stopGrace: TimeInterval = 300, maxOnBattery: TimeInterval = 7200,
                maxOnAC: TimeInterval = 28800, batteryFloorPercent: Int = 10) {
        self.staleNoTool = staleNoTool
        self.staleWithTool = staleWithTool
        self.stopGrace = stopGrace
        self.maxOnBattery = maxOnBattery
        self.maxOnAC = maxOnAC
        self.batteryFloorPercent = batteryFloorPercent
    }

    public static let `default` = Config()

    private enum CodingKeys: String, CodingKey {
        case staleNoTool, staleWithTool, stopGrace, maxOnBattery, maxOnAC, batteryFloorPercent
    }

    public init(from decoder: Decoder) throws {
        let d = Config.default
        let c = try decoder.container(keyedBy: CodingKeys.self)
        staleNoTool = try c.decodeIfPresent(TimeInterval.self, forKey: .staleNoTool) ?? d.staleNoTool
        staleWithTool = try c.decodeIfPresent(TimeInterval.self, forKey: .staleWithTool) ?? d.staleWithTool
        stopGrace = try c.decodeIfPresent(TimeInterval.self, forKey: .stopGrace) ?? d.stopGrace
        maxOnBattery = try c.decodeIfPresent(TimeInterval.self, forKey: .maxOnBattery) ?? d.maxOnBattery
        maxOnAC = try c.decodeIfPresent(TimeInterval.self, forKey: .maxOnAC) ?? d.maxOnAC
        batteryFloorPercent = try c.decodeIfPresent(Int.self, forKey: .batteryFloorPercent) ?? d.batteryFloorPercent
    }

    /// Missing or corrupt file yields `.default`; missing keys fall back per key.
    public static func load(from url: URL) -> Config {
        guard let data = try? Data(contentsOf: url) else { return .default }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Config.self, from: data)) ?? .default
    }
}

public struct Lease: Codable, Equatable, Sendable {
    public var session: String
    public var agent: String
    public var startedAt: Date
    public var lastSeen: Date
    public var runningTools: [String: Date]
    public var graceSince: Date?

    public init(session: String, agent: String, startedAt: Date, lastSeen: Date,
                runningTools: [String: Date] = [:], graceSince: Date? = nil) {
        self.session = session
        self.agent = agent
        self.startedAt = startedAt
        self.lastSeen = lastSeen
        self.runningTools = runningTools
        self.graceSince = graceSince
    }
}

public enum ReleaseReason: String, Codable, Sendable {
    case stale, sessionsEnded, maxDuration, batteryLow, thermalCritical, manual, paused, reboot
}

public struct ReleaseRecord: Codable, Equatable, Sendable {
    public var reason: ReleaseReason
    public var at: Date

    public init(reason: ReleaseReason, at: Date) {
        self.reason = reason
        self.at = at
    }
}

public struct State: Codable, Equatable, Sendable {
    public var leases: [String: Lease] = [:]
    public var awakeSince: Date?
    /// Start of the current continuous stretch on battery while awake (nil on AC or when idle).
    public var onBatterySince: Date?
    /// Sorted Local AI job IDs observed active on the previous enforce probe (nil when empty).
    public var seenLocalAI: [String]?
    public var forcedRelease = false
    public var paused = false
    public var bootTime: Date?
    public var engaged = false
    public var lastRelease: ReleaseRecord?
    public var lastError: String?
    public var lastThermal: Int?

    public init() {}
}

public struct Paths: Sendable {
    public let base: URL, state: URL, config: URL, lock: URL, log: URL

    public static func current(env: [String: String] = ProcessInfo.processInfo.environment) -> Paths {
        let base: URL
        let log: URL
        if let home = env["LIDAWAKE_HOME"], !home.isEmpty {
            base = URL(fileURLWithPath: home, isDirectory: true)
            log = base.appendingPathComponent("LidAwake.log")
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            base = home.appendingPathComponent("Library/Application Support/LidAwake", isDirectory: true)
            log = home.appendingPathComponent("Library/Logs/LidAwake.log")
        }
        return Paths(base: base,
                     state: base.appendingPathComponent("state.json"),
                     config: base.appendingPathComponent("config.json"),
                     lock: base.appendingPathComponent("state.lock"),
                     log: log)
    }
}
