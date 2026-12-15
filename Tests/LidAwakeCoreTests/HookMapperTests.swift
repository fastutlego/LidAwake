import Testing
import Foundation
@testable import LidAwakeCore

@Suite struct HookMapperTests {
    func map(_ json: String) -> Command? { HookMapper.command(from: Data(json.utf8)) }
    func ev(_ name: String, tool: String? = "t1") -> String {
        let t = tool.map { ",\"tool_use_id\":\"\($0)\"" } ?? ""
        return "{\"session_id\":\"s1\",\"hook_event_name\":\"\(name)\"\(t)}"
    }

    @Test func mapsEveryEvent() {
        #expect(map(ev("UserPromptSubmit")) == .acquire(session: "s1", agent: "claude"))
        #expect(map(ev("PreToolUse")) == .renew(session: "s1", agent: "claude", tool: .start("t1")))
        #expect(map(ev("PreToolUse", tool: nil)) == .renew(session: "s1", agent: "claude", tool: nil))
        #expect(map(ev("PostToolUse")) == .renew(session: "s1", agent: "claude", tool: .end("t1")))
        #expect(map(ev("PostToolUseFailure")) == .renew(session: "s1", agent: "claude", tool: .end("t1")))
        #expect(map(ev("PostToolUse", tool: nil)) == .renew(session: "s1", agent: "claude", tool: nil))
        #expect(map(ev("SubagentStart")) == .renew(session: "s1", agent: "claude", tool: nil))
        #expect(map(ev("SubagentStop")) == .renew(session: "s1", agent: "claude", tool: nil))
        #expect(map(ev("Stop")) == .release(session: "s1", grace: true))
        #expect(map(ev("StopFailure")) == .release(session: "s1", grace: true))
        #expect(map(ev("SessionEnd")) == .release(session: "s1", grace: false))
    }

