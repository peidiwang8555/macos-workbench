import Foundation

// Shared by the privileged helper and hardware-free tests. Only this type writes
// fan keys. The UI cannot submit arbitrary keys or shell commands to the helper.
final class FanController {
    private let hardware: FanHardware
    private let pause: (TimeInterval) -> Void
    private(set) var targets: [Int: Double] = [:]
    private(set) var lastNotice = ""
    private var diagnosticAcquired = false
    private var restoring = false
    var hasControl: Bool { !targets.isEmpty || diagnosticAcquired || restoring }

    init(hardware: FanHardware, pause: @escaping (TimeInterval) -> Void = Thread.sleep(forTimeInterval:)) {
        self.hardware = hardware
        self.pause = pause
    }

    static func validate(rpm: Double, fan: FanReading) throws {
        guard fan.canControl, let minimum = fan.minimum, let maximum = fan.maximum else {
            throw WorkbenchError.message("这只风扇缺少可靠的控制范围，只能监测。")
        }
        guard rpm.isFinite, (minimum...maximum).contains(rpm), rpm.rounded() == rpm else {
            throw WorkbenchError.message("转速必须是 \(Int(minimum))–\(Int(maximum)) RPM 之间的整数。")
        }
    }

    private func checkTemperature(_ snapshot: HardwareSnapshot) throws {
        guard snapshot.unreliableChipSensors.isEmpty else {
            throw WorkbenchError.message("芯片传感器返回异常高值，已停止手动控制。")
        }
        guard let hottest = snapshot.hottest, snapshot.average("CPU") != nil, snapshot.average("GPU") != nil else {
            throw WorkbenchError.message("芯片温度不可用，已停止手动控制。")
        }
        guard hottest < 90 else {
            throw WorkbenchError.message("芯片传感器达到 90°C，已交还系统控制。")
        }
    }

    func set(fan id: Int, rpm: Double) throws {
        try set(fans: [id], rpm: rpm)
    }

    private func selectedFans(_ ids: [Int], in snapshot: HardwareSnapshot) throws -> [FanReading] {
        let unique = Set(ids)
        let fans = snapshot.fans.filter { unique.contains($0.id) }.sorted { $0.id < $1.id }
        guard !unique.isEmpty, fans.count == unique.count else {
            throw WorkbenchError.message("请选择有效的风扇。")
        }
        return fans
    }

    func set(fans ids: [Int], rpm: Double) throws {
        if restoring { try restoreAll() }
        let snapshot = try HardwareReader.snapshot(hardware)
        let fans = try selectedFans(ids, in: snapshot)
        // Validate every selected fan before the first write, so an incompatible
        // range on a later fan cannot leave an earlier fan partially applied.
        for fan in fans { try Self.validate(rpm: rpm, fan: fan) }
        try checkTemperature(snapshot)
        guard !snapshot.fans.contains(where: { $0.mode == 1 && targets[$0.id] == nil }) else {
            throw WorkbenchError.message("有风扇正由其他程序手动控制，请先恢复自动。")
        }
        let keyedFans = try fans.map { ($0, try HardwareReader.modeKey($0.id, on: hardware)) }
        let deadline = Date().addingTimeInterval(8)
        lastNotice = ""
        do {
            for (fan, modeKey) in keyedFans {
                let id = fan.id
                targets[id] = rpm // Roll back even if a write only partially succeeds.
                if fan.mode != 1 {
                    if let diagnostic = try? hardware.read("Ftst") {
                        guard diagnostic == 0 || diagnosticAcquired else {
                            throw WorkbenchError.message("风扇接口已被其他程序占用。")
                        }
                        diagnosticAcquired = true
                        try hardware.write("Ftst", value: 1)
                    }
                    var unlocked = false
                    for _ in 0..<80 {
                        guard Date() < deadline else { break }
                        try checkTemperature(HardwareReader.snapshot(hardware))
                        _ = try? hardware.write(modeKey, value: 1)
                        pause(0.1)
                        // A successful write call alone is not confirmation.
                        if (try? hardware.read(modeKey)) == 1 {
                            unlocked = true
                            break
                        }
                    }
                    guard unlocked else { throw WorkbenchError.message("系统尚未释放风扇控制权，请稍后重试。") }
                }
                try hardware.write("F\(id)Tg", value: rpm)
                guard try hardware.read(modeKey) == 1 else {
                    throw WorkbenchError.message("系统未确认手动模式，已撤销本次设置。")
                }
            }
        } catch {
            let original = error.localizedDescription
            lastNotice = original
            do { try restoreAll() }
            catch {
                lastNotice = "\(original) 自动恢复仍在重试：\(error.localizedDescription)"
                throw WorkbenchError.message(lastNotice)
            }
            throw WorkbenchError.message(original)
        }
    }

