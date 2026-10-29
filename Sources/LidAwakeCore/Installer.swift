import Foundation

public enum InstallFiles {
    public static let hookEvents: [String] = [
        "UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure",
        "SubagentStart", "SubagentStop", "Stop", "StopFailure", "SessionEnd",
        "PermissionRequest", "Notification",
    ]
    static let matcherEvents: Set<String> = ["PreToolUse", "PostToolUse", "PostToolUseFailure"]
    static let watchdogLabel = "com.fastutle.lidawake.watchdog"
    static let bootResetLabel = "com.fastutle.lidawake.bootreset"

    public static func sudoers(user: String) -> String {
        "# Managed by LidAwake. Do not edit.\n"
            + "\(user) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1\n"
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    public static func watchdogPlist(cliPath: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(watchdogLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(xmlEscape(cliPath))</string>
                <string>enforce</string>
            </array>
            <key>StartInterval</key>
            <integer>60</integer>
            <key>RunAtLoad</key>
            <true/>
        </dict>
        </plist>

        """
    }

    public static func bootResetPlist() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>\(bootResetLabel)</string>
            <key>ProgramArguments</key>
            <array>
                <string>/usr/bin/pmset</string>
                <string>-a</string>
                <string>disablesleep</string>
                <string>0</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
            <key>KeepAlive</key>
            <dict>
                <key>SuccessfulExit</key>
                <false/>
            </dict>
            <key>ThrottleInterval</key>
            <integer>10</integer>
        </dict>
        </plist>

        """
    }

    static func hookCommand(cliPath: String) -> String {
        "'" + cliPath.replacingOccurrences(of: "'", with: "'\\''") + "' hook"
    }

    static func isLidAwakeHook(_ h: [String: Any]) -> Bool {
        guard let c = h["command"] as? String else { return false }
        return c.hasSuffix(" hook") && c.lowercased().contains("lidawake")
    }

    public static func mergeHooks(into settings: [String: Any], cliPath: String) -> [String: Any] {
        var out = removeHooks(from: settings)
        var hooks = (out["hooks"] as? [String: Any]) ?? [:]
        for event in hookEvents {
            var groups = (hooks[event] as? [[String: Any]]) ?? []
            var group: [String: Any] = [
                "hooks": [["type": "command", "command": hookCommand(cliPath: cliPath), "timeout": 5] as [String: Any]]
            ]
            if matcherEvents.contains(event) { group["matcher"] = "*" }
            groups.append(group)
            hooks[event] = groups
        }
        out["hooks"] = hooks
        return out
    }

    public static func removeHooks(from settings: [String: Any]) -> [String: Any] {
        var out = settings
        guard var hooks = settings["hooks"] as? [String: Any] else { return out }
        for (event, value) in hooks {
            guard let groups = value as? [[String: Any]] else { continue }
            var changed = false
            var kept: [[String: Any]] = []
            for var g in groups {
                guard let list = g["hooks"] as? [[String: Any]] else { kept.append(g); continue }
                let filtered = list.filter { !isLidAwakeHook($0) }
                if filtered.count == list.count { kept.append(g); continue }
                changed = true
                if filtered.isEmpty { continue }
                g["hooks"] = filtered
                kept.append(g)
            }
            guard changed else { continue }
            if kept.isEmpty { hooks.removeValue(forKey: event) } else { hooks[event] = kept }
        }
        if hooks.isEmpty { out.removeValue(forKey: "hooks") } else { out["hooks"] = hooks }
        return out
    }
}

public struct InstallError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public struct Installer {
    let cliPath: String
    let user: String
    let home: URL

    public init(cliPath: String, user: String = NSUserName(),
                home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.cliPath = cliPath
        self.user = user
        self.home = home
    }

    private var sudoersDest: String { "/etc/sudoers.d/lidawake" }
    private var daemonPath: String { "/Library/LaunchDaemons/\(InstallFiles.bootResetLabel).plist" }
    private var agentURL: URL {
        home.appendingPathComponent("Library/LaunchAgents/\(InstallFiles.watchdogLabel).plist")
    }
    private var settingsURL: URL { home.appendingPathComponent(".claude/settings.json") }
    private var guiDomain: String { "gui/\(getuid())" }

    // MARK: process helpers

    /// A tiny askpass helper so sudo asks for the password in a macOS dialog.
    /// Terminal panes embedded in other apps often can't hand a hidden password to sudo.
    private static let askpassPath: String? = {
        let script = """
        #!/bin/sh
        exec /usr/bin/osascript -e 'text returned of (display dialog "LidAwake 설치·제거에 관리자 암호가 필요해요." default answer "" with hidden answer with title "LidAwake" with icon caution)'
        """
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lidawake-askpass-\(getpid()).sh")
        do {
            try script.write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
            return url.path
        } catch { return nil }
    }()

    /// Runs with inherited stdio. Returns exit status.
    /// Password-capable sudo calls (no `-n`) use `-A` with the dialog askpass helper.
    @discardableResult
    private func runInteractive(_ path: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        if path == "/usr/bin/sudo", !args.contains("-n"), let askpass = Self.askpassPath {
            p.arguments = ["-A"] + args
            var env = ProcessInfo.processInfo.environment
            env["SUDO_ASKPASS"] = askpass
            p.environment = env
        }
        p.standardInput = FileHandle.standardInput
        p.standardOutput = FileHandle.standardOutput
        p.standardError = FileHandle.standardError
        do { try p.run() } catch { throw InstallError("failed to run \(path): \(error)") }
        p.waitUntilExit()
        return p.terminationStatus
    }

    private func mustRun(_ path: String, _ args: [String]) throws {
        let s = try runInteractive(path, args)
        if s != 0 { throw InstallError("\(path) \(args.joined(separator: " ")) failed (exit \(s))") }
    }

    /// bootout is asynchronous; bootstrap right after it can fail transiently.
    private func bootstrapWithRetry(_ path: String, _ args: [String]) throws {
        var last: Error?
        for attempt in 1...3 {
            do { try mustRun(path, args); return } catch {
                last = error
                if attempt < 3 { usleep(500_000) }
            }
        }
        throw last ?? InstallError("bootstrap failed")
    }

    private func tempFile(_ contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("lidawake-\(UUID().uuidString)")
        try contents.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func step(_ n: Int, _ total: Int, _ text: String) {
        print("[\(n)/\(total)] \(text)")
        fflush(stdout)
    }

    // MARK: settings.json

    private func readSettings() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return [:] }
        let data: Data
        do { data = try Data(contentsOf: settingsURL) } catch {
            throw InstallError("cannot read \(settingsURL.path): \(error)")
        }
        if data.allSatisfy({ $0 == 0x20 || $0 == 0x0A || $0 == 0x0D || $0 == 0x09 }) { return [:] }
        do {
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw InstallError("\(settingsURL.path) is not a JSON object")
            }
            return obj
        } catch let e as InstallError {
            throw e
        } catch {
            throw InstallError("\(settingsURL.path) is not valid JSON: \(error.localizedDescription)")
        }
    }