    @Test func permissionEventsEndAllTools() {
        #expect(map(ev("PermissionRequest", tool: nil)) == .renew(session: "s1", agent: "claude", tool: .endAll))
        #expect(map("{\"session_id\":\"s1\",\"hook_event_name\":\"Notification\",\"notification_type\":\"permission_prompt\"}")
            == .renew(session: "s1", agent: "claude", tool: .endAll))
        #expect(map("{\"session_id\":\"s1\",\"hook_event_name\":\"Notification\",\"notification_type\":\"idle_prompt\"}") == nil)
        #expect(map(ev("Notification", tool: nil)) == nil)
    }

    @Test func invalidInputYieldsNil() {
        #expect(HookMapper.command(from: Data()) == nil)
        #expect(map("hello") == nil)
        #expect(map("{}") == nil)
        #expect(map("{\"session_id\":\"\",\"hook_event_name\":\"Stop\"}") == nil)
        #expect(map(ev("Mystery")) == nil)
    }

    @Test func extraFieldsIgnored() {
        let json = "{\"session_id\":\"s1\",\"hook_event_name\":\"PreToolUse\",\"tool_use_id\":\"x\",\"cwd\":\"/tmp\",\"tool_input\":{\"a\":[1,2]}}"
        #expect(map(json) == .renew(session: "s1", agent: "claude", tool: .start("x")))
    }

    @Test func customAgent() {
        let c = HookMapper.command(from: Data(ev("UserPromptSubmit").utf8), agent: "codex")
        #expect(c == .acquire(session: "s1", agent: "codex"))
    }

    @Test func claudeHooksEmitNoStdout() {
        let r = HookMapper.evaluate(stdin: Data(ev("UserPromptSubmit").utf8), env: [:])
        #expect(r.command == .acquire(session: "s1", agent: "claude"))
        #expect(r.stdout == nil)
    }

    @Test func antigravityHooksAndStdoutContract() {
        let pre0 = #"{"conversationId":"c1","hookEventName":"PreInvocation","invocationNum":0}"#
        let r0 = HookMapper.evaluate(stdin: Data(pre0.utf8), agent: "antigravity", env: [:])
        #expect(r0.command == .acquire(session: "c1", agent: "antigravity"))
        #expect(r0.stdout == "{}\n")

        let pre1 = #"{"conversationId":"c1","hookEventName":"PreInvocation","invocationNum":2}"#
        let r1 = HookMapper.evaluate(stdin: Data(pre1.utf8), agent: "antigravity", env: [:])
        #expect(r1.command == .renew(session: "c1", agent: "antigravity", tool: nil))
        #expect(r1.stdout == "{}\n")

        let postInv = #"{"conversationId":"c1","hookEventName":"PostInvocation"}"#
        let rPostInv = HookMapper.evaluate(stdin: Data(postInv.utf8), agent: "antigravity", env: [:])
        #expect(rPostInv.command == .renew(session: "c1", agent: "antigravity", tool: nil))
        #expect(rPostInv.stdout == "{}\n")

        let preTool = #"{"conversationId":"c1","hookEventName":"PreToolUse","toolCall":{"id":"tc1","name":"run_command"}}"#
        let rPreTool = HookMapper.evaluate(stdin: Data(preTool.utf8), agent: "antigravity", env: [:])
        #expect(rPreTool.command == .renew(session: "c1", agent: "antigravity", tool: .start("tc1")))
        #expect(rPreTool.stdout == nil)

        let postTool = #"{"conversationId":"c1","hookEventName":"PostToolUse","toolCall":{"id":"tc1","name":"run_command"}}"#
        let rPostTool = HookMapper.evaluate(stdin: Data(postTool.utf8), agent: "antigravity", env: [:])
        #expect(rPostTool.command == .renew(session: "c1", agent: "antigravity", tool: .end("tc1")))
        #expect(rPostTool.stdout == "{}\n")

        let stopIdle = #"{"conversationId":"c1","hookEventName":"Stop","fullyIdle":true,"terminationReason":"NO_TOOL_CALL"}"#
        let rStopIdle = HookMapper.evaluate(stdin: Data(stopIdle.utf8), agent: "antigravity", env: [:])
        #expect(rStopIdle.command == .release(session: "c1", grace: true))
        #expect(rStopIdle.stdout == "{\"decision\":\"\"}\n")

        let stopBusy = #"{"conversationId":"c1","hookEventName":"Stop","fullyIdle":false,"terminationReason":"NO_TOOL_CALL"}"#
        let rStopBusy = HookMapper.evaluate(stdin: Data(stopBusy.utf8), agent: "antigravity", env: [:])
        #expect(rStopBusy.command == .renew(session: "c1", agent: "antigravity", tool: .endAll))
        #expect(rStopBusy.stdout == "{\"decision\":\"\"}\n")

        let stopCanceled = #"{"conversationId":"c1","hookEventName":"Stop","fullyIdle":false,"terminationReason":"USER_CANCELED"}"#
        #expect(HookMapper.evaluate(stdin: Data(stopCanceled.utf8), agent: "antigravity", env: [:]).command == .release(session: "c1", grace: true))

        let stopErr = #"{"conversationId":"c1","hookEventName":"Stop","fullyIdle":false,"terminationReason":"ERROR"}"#
        #expect(HookMapper.evaluate(stdin: Data(stopErr.utf8), agent: "antigravity", env: [:]).command == .release(session: "c1", grace: true))

        let bad = HookMapper.evaluate(stdin: Data("not-json".utf8), agent: "antigravity", env: [:])
        #expect(bad.command == nil)
        #expect(bad.stdout == "{}\n")

        // Auto-detects Antigravity payload even without --agent
        let auto = HookMapper.evaluate(stdin: Data(pre0.utf8), env: [:])
        #expect(auto.command == .acquire(session: "c1", agent: "antigravity"))
        #expect(auto.stdout == "{}\n")
    }

    @Test func localAIEndpointAutoTagging() {
        let data = Data(ev("UserPromptSubmit").utf8)
        #expect(HookMapper.evaluate(stdin: data, env: ["ANTHROPIC_AUTH_TOKEN": "local"]).command == .acquire(session: "s1", agent: "local-ai"))
        #expect(HookMapper.evaluate(stdin: data, env: ["ANTHROPIC_BASE_URL": "http://127.0.0.1:8090"]).command == .acquire(session: "s1", agent: "local-ai"))
        #expect(HookMapper.evaluate(stdin: data, env: ["ANTHROPIC_BASE_URL": "http://localhost:11434/v1"]).command == .acquire(session: "s1", agent: "local-ai"))
        #expect(HookMapper.evaluate(stdin: data, env: ["OPENAI_BASE_URL": "http://[::1]:8090/v1"]).command == .acquire(session: "s1", agent: "local-ai"))
        #expect(HookMapper.evaluate(stdin: data, env: ["ANTHROPIC_BASE_URL": "https://api.anthropic.com"]).command == .acquire(session: "s1", agent: "claude"))
        #expect(HookMapper.evaluate(stdin: data, env: ["ANTHROPIC_BASE_URL": "http://127.0.0.1:8090", "LIDAWAKE_AGENT": "custom"]).command == .acquire(session: "s1", agent: "custom"))
    }
}
