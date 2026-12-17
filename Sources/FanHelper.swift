import Foundation
import Security
import Darwin

@main struct FanHelper {
    static func main() {
        do { try run() }
        catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    }

    static func run() throws {
        let args = CommandLine.arguments
        let testMode = ProcessInfo.processInfo.environment["WORKBENCH_IPC_READ_ONLY_TEST"] == "1"
        if args.count == 2, args[1] == "--daemon" {
            guard geteuid() == 0 else { throw WorkbenchError.message("风扇服务需要系统批准。") }
            try serve(path: ControlIPC.servicePath, owner: nil, persistent: true, testMode: false)
            return
        }
        if args.count == 3, args[1] == "--daemon-test", testMode {
            try ControlIPC.validateSessionDirectory(args[2], uid: getuid())
            try serve(path: args[2], owner: nil, persistent: true, testMode: true)
            return
        }
        guard args.count == 5, args[1] == "--serve",
              let pid = Int32(args[3]), pid > 1, let uid = UInt32(args[4]) else {
            throw WorkbenchError.message("用法：WorkbenchFanHelper --serve socket app-pid app-uid")
        }
        guard geteuid() == 0 || testMode else { throw WorkbenchError.message("风扇写入需要管理员授权。") }
        try ControlIPC.validateSessionDirectory(args[2], uid: uid)
        try serve(path: args[2], owner: (pid, uid), persistent: false, testMode: testMode)
    }

