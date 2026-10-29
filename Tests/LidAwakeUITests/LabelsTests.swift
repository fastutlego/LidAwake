import Testing
import Foundation
import LidAwakeCore
@testable import LidAwakeUI

@Suite struct LabelsTests {
    @Test func reasons() {
        let expected: [ReleaseReason: String] = [
            .stale: "신호 끊김", .sessionsEnded: "작업 끝남", .maxDuration: "최대 시간 도달",
            .batteryLow: "배터리 부족", .thermalCritical: "과열", .manual: "수동 해제",
            .paused: "일시 중지", .reboot: "재부팅"]
        #expect(expected.count == 8)
        for (r, s) in expected { #expect(Labels.reasonLabel(r) == s) }
    }

    @Test func thermals() {
        #expect(Labels.thermalLabel(.nominal) == "정상")
        #expect(Labels.thermalLabel(.fair) == "약간 높음")
        #expect(Labels.thermalLabel(.serious) == "높음")
        #expect(Labels.thermalLabel(.critical) == "위험")
    }

    @Test func durations() {
        #expect(Labels.durationText(0) == "0분")
        #expect(Labels.durationText(59) == "0분")
        #expect(Labels.durationText(61) == "1분")
        #expect(Labels.durationText(3600) == "1시간")
        #expect(Labels.durationText(4320) == "1시간 12분")
        #expect(Labels.durationText(-500) == "0분")
    }

    @Test func remaining() {
        var s = State()
        let now = Date()
        #expect(Labels.remainingText(state: s, onAC: false, config: .default, now: now) == "—")
        s.leases["a"] = Lease(session: "a", agent: "claude", startedAt: now, lastSeen: now)
        s.awakeSince = now.addingTimeInterval(-1680)
        #expect(Labels.remainingText(state: s, onAC: true, config: .default, now: now) == "7시간 32분")
        // On battery the budget counts from the unplug, not from awakeSince.
        s.awakeSince = now.addingTimeInterval(-3 * 3600)
        s.onBatterySince = now.addingTimeInterval(-1680)
        #expect(Labels.remainingText(state: s, onAC: false, config: .default, now: now) == "1시간 32분")
        // Just unplugged, policy hasn't recorded it yet: full battery budget.
        s.onBatterySince = nil
        #expect(Labels.remainingText(state: s, onAC: false, config: .default, now: now) == "2시간")
    }
}
