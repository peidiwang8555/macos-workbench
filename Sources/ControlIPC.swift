import Foundation
import Darwin

struct ControlRequest: Codable {
    let operation: String
    var fan: Int? = nil
    var rpm: Double? = nil
    var fans: [Int]? = nil
}

struct ControlResponse: Codable {
    let success: Bool
    let message: String
    let controlledFans: [Int]
}

enum ControlIPC {
    static let serviceLabel = "com.windigo.workbench.fan-helper"
    static let servicePath = "/var/run/com.windigo.workbench.control.sock"

    static func validateSessionDirectory(_ path: String, uid: uid_t) throws {
        let directory = URL(fileURLWithPath: path).deletingLastPathComponent()
        var parent = stat()
        guard path == directory.appendingPathComponent("control.sock").path,
              directory.deletingLastPathComponent().path == "/private/tmp",
              directory.lastPathComponent.hasPrefix("workbench-"),
              lstat(directory.path, &parent) == 0, parent.st_uid == uid,
              parent.st_mode & S_IFMT == S_IFDIR, parent.st_mode & 0o077 == 0 else {
            throw WorkbenchError.message("控制会话目录无效。")
        }
    }

    static func address(_ path: String) throws -> sockaddr_un {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw WorkbenchError.message("本地控制连接路径过长。")
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
        }
        return address
    }

    static func configure(_ descriptor: Int32, timeout: Int = 15) {
        var duration = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &duration, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &duration, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    }

    static func write<T: Encodable>(_ value: T, to descriptor: Int32) throws {
        var bytes = Array(try JSONEncoder().encode(value))
        bytes.append(10)
        try bytes.withUnsafeBytes { buffer in
            var sent = 0
            while sent < bytes.count {
                let count = Darwin.write(descriptor, buffer.baseAddress!.advanced(by: sent), bytes.count - sent)
                guard count > 0 else { throw WorkbenchError.message("本地控制连接已中断。") }
                sent += count
            }
        }
    }

    static func read<T: Decodable>(_ type: T.Type, from descriptor: Int32) throws -> T {
        var bytes: [UInt8] = []
        var byte: UInt8 = 0
        while bytes.count < 2048 {
            guard Darwin.read(descriptor, &byte, 1) == 1 else {
                throw WorkbenchError.message("控制服务未响应，请重新启用控制。")
            }
            if byte == 10 { return try JSONDecoder().decode(type, from: Data(bytes)) }
            bytes.append(byte)
        }
        throw WorkbenchError.message("控制消息超出长度限制。")
    }

    static func send(_ request: ControlRequest, path: String) throws -> ControlResponse {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw WorkbenchError.message("无法创建本地控制连接。") }
        defer { close(descriptor) }
        configure(descriptor)
        var address = try address(path)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw WorkbenchError.message("控制会话未连接，请先启用控制。") }
        if path == servicePath {
            var peerUID: uid_t = 0
            var peerGID: gid_t = 0
            guard getpeereid(descriptor, &peerUID, &peerGID) == 0, peerUID == 0 else {
                throw WorkbenchError.message("风扇服务身份校验失败。")
            }
        }
        try write(request, to: descriptor)
        return try read(ControlResponse.self, from: descriptor)
    }
}
