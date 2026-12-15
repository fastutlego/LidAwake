import Foundation

public struct RunnerOptions: Equatable, Sendable {
    public var agent: String
    public var session: String
    public var grace: Bool
    public var command: String
    public var arguments: [String]

    public init(agent: String, session: String, grace: Bool, command: String, arguments: [String]) {
        self.agent = agent
        self.session = session
        self.grace = grace
        self.command = command
        self.arguments = arguments
    }
}

public enum Runner {
    public static func parseArgs(_ args: [String], defaultSession: String = "run-\(getpid())") -> RunnerOptions? {
        var agent = "local-ai"
        var session = defaultSession
        var grace = false
        var i = 0

        while i < args.count {
            let arg = args[i]
            if arg == "--" {
                i += 1
                break
            }
            if !arg.hasPrefix("-") {
                break
            }
            switch arg {
            case "--agent":
                guard i + 1 < args.count, !args[i + 1].isEmpty, !args[i + 1].hasPrefix("--") else { return nil }
                agent = args[i + 1]
                i += 2
            case "--session":
                guard i + 1 < args.count, !args[i + 1].isEmpty, !args[i + 1].hasPrefix("--") else { return nil }
                session = args[i + 1]
                i += 2
            case "--grace":
                grace = true
                i += 1
            default:
                return nil
            }
        }

        guard i < args.count, !args[i].isEmpty else { return nil }
        return RunnerOptions(
            agent: agent,
            session: session,
            grace: grace,
            command: args[i],
            arguments: Array(args.dropFirst(i + 1))
        )
    }

    public static func execute(_ options: RunnerOptions, engine: Engine, renewInterval: TimeInterval = 60) -> Int32 {
        engine.run(.acquire(session: options.session, agent: options.agent))
        engine.run(.renew(session: options.session, agent: options.agent, tool: .start("cmd")))

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = [options.command] + options.arguments
        p.standardInput = FileHandle.standardInput
        p.standardOutput = FileHandle.standardOutput
        p.standardError = FileHandle.standardError
        p.environment = ProcessInfo.processInfo.environment

        do {
            try p.run()
        } catch {
            engine.run(.release(session: options.session, grace: false))
            FileHandle.standardError.write(Data("error: failed to run \(options.command): \(error)\n".utf8))
            return 127
        }

        let childPID = p.processIdentifier
        let signals: [Int32] = [SIGINT, SIGTERM, SIGHUP]
        let signalQueue = DispatchQueue(label: "com.fastutle.lidawake.runner.signals")
        var sources: [DispatchSourceSignal] = []
        for sig in signals {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
            src.setEventHandler {
                if childPID > 0 { kill(childPID, sig) }
            }
            src.resume()
            sources.append(src)
        }

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
        timer.schedule(deadline: .now() + renewInterval, repeating: renewInterval)
        timer.setEventHandler {
            engine.run(.renew(session: options.session, agent: options.agent, tool: .start("cmd")))
        }
        timer.resume()

        p.waitUntilExit()

        timer.cancel()
        for src in sources { src.cancel() }
        for sig in signals { signal(sig, SIG_DFL) }

        engine.run(.release(session: options.session, grace: options.grace))
        return p.terminationReason == .uncaughtSignal ? (128 + p.terminationStatus) : p.terminationStatus
    }
}
