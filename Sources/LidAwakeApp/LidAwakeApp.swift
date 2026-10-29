import SwiftUI
import ServiceManagement
import LidAwakeCore
import LidAwakeUI

@main
struct LidAwakeApp: App {
    @SwiftUI.State private var model = StatusModel()
    private let timer = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    init() {
        let key = "didAutoRegisterLoginItem"
        if !UserDefaults.standard.bool(forKey: key) {
            UserDefaults.standard.set(true, forKey: key)
            try? SMAppService.mainApp.register()
        }
    }

    var body: some Scene {
        MenuBarExtra {
            menu
        } label: {
            Image(systemName: model.isAwake ? "cup.and.saucer.fill" : "moon.zzz")
                .onReceive(timer) { _ in
                    model.refresh()
                    model.refreshLoginItem()
                }
                .task { model.refresh() }
        }
        .menuBarExtraStyle(.menu)
    }

    @ViewBuilder private var menu: some View {
        let s = model.state
        Text(model.isAwake ? "깨어 있음" : (s.paused ? "일시 중지됨" : "대기 중"))
        if s.lastError != nil {
            Text("⚠︎ 권한 오류: lidawake install을 다시 실행하세요")
        }
        if model.isAwake {
            Divider()
            ForEach(model.sortedLeases, id: \.session) { lease in
                Text("\(lease.agent) · \(lease.session) · \(model.elapsedText(lease))")
            }
            Text("남은 시간: \(model.remainingText)")
        }
        Divider()
        Text("배터리 \(model.env.batteryPercent.map { "\($0)%" } ?? "—") (하한 \(model.config.batteryFloorPercent)%)")
        Text("온도: \(Labels.thermalLabel(model.env.thermal))")
        if let r = s.lastRelease {
            Text("마지막 해제: \(Labels.reasonLabel(r.reason))")
        }
        Divider()
        Button("지금 모두 해제") { model.releaseAll() }
        Button(s.paused ? "재개" : "일시 중지") { model.togglePause() }
        Toggle("로그인 시 실행", isOn: Binding(
            get: { model.loginEnabled },
            set: { on in
                if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
                model.refreshLoginItem()
            }))
        Divider()
        Button("종료") { NSApplication.shared.terminate(nil) }
    }
}
