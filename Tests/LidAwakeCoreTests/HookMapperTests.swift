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
}
