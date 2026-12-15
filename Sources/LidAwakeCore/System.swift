import Foundation
import IOKit.ps

// MARK: - Subprocess helper

final class DataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func set(_ d: Data) { lock.lock(); data = d; lock.unlock() }
    func get() -> Data { lock.lock(); defer { lock.unlock() }; return data }
}

/// Runs a process with a timeout. Returns nil on launch failure or timeout (process is terminated).
func runProcess(_ path: String, _ args: [String], timeout: TimeInterval = 2)
    -> (status: Int32, stdout: String, stderr: String)? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    p.standardInput = FileHandle.nullDevice
    let done = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in done.signal() }
    do { try p.run() } catch { return nil }

    let outBox = DataBox(), errBox = DataBox()
    let group = DispatchGroup()
    group.enter()
    DispatchQueue.global().async { outBox.set(out.fileHandleForReading.readDataToEndOfFile()); group.leave() }
    group.enter()
    DispatchQueue.global().async { errBox.set(err.fileHandleForReading.readDataToEndOfFile()); group.leave() }

    if done.wait(timeout: .now() + timeout) == .timedOut {
        p.terminate()
        if done.wait(timeout: .now() + 1) == .timedOut { kill(p.processIdentifier, SIGKILL) }
        return nil
    }
    _ = group.wait(timeout: .now() + 1)
    return (p.terminationStatus,
            String(decoding: outBox.get(), as: UTF8.self),
            String(decoding: errBox.get(), as: UTF8.self))
}

// MARK: - Parsing

public enum PmsetParser {
    public static func sleepDisabled(fromPmsetG text: String) -> Bool {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.count >= 2, parts[0] == "SleepDisabled" { return parts[1] == "1" }
        }
        return false
    }

    public static func clamshellClosed(fromIoreg text: String) -> Bool {
        for line in text.split(whereSeparator: \.isNewline) where line.contains("AppleClamshellState") {
            return line.contains("Yes")
        }
        return false
    }
}

// MARK: - Probe

public protocol SystemProbe: Sendable {
    func environment() -> Environment
    func sleepDisabled() -> Bool?
    func lidClosed() -> Bool
    func activeLocalAI() -> Set<String>
}

public extension SystemProbe {
    func activeLocalAI() -> Set<String> { [] }
}

public struct MacProbe: SystemProbe {
    public init() {}

    public func activeLocalAI() -> Set<String> { LocalAIProbe.detectActive() }

    public func environment() -> Environment {
        let (pct, onAC) = Self.battery()
        let thermal: ThermalLevel
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermal = .nominal
        case .fair: thermal = .fair
        case .serious: thermal = .serious
        case .critical: thermal = .critical
        @unknown default: thermal = .nominal
        }
        return Environment(batteryPercent: pct, onAC: onAC, thermal: thermal, bootTime: Self.bootTime())
    }

    public func sleepDisabled() -> Bool? {
        guard let r = runProcess("/usr/bin/pmset", ["-g"]), r.status == 0 else { return nil }
        return PmsetParser.sleepDisabled(fromPmsetG: r.stdout)
    }

    public func lidClosed() -> Bool {
        guard let r = runProcess("/usr/sbin/ioreg", ["-r", "-k", "AppleClamshellState", "-d", "1"]),
              r.status == 0 else { return false }
        return PmsetParser.clamshellClosed(fromIoreg: r.stdout)
    }

    private static func battery() -> (Int?, Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return (nil, true)
        }
        var percent: Int?
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  (desc[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let cur = desc[kIOPSCurrentCapacityKey] as? Int,
                  let max = desc[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            percent = Swift.min(100, Swift.max(0, Int((Double(cur) / Double(max) * 100).rounded())))
            break
        }
        guard let pct = percent else { return (nil, true) }
        let src = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        return (pct, src == kIOPSACPowerValue)
    }

    private static func bootTime() -> Date {
        var tv = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 else { return Date(timeIntervalSince1970: 0) }
        return Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1e6)
    }
}

// MARK: - Power control

public struct PowerError: Error, CustomStringConvertible {
    public let description: String
    public init(description: String) { self.description = description }
}

public protocol PowerControl: Sendable {
    func setSleepDisabled(_ on: Bool) throws
    func sleepNow() throws
}

public struct SudoPmset: PowerControl {
    public init() {}

    public func setSleepDisabled(_ on: Bool) throws {
        try run("/usr/bin/sudo", ["-n", "/usr/bin/pmset", "-a", "disablesleep", on ? "1" : "0"])
    }

    public func sleepNow() throws {
        try run("/usr/bin/pmset", ["sleepnow"])
    }

    private func run(_ path: String, _ args: [String]) throws {
        guard let r = runProcess(path, args) else {
            throw PowerError(description: "\(path) \(args.joined(separator: " ")): failed to run or timed out")
        }
        if r.status != 0 {
            throw PowerError(description: "exit \(r.status): \(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }
}

public struct FakePowerControl: PowerControl {
    let logURL: URL
    public init(logURL: URL) { self.logURL = logURL }

    public func setSleepDisabled(_ on: Bool) throws { try append("disablesleep \(on ? 1 : 0)") }
    public func sleepNow() throws { try append("sleepnow") }

    private func append(_ line: String) throws {
        let data = Data((line + "\n").utf8)
        if !FileManager.default.fileExists(atPath: logURL.path) {
            try data.write(to: logURL)
            return
        }
        let h = try FileHandle(forWritingTo: logURL)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: data)
    }
}
