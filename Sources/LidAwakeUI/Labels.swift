import Foundation
import LidAwakeCore

public enum Labels {
    public static func durationText(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds)) / 60
        let h = total / 60, m = total % 60
        if h > 0 { return m > 0 ? "\(h)시간 \(m)분" : "\(h)시간" }
        return "\(m)분"
    }

    public static func thermalLabel(_ t: ThermalLevel) -> String {
        switch t {
        case .nominal: "정상"
        case .fair: "약간 높음"
        case .serious: "높음"
        case .critical: "위험"
        }
    }

    public static func reasonLabel(_ r: ReleaseReason) -> String {
        switch r {
        case .stale: "신호 끊김"
        case .sessionsEnded: "작업 끝남"
        case .maxDuration: "최대 시간 도달"
        case .batteryLow: "배터리 부족"
        case .thermalCritical: "과열"
        case .manual: "수동 해제"
        case .paused: "일시 중지"
        case .reboot: "재부팅"
        }
    }

    /// Time left until the max awake duration; "—" without leases.
    public static func remainingText(state: State, onAC: Bool, config: Config, now: Date) -> String {
        guard !state.leases.isEmpty, let awake = state.awakeSince else { return "—" }
        let since = onAC ? awake : (state.onBatterySince ?? now)
        let max = onAC ? config.maxOnAC : config.maxOnBattery
        return durationText(max - now.timeIntervalSince(since))
    }
}
