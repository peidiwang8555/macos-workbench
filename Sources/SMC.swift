import Foundation
import IOKit

enum WorkbenchError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let message): return message }
    }
}

protocol FanHardware: AnyObject {
    func read(_ key: String) throws -> Double
    func write(_ key: String, value: Double) throws
}

// The AppleSMC user-client ABI is an 80-byte C message. Use explicit offsets,
// since the layout of a native Swift struct is not a C ABI guarantee.
final class SMC: FanHardware {
    private var connection: io_connect_t = 0
    private var metadata: [String: (size: Int, type: String)] = [:]

    init() throws {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw WorkbenchError.message("这台 Mac 未提供 AppleSMC 接口。") }
        defer { IOObjectRelease(service) }
        let result = IOServiceOpen(service, mach_task_self_, 0, &connection)
        guard result == KERN_SUCCESS else {
            throw WorkbenchError.message("无法连接温度与风扇接口（IOKit \(result)）。")
        }
    }

    deinit { if connection != 0 { IOServiceClose(connection) } }

    static func fourCC(_ key: String) -> UInt32 {
        key.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    private func call(key: String, operation: UInt8, size: Int = 0, bytes: [UInt8] = []) throws -> [UInt8] {
        guard key.utf8.count == 4, (0...32).contains(size) else {
            throw WorkbenchError.message("无效的 SMC 请求。")
        }
        var input = [UInt8](repeating: 0, count: 80)
        var keyCode = Self.fourCC(key)
        var dataSize = UInt32(size)
        withUnsafeBytes(of: &keyCode) { input.replaceSubrange(0..<4, with: $0) }
        withUnsafeBytes(of: &dataSize) { input.replaceSubrange(28..<32, with: $0) }
        input[42] = operation
        for (index, byte) in bytes.prefix(32).enumerated() { input[48 + index] = byte }
        var output = [UInt8](repeating: 0, count: 80)
        var outputSize = 80
        let status = input.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { destination in
                IOConnectCallStructMethod(connection, 2, source.baseAddress, 80,
                                          destination.baseAddress, &outputSize)
            }
        }
        guard status == KERN_SUCCESS, outputSize == 80, output[40] == 0 else {
            throw WorkbenchError.message("SMC \(key) 失败（IOKit \(status)，固件 0x\(String(output[40], radix: 16))）。")
        }
        return output
    }

    private func info(_ key: String) throws -> (size: Int, type: String) {
        if let cached = metadata[key] { return cached }
        let bytes = try call(key: key, operation: 9)
        let size = bytes[28..<32].withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self)) }
        let code = bytes[32..<36].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let type = String(bytes: [UInt8((code >> 24) & 255), UInt8((code >> 16) & 255),
                                  UInt8((code >> 8) & 255), UInt8(code & 255)], encoding: .ascii) ?? ""
        guard (1...32).contains(size) else { throw WorkbenchError.message("SMC \(key) 数据长度无效。") }
        metadata[key] = (size, type)
        return (size, type)
    }

    static func decode(type: String, bytes: [UInt8]) throws -> Double {
        let value: Double
        switch (type, bytes.count) {
        case ("flt ", 4...):
            value = bytes.withUnsafeBytes { Double($0.loadUnaligned(as: Float.self)) }
        case ("fpe2", 2...):
            value = Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1])) / 4
        case ("sp78", 2...):
            value = Double(Int16(bitPattern: UInt16(bytes[0]) << 8 | UInt16(bytes[1]))) / 256
        case ("ui8 ", 1...): value = Double(bytes[0])
        case ("ui16", 2...): value = Double(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        case ("ui32", 4...): value = Double(bytes.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        default: throw WorkbenchError.message("未支持的 SMC 数据格式：\(type)。")
        }
        guard value.isFinite else { throw WorkbenchError.message("SMC 返回了无效读数。") }
        return value
    }

    static func encode(type: String, value: Double) throws -> [UInt8] {
        guard value.isFinite, value >= 0 else { throw WorkbenchError.message("无效的风扇控制数值。") }
        switch type {
        case "flt ":
            guard value <= Double(Float.greatestFiniteMagnitude) else { break }
            var number = Float(value)
            return withUnsafeBytes(of: &number) { Array($0) }
        case "fpe2":
            guard value <= 16383 else { break }
            let number = UInt16((value * 4).rounded())
            return [UInt8(number >> 8), UInt8(number & 255)]
        case "ui8 ":
            guard value <= 255, value.rounded() == value else { break }
            return [UInt8(value)]
        default: break
        }
        throw WorkbenchError.message("控制值超出格式 \(type) 的范围。")
    }

    func read(_ key: String) throws -> Double {
        let metadata = try info(key)
        let output = try call(key: key, operation: 5, size: metadata.size)
        return try Self.decode(type: metadata.type, bytes: Array(output[48..<(48 + metadata.size)]))
    }

    func write(_ key: String, value: Double) throws {
        let metadata = try info(key)
        let bytes = try Self.encode(type: metadata.type, value: value)
        guard bytes.count == metadata.size else { throw WorkbenchError.message("SMC 写入长度不匹配。") }
        _ = try call(key: key, operation: 6, size: metadata.size, bytes: bytes)
    }
}

