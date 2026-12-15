import Foundation
import LidAwakeCore

// Hook-path commands never write to stdout/stderr and always exit 0.
// Only `status` and `install`/`uninstall` print.

let args = Array(CommandLine.arguments.dropFirst())

func value(_ flag: String) -> String? {
    guard let i = args.firstIndex(of: flag), i + 1 < args.count, !args[i + 1].hasPrefix("--") else { return nil }
    return args[i + 1]
}

func readStdin() -> Data {
    isatty(0) == 0 ? ((try? FileHandle.standardInput.readToEnd()) ?? nil) ?? Data() : Data()
}

func sessionFromStdin(_ data: Data) -> String? {
    struct S: Decodable { var session_id: String? }
    return (try? JSONDecoder().decode(S.self, from: data))?.session_id.flatMap { $0.isEmpty ? nil : $0 }
}

func ago(_ d: Date, _ now: Date) -> String {
    let s = Int(now.timeIntervalSince(d))
    return s < 60 ? "\(s)s" : s < 3600 ? "\(s / 60)m" : "\(s / 3600)h\(s % 3600 / 60)m"
}

func printStatus(json: Bool) {
    let state = StateStore(paths: Paths.current()).read()
    if json {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys, .prettyPrinted]
        print(String(decoding: (try? enc.encode(state)) ?? Data("{}".utf8), as: UTF8.self))
        return
    }
    let now = Date()
    let env = MacProbe().environment()
    let iso = ISO8601DateFormatter()
    print("engaged: \(state.engaged ? "yes" : "no")")
    print("paused: \(state.paused ? "yes" : "no")")
    if state.leases.isEmpty { print("leases: none") }
    for l in state.leases.values.sorted(by: { $0.session < $1.session }) {
        print("lease: \(l.agent) \(l.session) age=\(ago(l.startedAt, now)) seen=\(ago(l.lastSeen, now)) ago")
    }
    if let a = state.awakeSince { print("awakeSince: \(iso.string(from: a))") }
    if let r = state.lastRelease { print("lastRelease: \(r.reason.rawValue) at \(iso.string(from: r.at))") }
    if let e = state.lastError { print("lastError: \(e)") }
    print("battery: \(env.batteryPercent.map { "\($0)%" } ?? "n/a") ac: \(env.onAC ? "yes" : "no") thermal: \(env.thermal)")
}

switch args.first {
case "status":
    printStatus(json: args.contains("--json"))
case "install", "uninstall":
    var size: UInt32 = 0
    _ = _NSGetExecutablePath(nil, &size)
    var buf = [CChar](repeating: 0, count: Int(size))
    _ = _NSGetExecutablePath(&buf, &size)
    let cli = URL(fileURLWithPath: String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)).resolvingSymlinksInPath().standardizedFileURL.path
    if cli.contains("/.build/") {
        FileHandle.standardError.write(Data("warning: hooks and watchdog will point into a build folder; prefer scripts/install.sh\n".utf8))
    }
    let installer = Installer(cliPath: cli)
    do {
        if args[0] == "install" { try installer.install() } else { try installer.uninstall() }
    } catch {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
        exit(1)
    }
case "hook":
    let data = readStdin()
    let result = HookMapper.evaluate(stdin: data, agent: value("--agent"))
    if let cmd = result.command {
        Engine.live().run(cmd)
    }
    if let out = result.stdout {
        FileHandle.standardOutput.write(Data(out.utf8))
    }
case "run":
    guard let opts = Runner.parseArgs(Array(args.dropFirst())) else {
        FileHandle.standardError.write(Data("usage: lidawake run [--agent <name>] [--session <id>] [--grace] [--] <command> [args...]\n".utf8))
        exit(2)
    }
    exit(Runner.execute(opts, engine: Engine.live()))
case "acquire", "renew", "release":
    let verb = args[0]
    if verb == "release", args.contains("--all") {
        Engine.live().run(.releaseAll)
        break
    }
    let session = value("--session") ?? sessionFromStdin(readStdin())
    guard let session else { break }
    let agent = value("--agent") ?? "claude"
    switch verb {
    case "acquire":
        Engine.live().run(.acquire(session: session, agent: agent))
    case "renew":
        let tool: ToolEvent? = value("--tool-start").map { .start($0) } ?? value("--tool-end").map { .end($0) }
        Engine.live().run(.renew(session: session, agent: agent, tool: tool))
    default:
        Engine.live().run(.release(session: session, grace: args.contains("--grace")))
    }
case "pause": Engine.live().run(.pause)
case "resume": Engine.live().run(.resume)
case "enforce": Engine.live().run(.enforce)
default:
    FileHandle.standardError.write(Data("usage: lidawake hook|run|acquire|renew|release|pause|resume|enforce|status [--json]|install|uninstall\n".utf8))
    exit(2)
}
exit(0)
