import ServiceManagement
import SwiftUI

@MainActor final class LoginLaunchService: ObservableObject {
    @Published private(set) var status = SMAppService.Status.notRegistered
    @Published private(set) var error: String?

    var selected: Bool { status == .enabled || status == .requiresApproval }
    var needsApproval: Bool { status == .requiresApproval }

    init() { refresh() }

    func refresh() { status = SMAppService.mainApp.status }

    func setEnabled(_ enabled: Bool) {
        error = nil
        do {
            if enabled && !selected { try SMAppService.mainApp.register() }
            if !enabled && selected { try SMAppService.mainApp.unregister() }
        } catch {
            self.error = "设置未完成：\(error.localizedDescription)"
        }
        refresh()
    }

    func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}

struct LoginLaunchToggle: View {
    @ObservedObject var service: LoginLaunchService

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("开机自启", isOn: Binding(get: { service.selected }, set: { service.setEnabled($0) }))
                .toggleStyle(.checkbox).font(.system(size: 11)).foregroundStyle(ink)
                .accessibilityLabel("开机自启")
            Text(service.needsApproval ? "等待系统允许" : (service.selected ? "已开启 · 登录 Mac 时启动" : "登录 Mac 时打开工作台"))
                .font(.system(size: 9)).foregroundStyle(service.needsApproval ? .orange : muted)
                .fixedSize(horizontal: false, vertical: true)
            if service.needsApproval {
                Button("前往系统设置") { service.openSettings() }
                    .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(green)
            }
            if let error = service.error {
                Text(error).font(.system(size: 9)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
