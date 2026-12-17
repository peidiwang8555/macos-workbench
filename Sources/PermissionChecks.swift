import AppKit
import AVFoundation
import ApplicationServices
import ServiceManagement

extension WorkbenchMain {
    static func setupFanService() throws {
        let service = SMAppService.daemon(plistName: ControlIPC.serviceLabel + ".plist")
        if service.status != .enabled && service.status != .requiresApproval { try service.register() }
        try permissionStatus()
        if service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
    }

    static func permissionStatus() throws {
        let service = SMAppService.daemon(plistName: ControlIPC.serviceLabel + ".plist")
        let states: [SMAppService.Status: String] = [.notRegistered: "notRegistered", .enabled: "enabled", .requiresApproval: "requiresApproval", .notFound: "notFound"]
        let microphoneStates: [AVAuthorizationStatus: String] = [.notDetermined: "notDetermined", .authorized: "authorized", .denied: "denied", .restricted: "restricted"]
        let result: [String: Any] = [
            "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            "screenCapture": CGPreflightScreenCaptureAccess(),
            "accessibility": AXIsProcessTrusted(),
            "microphone": microphoneStates[AVCaptureDevice.authorizationStatus(for: .audio)] ?? "unknown",
            "fanService": states[service.status] ?? "unknown"
        ]
        print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))
    }

    static func daemonClientProbe(path: String, expectsBusy: Bool) throws {
        let response = try ControlIPC.send(.init(operation: "status"), path: path)
        guard response.success != expectsBusy else { throw WorkbenchError.message("风扇服务会话隔离检查失败。") }
        if !expectsBusy {
            guard try ControlIPC.send(.init(operation: "end"), path: path).success else {
                throw WorkbenchError.message("风扇服务未释放会话。")
            }
        }
    }

    static func daemonSelfTest() throws {
        let directory = URL(fileURLWithPath: "/private/tmp/workbench-\(UUID().uuidString)")
        let path = directory.appendingPathComponent("control.sock").path
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let helper = Process()
        helper.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/WorkbenchFanHelper")
        helper.arguments = ["--daemon-test", path]
        helper.environment = ProcessInfo.processInfo.environment.merging(["WORKBENCH_IPC_READ_ONLY_TEST": "1"]) { _, new in new }
        try helper.run()
        defer { helper.terminate(); helper.waitUntilExit() }
        var response: ControlResponse?
        for _ in 0..<50 {
            response = try? ControlIPC.send(.init(operation: "status"), path: path)
            if response != nil { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard response?.success == true else { throw WorkbenchError.message("持久风扇服务未连接。") }
        for request in [ControlRequest(operation: "set", fan: 0, rpm: 2000),
                        ControlRequest(operation: "setMany", rpm: 2000, fans: [0, 1]),
                        ControlRequest(operation: "autoMany", fans: [0, 1])] {
            guard try !ControlIPC.send(request, path: path).success else { throw WorkbenchError.message("只读服务接受了硬件写入。") }
        }
        func probe(_ expectation: String) throws {
            let client = Process()
            client.executableURL = Bundle.main.executableURL
            client.arguments = ["--daemon-client-probe", path, expectation]
            try client.run()
            client.waitUntilExit()
            guard client.terminationStatus == 0 else { throw WorkbenchError.message("跨进程会话检查失败。") }
        }
        try probe("busy")
        guard try ControlIPC.send(.init(operation: "end"), path: path).success else { throw WorkbenchError.message("结束会话失败。") }
        try probe("available")
        try daemonClientProbe(path: path, expectsBusy: false)

        let untrusted = Process()
        untrusted.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        untrusted.arguments = ["-w", "2", "-U", path]
        let input = Pipe()
        let output = Pipe()
        untrusted.standardInput = input
        untrusted.standardOutput = output
        untrusted.standardError = FileHandle.nullDevice
        try untrusted.run()
        input.fileHandleForWriting.write(Data("{\"operation\":\"status\"}\n".utf8))
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        untrusted.waitUntilExit()
        guard data.isEmpty, helper.isRunning else { throw WorkbenchError.message("未签名客户端未被拒绝，或服务意外退出。") }
        try daemonClientProbe(path: path, expectsBusy: false)
        print("PASS: persistent service survives successive app processes, isolates sessions, rejects foreign clients and all test writes.")
    }
}