    static func applicationRequirement(persistent: Bool) throws -> SecRequirement {
        if persistent {
            // Anchor the client to the running helper's own signing team. Reading
            // a requirement from a replaceable neighbouring bundle is insufficient.
            var code: SecCode?
            var staticCode: SecStaticCode?
            var information: CFDictionary?
            var requirement: SecRequirement?
            guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
                  SecCodeCheckValidity(code, [], nil) == errSecSuccess,
                  SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
                  SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
                  let team = (information as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
                  !team.isEmpty, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
                  SecRequirementCreateWithString(("identifier \"com.windigo.workbench\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"") as CFString, [], &requirement) == errSecSuccess,
                  let requirement else { throw WorkbenchError.message("风扇服务需要稳定的 Apple 开发签名。") }
            return requirement
        }
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var staticCode: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode,
              SecStaticCodeCheckValidity(staticCode, SecCSFlags(rawValue: kSecCSStrictValidate), nil) == errSecSuccess,
              SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess,
              let requirement else { throw WorkbenchError.message("工作台签名校验失败，请重新构建。") }
        return requirement
    }

    static func serve(path: String, owner initialOwner: (pid: pid_t, uid: uid_t)?, persistent: Bool, testMode: Bool) throws {
        let requirement = try applicationRequirement(persistent: persistent)
        let server: Int32
        if persistent && !testMode {
            let descriptors = UnsafeMutablePointer<UnsafeMutablePointer<Int32>>.allocate(capacity: 1)
            defer { descriptors.deallocate() }
            var count = 0
            guard launch_activate_socket("Control", descriptors, &count) == 0 else {
                throw WorkbenchError.message("无法取得系统风扇服务连接。")
            }
            defer { free(descriptors.pointee) }
            guard count == 1 else {
                for index in 0..<count { close(descriptors.pointee[index]) }
                throw WorkbenchError.message("系统风扇服务连接配置无效。")
            }
            server = descriptors.pointee[0]
        } else {
            server = socket(AF_UNIX, SOCK_STREAM, 0)
            guard server >= 0 else { throw WorkbenchError.message("无法启动控制服务。") }
            var address = try ControlIPC.address(path)
            let bound = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(server, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            guard bound == 0, chmod(path, 0o600) == 0,
                  (testMode || chown(path, initialOwner!.uid, gid_t.max) == 0), listen(server, 4) == 0 else {
                close(server)
                throw WorkbenchError.message("无法建立控制会话。")
            }
        }
        defer {
            close(server)
            if !persistent || testMode {
                unlink(path)
                rmdir(URL(fileURLWithPath: path).deletingLastPathComponent().path)
            }
        }
        let flags = fcntl(server, F_GETFL, 0)
        guard flags >= 0, fcntl(server, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw WorkbenchError.message("无法配置控制会话。")
        }
        let hardware = try SMC()
        var controller = FanController(hardware: hardware)
        var owner = initialOwner
        var ownerAudit: Data?
        var lastHeartbeat = Date()
        let started = Date()
        var authenticated = false
        var lastGuard = Date.distantPast

        // Approval survives app restarts; manual fan control remains a short lease.
        // Never give a new process ownership until the old fans are safely restored.
        while true {
            let appAlive = owner.map { kill($0.pid, 0) == 0 } ?? true
            let age = Date().timeIntervalSince(lastHeartbeat)
            if Date().timeIntervalSince(lastGuard) >= 1 {
                controller.watchdog(heartbeatAge: age, appAlive: appAlive)
                if persistent, (!appAlive || age > 12), !controller.hasControl { owner = nil }
                lastGuard = Date()
            }
            if !persistent, (!appAlive || (authenticated && age > 12) || (!authenticated && Date().timeIntervalSince(started) > 20)), !controller.hasControl {
                return
            }
            let client = accept(server, nil, nil)
            if client < 0 { Thread.sleep(forTimeInterval: 0.1); continue }
            defer { close(client) }
            ControlIPC.configure(client, timeout: 2)
            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            var peerPID: pid_t = 0
            var pidSize = socklen_t(MemoryLayout<pid_t>.size)
            var token = audit_token_t()
            var tokenSize = socklen_t(MemoryLayout<audit_token_t>.size)
            guard getpeereid(client, &peerUID, &peerGID) == 0,
                  getsockopt(client, SOL_LOCAL, LOCAL_PEERPID, &peerPID, &pidSize) == 0,
                  getsockopt(client, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &tokenSize) == 0,
                  persistent || (peerUID == initialOwner?.uid && peerPID == initialOwner?.pid) else { continue }
            var guest: SecCode?
            let audit = withUnsafeBytes(of: &token) { Data($0) }
            guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: audit] as CFDictionary, [], &guest) == errSecSuccess,
                  let guest, SecCodeCheckValidity(guest, [], requirement) == errSecSuccess else { continue }
            if let owner, owner.pid != peerPID || owner.uid != peerUID || (persistent && ownerAudit != audit) {
                try? ControlIPC.write(ControlResponse(success: false, message: "风扇服务正由另一个工作台会话使用。", controlledFans: []), to: client)
                continue
            }
            if owner == nil {
                controller = FanController(hardware: hardware)
                owner = (peerPID, peerUID)
                ownerAudit = audit
            }
            authenticated = true
            do {
                let request = try ControlIPC.read(ControlRequest.self, from: client)
                lastHeartbeat = Date()
                switch request.operation {
                case "status": break
                case "end":
                    if !testMode { try controller.restoreAll() }
                    if persistent { owner = nil }
                case "set":
                    guard !testMode, let fan = request.fan, let rpm = request.rpm else {
                        throw WorkbenchError.message("无效的转速请求。")
                    }
                    try controller.set(fan: fan, rpm: rpm)
                case "setMany":
                    guard !testMode, let fans = request.fans, let rpm = request.rpm else {
                        throw WorkbenchError.message("无效的同步转速请求。")
                    }
                    try controller.set(fans: fans, rpm: rpm)
                case "auto":
                    guard !testMode, let fan = request.fan else { throw WorkbenchError.message("无效的自动模式请求。") }
                    try controller.restore(fan: fan)
                case "autoMany":
                    guard !testMode, let fans = request.fans else { throw WorkbenchError.message("无效的同步自动模式请求。") }
                    try controller.restore(fans: fans)
                case "reset":
                    guard !testMode else { throw WorkbenchError.message("测试会话只允许监测。") }
                    try controller.restoreAll()
                default: throw WorkbenchError.message("不支持的控制操作。")
                }
                lastHeartbeat = Date()
                try ControlIPC.write(ControlResponse(success: true, message: controller.lastNotice,
                                                     controlledFans: controller.targets.keys.sorted()), to: client)
            } catch {
                NSLog("Workbench fan request failed: %@", error.localizedDescription)
                try? ControlIPC.write(ControlResponse(success: false, message: error.localizedDescription,
                                                      controlledFans: controller.targets.keys.sorted()), to: client)
            }
        }
    }
}
