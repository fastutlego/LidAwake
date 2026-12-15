import Foundation

public struct HookResult: Equatable, Sendable {
    public var command: Command?
    public var stdout: String?

    public init(command: Command?, stdout: String? = nil) {
        self.command = command
        self.stdout = stdout
    }
}

public enum HookMapper {
    private struct ToolCall: Decodable {
        var id: String?
    }

    private struct Input: Decodable {
        var session_id: String?
        var hook_event_name: String?
        var tool_use_id: String?
        var notification_type: String?

        var conversationId: String?
        var sessionId: String?
        var hookEventName: String?
        var toolCall: ToolCall?
        var invocationNum: Int?
        var fullyIdle: Bool?
        var terminationReason: String?
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        return s
    }

    private static func isLocalEndpoint(_ env: [String: String]) -> Bool {
        if env["ANTHROPIC_AUTH_TOKEN"] == "local" { return true }
        for key in ["ANTHROPIC_BASE_URL", "OPENAI_BASE_URL"] {
            guard let raw = env[key], !raw.isEmpty,
                  let host = URL(string: raw)?.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
            else { continue }
            if host == "127.0.0.1" || host == "localhost" || host == "::1" { return true }
        }
        return false
    }

    public static func evaluate(
        stdin: Data,
        agent: String? = nil,
        env: [String: String] = ProcessInfo.processInfo.environment
    ) -> HookResult {
        let input = try? JSONDecoder().decode(Input.self, from: stdin)
        let isAntigravityPayload = input?.hookEventName != nil || input?.conversationId != nil || input?.toolCall != nil

        let resolvedAgent = nonEmpty(agent)
            ?? nonEmpty(env["LIDAWAKE_AGENT"])
            ?? (isAntigravityPayload ? "antigravity" : (isLocalEndpoint(env) ? "local-ai" : "claude"))

        let event = nonEmpty(input?.hook_event_name) ?? nonEmpty(input?.hookEventName)
        let isAntigravity = resolvedAgent == "antigravity"

        let stdout: String?
        if isAntigravity {
            switch event {
            case "Stop": stdout = "{\"decision\":\"\"}\n"
            case "PreToolUse": stdout = nil
            default: stdout = "{}\n"
            }
        } else {
            stdout = nil
        }

        guard let session = nonEmpty(input?.session_id) ?? nonEmpty(input?.conversationId) ?? nonEmpty(input?.sessionId),
              let event else {
            return HookResult(command: nil, stdout: stdout)
        }
        let toolID = nonEmpty(input?.tool_use_id) ?? nonEmpty(input?.toolCall?.id)

        let cmd: Command?
        switch event {
        case "UserPromptSubmit", "BeforeAgent":
            cmd = .acquire(session: session, agent: resolvedAgent)
        case "PreInvocation":
            cmd = (input?.invocationNum ?? 0) == 0
                ? .acquire(session: session, agent: resolvedAgent)
                : .renew(session: session, agent: resolvedAgent, tool: nil)
        case "PostInvocation":
            cmd = .renew(session: session, agent: resolvedAgent, tool: nil)
        case "PreToolUse", "BeforeTool":
            cmd = .renew(session: session, agent: resolvedAgent, tool: toolID.map { .start($0) })
        case "PostToolUse", "PostToolUseFailure", "AfterTool":
            cmd = .renew(session: session, agent: resolvedAgent, tool: toolID.map { .end($0) })
        case "PermissionRequest":
            cmd = .renew(session: session, agent: resolvedAgent, tool: .endAll)
        case "Notification":
            cmd = input?.notification_type == "permission_prompt"
                ? .renew(session: session, agent: resolvedAgent, tool: .endAll) : nil
        case "SubagentStart", "SubagentStop":
            cmd = .renew(session: session, agent: resolvedAgent, tool: nil)
        case "Stop", "StopFailure", "AfterAgent":
            if input?.fullyIdle == false,
               input?.terminationReason != "USER_CANCELED",
               input?.terminationReason != "ERROR" {
                cmd = .renew(session: session, agent: resolvedAgent, tool: .endAll)
            } else {
                cmd = .release(session: session, grace: true)
            }
        case "SessionEnd":
            cmd = .release(session: session, grace: false)
        default:
            cmd = nil
        }
        return HookResult(command: cmd, stdout: stdout)
    }

    public static func command(from stdin: Data, agent: String? = nil, env: [String: String] = [:]) -> Command? {
        evaluate(stdin: stdin, agent: agent, env: env).command
    }
}