struct FanReading: Codable, Identifiable {
    let id: Int
    let actual: Double?
    let minimum: Double?
    let maximum: Double?
    let target: Double?
    let mode: Int?
    var isAutomatic: Bool { mode == 0 || mode == 3 }
    var canControl: Bool {
        guard let minimum, let maximum, mode != nil else { return false }
        return minimum > 0 && maximum > minimum && maximum <= 20000
    }
}

struct TemperatureReading: Codable, Identifiable {
    let id: String
    let name: String
    let group: String
    let value: Double
}

struct HardwareSnapshot: Codable {
    let date: Date
    let fans: [FanReading]
    let temperatures: [TemperatureReading]
    let unreliableChipSensors: [String]
    func average(_ group: String) -> Double? {
        let values = temperatures.filter { $0.group == group }.map(\.value)
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }
    var hottest: Double? { temperatures.filter { $0.group == "CPU" || $0.group == "GPU" }.map(\.value).max() }
}

// M4-family die sensor mapping; each key is probed, and absent keys are omitted.
// See REFERENCES.md. Raw keys remain visible in the sensor list.
enum HardwareReader {
    static let cpuKeys = ["Te05", "Te0S", "Te09", "Te0H", "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y", "Tp0b", "Tp0e"]
    static let gpuKeys = ["Tg1U", "Tg1k", "Tg0K", "Tg0L", "Tg0d", "Tg0e", "Tg0j", "Tg0k", "Tg0G", "Tg0H"]

    static func modeKey(_ id: Int, on hardware: FanHardware) throws -> String {
        if (try? hardware.read("F\(id)md")) != nil { return "F\(id)md" }
        _ = try hardware.read("F\(id)Md")
        return "F\(id)Md"
    }

    static func snapshot(_ hardware: FanHardware) throws -> HardwareSnapshot {
        let rawCount = try hardware.read("FNum")
        guard rawCount.rounded() == rawCount, (0...10).contains(rawCount) else {
            throw WorkbenchError.message("SMC 返回了无效的风扇数量。")
        }
        let fans = (0..<Int(rawCount)).map { id in
            FanReading(id: id, actual: try? hardware.read("F\(id)Ac"),
                       minimum: try? hardware.read("F\(id)Mn"), maximum: try? hardware.read("F\(id)Mx"),
                       target: try? hardware.read("F\(id)Tg"),
                       mode: (try? modeKey(id, on: hardware)).flatMap { try? hardware.read($0) }.map { Int($0) })
        }
        var temperatures: [TemperatureReading] = []
        var unreliable: [String] = []
        for (group, keys) in [("CPU", cpuKeys), ("GPU", gpuKeys), ("内存", ["Tm0p", "Tm1p", "Tm2p"]),
                              ("电池", ["TB0T", "TB1T", "TB2T"])] {
            for (index, key) in keys.enumerated() {
                guard let value = try? hardware.read(key) else { continue }
                if (group == "CPU" || group == "GPU"), value > 125 { unreliable.append(key) }
                // This M4 Pro reports 2.2/3.4°C on some inactive core keys.
                // Exclude readings below 10°C from the representative averages.
                if (10...125).contains(value) {
                    temperatures.append(.init(id: key, name: "\(group) 传感器 \(index + 1)", group: group, value: value))
                }
            }
        }
        return .init(date: Date(), fans: fans, temperatures: temperatures, unreliableChipSensors: unreliable)
    }
}
