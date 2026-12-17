import AppKit
import Foundation
import ServiceManagement

struct HistoryPoint: Identifiable {
    let id = UUID()
    let date: Date
    let cpu: Double?
    let gpu: Double?
}

private actor HardwareSampler {
    private var hardware: SMC?
    func read() throws -> HardwareSnapshot {
        do {
            if hardware == nil { hardware = try SMC() }
            return try HardwareReader.snapshot(hardware!)
        } catch { hardware = nil; throw error }
    }
}

@MainActor final class Monitor: ObservableObject {
    @Published var snapshot: HardwareSnapshot?
    @Published var history: [HistoryPoint] = []
    @Published var error: String?
    private let sampler = HardwareSampler()
    private var reading = false
    private var timer: Timer?
    let chip = Monitor.sysctl("machdep.cpu.brand_string") ?? "Apple Silicon"
    let model = Monitor.sysctl("hw.model") ?? "Mac"

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        guard !reading else { return }
        reading = true
        Task {
            do {
                let value = try await sampler.read()
                snapshot = value
                error = nil
                history.append(.init(date: value.date, cpu: value.average("CPU"), gpu: value.average("GPU")))
                history.removeAll { $0.date < value.date.addingTimeInterval(-300) }
            } catch { self.error = error.localizedDescription }
            reading = false
        }
    }

    private static func sysctl(_ key: String) -> String? {
        var size = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(key, &bytes, &size, nil, 0) == 0 else { return nil }
        return String(cString: bytes)
    }
}

@MainActor final class ControlService: ObservableObject {
    static let shared = ControlService()
    @Published var connected = false
    @Published var busy = false
    @Published var controlledFans: [Int] = []
    @Published var message: String?
    @Published var isError = false
    @Published private(set) var needsApproval = false
    private let queue = DispatchQueue(label: "workbench.control", qos: .userInitiated)
    private let service = SMAppService.daemon(plistName: ControlIPC.serviceLabel + ".plist")
    private var socketPath: String?
    private var timer: Timer?
    private var shuttingDown = false

    private init() {
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.heartbeat() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification,
                                                         object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.connected else { return }
                self.perform(.init(operation: "reset"), success: "已在休眠前结束手动控制。")
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.connectIfApproved() }
        }
        Task { @MainActor [weak self] in self?.connectIfApproved() }
    }

    var competingApp: NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first {
            ($0.bundleIdentifier?.hasPrefix("com.crystalidea.macsfancontrol") == true) && !$0.isTerminated
        }
    }

    func dismissMessage() { message = nil }

    func enable() {
        guard !busy, !connected, !shuttingDown else { return }
        isError = false
        message = nil
        do {
            if service.status != .enabled && service.status != .requiresApproval { try service.register() }
        } catch {
            if service.status != .requiresApproval {
                isError = true
                message = "风扇服务注册未完成：\(error.localizedDescription)"
                return
            }
        }
        needsApproval = service.status == .requiresApproval
        if needsApproval {
            message = "请在系统设置中允许工具工作台的后台风扇服务。首次批准后，重开应用会自动连接。"
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        connectIfApproved()
    }

    private func connectIfApproved() {
        guard !busy, !connected, !shuttingDown else { return }
        needsApproval = service.status == .requiresApproval
        guard service.status == .enabled else { return }
        busy = true
        let path = ControlIPC.servicePath
        queue.async {
            do {
                var response: ControlResponse?
                for _ in 0..<50 {
                    response = try? ControlIPC.send(.init(operation: "status"), path: path)
                    if response != nil { break }
                    Thread.sleep(forTimeInterval: 0.1)
                }
                guard response?.success == true else { throw WorkbenchError.message(response?.message ?? "风扇服务尚未连接，请确认系统设置已允许后台服务后重试。") }
                DispatchQueue.main.async { [self] in
                    socketPath = path
                    controlledFans = response?.controlledFans ?? []
                    connected = true
                    busy = false
                    isError = false
                    message = "风扇服务已连接。选择转速后点击“应用”。"
                }
            } catch {
                DispatchQueue.main.async { [self] in
                    busy = false
                    isError = true
                    message = error.localizedDescription
                }
            }
        }
    }

    func apply(fan: Int, rpm: Double?) {
        if rpm != nil, competingApp != nil {
            isError = true
            message = "请先退出 Macs Fan Control，再应用转速。"
            return
        }
        perform(.init(operation: rpm == nil ? "auto" : "set", fan: fan, rpm: rpm),
                success: rpm == nil ? "风扇 \(fan + 1) 已恢复系统自动。" : "已发送目标转速，实时转速会逐步变化。")
    }

    func reset() { perform(.init(operation: "reset"), success: "本次接管的风扇已恢复系统自动。") }

    func apply(fans: [Int], rpm: Double?) {
        if rpm != nil, competingApp != nil {
            isError = true
            message = "请先退出 Macs Fan Control，再应用转速。"
            return
        }
        perform(.init(operation: rpm == nil ? "autoMany" : "setMany", rpm: rpm, fans: fans.sorted()),
                success: rpm == nil ? "所选风扇已同步恢复系统自动。" : "已向所选风扇发送相同的目标转速。")
    }

    private func perform(_ request: ControlRequest, success: String) {
        guard !busy, let path = socketPath, connected else { return }
        busy = true
        queue.async {
            let result = Result { try ControlIPC.send(request, path: path) }
            DispatchQueue.main.async { [self] in
                busy = false
                switch result {
                case .success(let response):
                    controlledFans = response.controlledFans
                    isError = !response.success
                    message = response.success ? (response.message.isEmpty ? success : response.message) : response.message
                case .failure(let error):
                    connected = false
                    isError = true
                    message = "\(error.localizedDescription) 控制助手会在连接超时后尝试恢复自动。"
                }
            }
        }
    }

    private func heartbeat() {
        guard connected, !busy, let path = socketPath else { return }
        queue.async {
            let result = Result { try ControlIPC.send(.init(operation: "status"), path: path) }
            DispatchQueue.main.async { [self] in
                switch result {
                case .success(let response):
                    controlledFans = response.controlledFans
                    if !response.message.isEmpty { message = response.message; isError = true }
                case .failure(let error):
                    connected = false
                    message = error.localizedDescription
                    isError = true
                }
            }
        }
    }

    func finish(completion: @escaping () -> Void) {
        shuttingDown = true
        guard let path = socketPath, connected else { completion(); return }
        connected = false
        queue.async {
            _ = try? ControlIPC.send(.init(operation: "end"), path: path)
            DispatchQueue.main.async { completion() }
        }
    }

}
