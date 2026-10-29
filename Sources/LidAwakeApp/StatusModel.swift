import Foundation
import Observation
import ServiceManagement
import UserNotifications
import LidAwakeCore

@MainActor @Observable final class StatusModel {
    var state: State
    var env: Environment
    var config: Config
    var loginEnabled = SMAppService.mainApp.status == .enabled

    private let store: StateStore
    private let probe = MacProbe()
    private let paths: Paths
    private var notificationsAsked = false

    init() {
        let paths = Paths.current()
        self.paths = paths
        self.store = StateStore(paths: paths)
        self.state = store.read()
        self.env = probe.environment()
        self.config = Config.load(from: paths.config)
    }

    func refreshLoginItem() { loginEnabled = SMAppService.mainApp.status == .enabled }

    var isAwake: Bool { !state.leases.isEmpty }

    /// Reads state only; never makes policy decisions.
    func refresh() {
        let old = state
        let new = store.read()
        let newEnv = probe.environment()
        config = Config.load(from: paths.config)
        state = new
        env = newEnv

        if !new.leases.isEmpty, newEnv.thermal >= .serious,
           (old.lastThermal ?? 0) < ThermalLevel.serious.rawValue {
            notify(title: "LidAwake", body: "기기 온도가 \(Self.thermalLabel(newEnv.thermal))입니다.")
        }
        if old.lastError == nil, let err = new.lastError {
            notify(title: "LidAwake 권한 오류", body: "lidawake install을 다시 실행하세요. (\(err))")
        }
    }

    func releaseAll() { runEngine(.releaseAll) }
    func togglePause() { runEngine(state.paused ? .resume : .pause) }

    private func runEngine(_ cmd: Command) {
        Task.detached { [weak self] in
            let result = Engine.live().run(cmd)
            await MainActor.run { self?.state = result; self?.refresh() }
        }
    }

    var remainingText: String {
        guard let since = state.awakeSince, isAwake else { return "—" }
        let max = env.onAC ? config.maxOnAC : config.maxOnBattery
        return Self.durationText(max - Date().timeIntervalSince(since))
    }

    func elapsedText(_ lease: Lease) -> String {
        Self.durationText(Date().timeIntervalSince(lease.startedAt))
    }

    var sortedLeases: [Lease] { state.leases.values.sorted { $0.startedAt < $1.startedAt } }

    // MARK: - Labels

    nonisolated static func durationText(_ seconds: TimeInterval) -> String {
        let total = Int(Swift.max(0, seconds)) / 60
        let h = total / 60, m = total % 60
        if h > 0 { return m > 0 ? "\(h)시간 \(m)분" : "\(h)시간" }
        return "\(m)분"
    }

    nonisolated static func thermalLabel(_ t: ThermalLevel) -> String {
        switch t {
        case .nominal: "정상"
        case .fair: "약간 높음"
        case .serious: "높음"
        case .critical: "위험"
        }
    }

    nonisolated static func reasonLabel(_ r: ReleaseReason) -> String {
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

    // MARK: - Notifications

    private func notify(title: String, body: String) {
        let center = UNUserNotificationCenter.current()
        Task {
            if !notificationsAsked {
                notificationsAsked = true
                _ = try? await center.requestAuthorization(options: [.alert])
            }
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized else { return }
            let c = UNMutableNotificationContent()
            c.title = title
            c.body = body
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }
}
