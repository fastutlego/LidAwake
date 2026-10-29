import Foundation
import Observation
import ServiceManagement
import UserNotifications
import LidAwakeCore
import LidAwakeUI

@MainActor @Observable final class StatusModel {
    var state: State
    var env: Environment
    var config: Config
    var loginEnabled = SMAppService.mainApp.status == .enabled

    private let store: StateStore
    private let probe = MacProbe()
    private let paths: Paths
    private var notificationsAsked = false
    private var notifiedSerious = false
    private var prevError: String?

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
        let new = store.read()
        let newEnv = probe.environment()
        config = Config.load(from: paths.config)
        state = new
        env = newEnv

        // Edge detection on live in-memory values only.
        if newEnv.thermal < .serious {
            notifiedSerious = false
        } else if !new.leases.isEmpty, !notifiedSerious {
            notifiedSerious = true
            notify(title: "LidAwake", body: "기기 온도가 \(Labels.thermalLabel(newEnv.thermal))입니다.")
        }
        if prevError == nil, let err = new.lastError {
            notify(title: "LidAwake 권한 오류", body: "lidawake install을 다시 실행하세요. (\(err))")
        }
        prevError = new.lastError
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
        Labels.remainingText(state: state, onAC: env.onAC, config: config, now: Date())
    }

    func elapsedText(_ lease: Lease) -> String {
        Labels.durationText(Date().timeIntervalSince(lease.startedAt))
    }

    var sortedLeases: [Lease] { state.leases.values.sorted { $0.startedAt < $1.startedAt } }

    // MARK: - Labels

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