    func restore(fans ids: [Int]) throws {
        let fans = try selectedFans(ids, in: HardwareReader.snapshot(hardware))
        guard !fans.contains(where: { $0.mode == 1 && targets[$0.id] == nil }) else {
            throw WorkbenchError.message("所选风扇由其他程序手动控制，请先在该程序中恢复自动。")
        }
        lastNotice = ""
        let deadline = Date().addingTimeInterval(3)
        do {
            for fan in fans { try restoreOwnedFan(fan.id, deadline: deadline) }
            if targets.isEmpty { try releaseDiagnostic(deadline: deadline) }
        } catch { restoring = true; throw error }
    }

    func restore(fan id: Int) throws {
        guard targets[id] != nil else { return }
        let deadline = Date().addingTimeInterval(3)
        do {
            try restoreOwnedFan(id, deadline: deadline)
            if targets.isEmpty { try releaseDiagnostic(deadline: deadline) }
        } catch { restoring = true; throw error }
    }

    private func isAutomatic(_ modeKey: String) throws -> Bool {
        let mode = try hardware.read(modeKey)
        return mode == 0 || mode == 3
    }

    private func restoreOwnedFan(_ id: Int, deadline: Date) throws {
        guard targets[id] != nil else { return }
        let modeKey = try HardwareReader.modeKey(id, on: hardware)
        // Mode 3 is already system control. Firmware may reject an unnecessary
        // write of mode 0 with 0x82, so acknowledge the observed automatic state.
        if try isAutomatic(modeKey) {
            targets.removeValue(forKey: id)
            return
        }
        var writeError: Error?
        do {
            try hardware.write(modeKey, value: 0)
            try hardware.write("F\(id)Tg", value: 0)
        } catch { writeError = error }
        for _ in 0..<30 {
            if try isAutomatic(modeKey) {
                targets.removeValue(forKey: id)
                return
            }
            guard Date() < deadline else { break }
            pause(0.1)
        }
        throw writeError ?? WorkbenchError.message("系统尚未确认风扇 \(id + 1) 恢复自动，正在重试。")
    }

    private func releaseDiagnostic(deadline: Date) throws {
        guard diagnosticAcquired else { return }
        if (try? hardware.read("Ftst")) == 0 {
            diagnosticAcquired = false
            return
        }
        var writeError: Error?
        do { try hardware.write("Ftst", value: 0) }
        catch { writeError = error }
        for _ in 0..<30 {
            if (try? hardware.read("Ftst")) == 0 {
                diagnosticAcquired = false
                return
            }
            guard Date() < deadline else { break }
            pause(0.1)
        }
        throw writeError ?? WorkbenchError.message("系统尚未确认释放风扇控制，正在重试。")
    }

    // Never clear ownership after a failed restore: the watchdog must retry it.
    func restoreAll() throws {
        restoring = true
        var failures: [String] = []
        let deadline = Date().addingTimeInterval(3)
        // Hand the global diagnostic state back first. The OS may already have
        // reclaimed it after sleep or a failed command; readback is authoritative.
        do { try releaseDiagnostic(deadline: deadline) }
        catch { failures.append(error.localizedDescription) }
        for id in targets.keys.sorted() {
            do { try restoreOwnedFan(id, deadline: deadline) }
            catch { failures.append(error.localizedDescription) }
        }
        restoring = !failures.isEmpty
        if let failure = failures.first { throw WorkbenchError.message("恢复自动模式失败：\(failure)") }
    }

    func watchdog(heartbeatAge: TimeInterval, appAlive: Bool) {
        guard hasControl else { return }
        if restoring {
            do { try restoreAll() }
            catch { if lastNotice.isEmpty { lastNotice = error.localizedDescription } }
            return
        }
        do {
            guard appAlive, heartbeatAge < 8 else {
                lastNotice = "工作台已退出或连接超时，已恢复系统自动控制。"
                try restoreAll()
                return
            }
            let snapshot = try HardwareReader.snapshot(hardware)
            try checkTemperature(snapshot)
            for id in targets.keys {
                guard let fan = snapshot.fans.first(where: { $0.id == id }), fan.mode == 1 else {
                    throw WorkbenchError.message("系统已重新接管风扇，手动控制已停止。")
                }
            }
        } catch {
            lastNotice = error.localizedDescription
            try? restoreAll()
        }
    }
}