    private func backupSettings() throws {
        guard FileManager.default.fileExists(atPath: settingsURL.path) else { return }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let backup = settingsURL.deletingLastPathComponent()
            .appendingPathComponent("settings.json.lidawake-backup-\(f.string(from: Date()))")
        try FileManager.default.copyItem(at: settingsURL, to: backup)
    }

    private func writeSettings(_ s: [String: Any]) throws {
        try FileManager.default.createDirectory(
            at: settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: s, options: [.prettyPrinted, .withoutEscapingSlashes])
        try data.write(to: settingsURL, options: .atomic)
    }

    // MARK: install / uninstall

    public func install() throws {
        let total = 6
        if getuid() == 0 { throw InstallError("run without sudo; you'll be prompted for your password when needed") }
        guard FileManager.default.isExecutableFile(atPath: cliPath) else {
            throw InstallError("\(cliPath) is not an existing executable file")
        }
        step(1, total, "Checking SleepDisabled and settings.json…")
        let settings = try readSettings()
        if let r = runProcess("/usr/bin/pmset", ["-g"]), PmsetParser.sleepDisabled(fromPmsetG: r.stdout) {
            throw InstallError("SleepDisabled is already 1 — run 'lidawake release --all', then 'sudo pmset -a disablesleep 0', and retry")
        }

        step(2, total, "Installing sudoers rule (password may be requested)…")
        let sudoersTmp = try tempFile(InstallFiles.sudoers(user: user))
        defer { try? FileManager.default.removeItem(at: sudoersTmp) }
        try mustRun("/usr/bin/sudo", ["/usr/sbin/visudo", "-cf", sudoersTmp.path])
        try mustRun("/usr/bin/sudo", ["/usr/bin/install", "-o", "root", "-g", "wheel", "-m", "0440",
                                      sudoersTmp.path, sudoersDest])

        step(3, total, "Installing boot-reset daemon…")
        let daemonTmp = try tempFile(InstallFiles.bootResetPlist())
        defer { try? FileManager.default.removeItem(at: daemonTmp) }
        try mustRun("/usr/bin/sudo", ["/usr/bin/install", "-o", "root", "-g", "wheel", "-m", "0644",
                                      daemonTmp.path, daemonPath])
        _ = try runInteractive("/usr/bin/sudo", ["/bin/launchctl", "bootout", "system/\(InstallFiles.bootResetLabel)"])
        try bootstrapWithRetry("/usr/bin/sudo", ["/bin/launchctl", "bootstrap", "system", daemonPath])

        step(4, total, "Installing watchdog agent…")
        try FileManager.default.createDirectory(
            at: agentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try InstallFiles.watchdogPlist(cliPath: cliPath).write(to: agentURL, atomically: true, encoding: .utf8)
        _ = try runInteractive("/bin/launchctl", ["bootout", "\(guiDomain)/\(InstallFiles.watchdogLabel)"])
        try bootstrapWithRetry("/bin/launchctl", ["bootstrap", guiDomain, agentURL.path])

        step(5, total, "Merging Claude Code hooks into \(settingsURL.path)…")
        try backupSettings()
        try writeSettings(InstallFiles.mergeHooks(into: settings, cliPath: cliPath))

        step(6, total, "Verifying passwordless pmset…")
        let s = try runInteractive("/usr/bin/sudo", ["-n", "-k", "/usr/bin/pmset", "-a", "disablesleep", "0"])
        if s != 0 { throw InstallError("verification failed: 'sudo -n pmset -a disablesleep 0' exited \(s)") }
        print("LidAwake installed.")
    }

    public func uninstall() throws {
        let total = 6
        if getuid() == 0 { throw InstallError("run without sudo; you'll be prompted for your password when needed") }
        step(1, total, "Releasing all leases…")
        Engine.live().run(.releaseAll)

        step(2, total, "Removing Claude Code hooks…")
        do {
            if FileManager.default.fileExists(atPath: settingsURL.path) {
                let settings = try readSettings()
                let cleaned = InstallFiles.removeHooks(from: settings)
                if !NSDictionary(dictionary: cleaned).isEqual(to: settings) {
                    try backupSettings()
                    try writeSettings(cleaned)
                }
            }
        } catch {
            FileHandle.standardError.write(Data("warning: skipping hook removal: \(error)\n".utf8))
        }

        step(3, total, "Removing watchdog agent…")
        _ = try runInteractive("/bin/launchctl", ["bootout", "\(guiDomain)/\(InstallFiles.watchdogLabel)"])
        try? FileManager.default.removeItem(at: agentURL)

        step(4, total, "Removing boot-reset daemon (password may be requested)…")
        _ = try runInteractive("/usr/bin/sudo", ["/bin/launchctl", "bootout", "system/\(InstallFiles.bootResetLabel)"])
        try mustRun("/usr/bin/sudo", ["/bin/rm", "-f", daemonPath])

        step(5, total, "Restoring sleep…")
        try mustRun("/usr/bin/sudo", ["/usr/bin/pmset", "-a", "disablesleep", "0"])

        step(6, total, "Removing sudoers rule…")
        try mustRun("/usr/bin/sudo", ["/bin/rm", "-f", sudoersDest])
        print("LidAwake uninstalled.")
    }
}
