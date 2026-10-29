import Foundation

public enum HookMapper {
    private struct Input: Decodable {
        var session_id: String?
        var hook_event_name: String?
        var tool_use_id: String?
    }

    public static func command(from stdin: Data, agent: String = "claude") -> Command? {
        guard let input = try? JSONDecoder().decode(Input.self, from: stdin),
              let session = input.session_id, !session.isEmpty,
              let event = input.hook_event_name else { return nil }
        let toolID = input.tool_use_id.flatMap { $0.isEmpty ? nil : $0 }

        switch event {
        case "UserPromptSubmit":
            return .acquire(session: session, agent: agent)
        case "PreToolUse":
            return .renew(session: session, agent: agent, tool: toolID.map { .start($0) })
        case "PostToolUse", "PostToolUseFailure":
            return .renew(session: session, agent: agent, tool: toolID.map { .end($0) })
        case "SubagentStart", "SubagentStop":
            return .renew(session: session, agent: agent, tool: nil)
        case "Stop", "StopFailure":
            return .release(session: session, grace: true)
        case "SessionEnd":
            return .release(session: session, grace: false)
        default:
            return nil
        }
    }
}
