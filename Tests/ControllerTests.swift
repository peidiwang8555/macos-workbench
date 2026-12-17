import Foundation

final class FakeSMC: FanHardware {
    var values: [String: Double] = ["FNum": 2, "F0Ac": 0, "F1Ac": 0,
        "F0Mn": 1350, "F1Mn": 1350, "F0Mx": 5777, "F1Mx": 5777,
        "F0Tg": 0, "F1Tg": 0, "F0Md": 3, "F1Md": 3,
        "Ftst": 0, "Te05": 40, "Tg1U": 35]
    var writes: [(String, Double)] = []
    var fail: ((String, Double) -> Bool)?
    var ignore: ((String, Double) -> Bool)?
    var requireUnlock = false
    var delayedModeWrites = 0

    func read(_ key: String) throws -> Double {
        guard let value = values[key] else { throw WorkbenchError.message("missing \(key)") }
        return value
    }
    func write(_ key: String, value: Double) throws {
        writes.append((key, value))
        if fail?(key, value) == true { throw WorkbenchError.message("injected failure \(key)") }
        if ignore?(key, value) == true { return }
        if requireUnlock, key.hasSuffix("Md"), value == 1, values["Ftst"] == 0 {
            throw WorkbenchError.message("firmware 0x82")
        }
        if key.hasSuffix("Md"), value == 1, delayedModeWrites > 0 {
            delayedModeWrites -= 1
            return
        }
        guard values[key] != nil else { throw WorkbenchError.message("missing \(key)") }
        values[key] = value
    }
}

@main struct ControllerTests {
    static func main() throws {
        var checks = 0
        func expect(_ condition: @autoclosure () throws -> Bool, _ name: String) throws {
            guard try condition() else { throw WorkbenchError.message("FAIL: \(name)") }
            checks += 1
        }
        func rejects(_ name: String, _ block: () throws -> Void) throws {
            do { try block() }
            catch { checks += 1; return }
            throw WorkbenchError.message("FAIL: \(name) unexpectedly succeeded")
        }
        func make() -> (FakeSMC, FanController) {
            let smc = FakeSMC()
            return (smc, FanController(hardware: smc, pause: { _ in }))
        }

        let floatBytes = try SMC.encode(type: "flt ", value: 2345)
        try expect(try SMC.decode(type: "flt ", bytes: floatBytes) == 2345, "little-endian float round trip")
        try expect(try SMC.decode(type: "fpe2", bytes: SMC.encode(type: "fpe2", value: 1350)) == 1350, "fpe2 round trip")
        try expect(try SMC.decode(type: "sp78", bytes: [0xff, 0x80]) == -0.5, "signed temperature")
        try expect(try SMC.decode(type: "ui16", bytes: [0x12, 0x34]) == 4660, "big-endian integer")
        try rejects("NaN encoding") { _ = try SMC.encode(type: "flt ", value: .nan) }
        try rejects("infinite float") { _ = try SMC.decode(type: "flt ", bytes: [0, 0, 0x80, 0x7f]) }
        try rejects("undersized float") { _ = try SMC.decode(type: "flt ", bytes: [0, 0]) }
        try rejects("byte overflow") { _ = try SMC.encode(type: "ui8 ", value: 256) }
        try rejects("fpe2 overflow") { _ = try SMC.encode(type: "fpe2", value: 20000) }

        for invalid in [0, 1349, 5778, -1, .nan, .infinity, 1500.5] {
            let (smc, controller) = make()
            try rejects("invalid RPM \(invalid)") { try controller.set(fan: 0, rpm: invalid) }
            try expect(smc.writes.isEmpty, "invalid RPM never touches hardware")
        }
        do {
            let (smc, controller) = make()
            try rejects("unknown fan") { try controller.set(fan: 99, rpm: 2000) }
            try expect(smc.writes.isEmpty, "unknown fan never touches hardware")
            smc.values.removeValue(forKey: "F0Mn")
            try rejects("missing min") { try controller.set(fan: 0, rpm: 2000) }
            try expect(smc.writes.isEmpty, "missing limits never touch hardware")
        }
        do {
            let (smc, controller) = make()
            smc.values.removeValue(forKey: "F0Ac")
            let snapshot = try HardwareReader.snapshot(smc)
            try expect(snapshot.fans.count == 2 && snapshot.fans[0].actual == nil, "missing actual RPM is not zero or a missing fan")
            smc.values["Te05"] = 90
            try rejects("overheat") { try controller.set(fan: 0, rpm: 2000) }
            try expect(smc.writes.isEmpty, "overheat never takes manual control")
            smc.values.removeValue(forKey: "Te05")
            smc.values.removeValue(forKey: "Tg1U")
            try rejects("missing all chip sensors") { try controller.set(fan: 0, rpm: 2000) }
        }
        do {
            let (smc, controller) = make()
            smc.values["F1Md"] = 1
            try rejects("other controller") { try controller.set(fan: 0, rpm: 2000) }
            try expect(smc.writes.isEmpty, "does not fight another controller")
        }
        do {
            let (smc, controller) = make()
            smc.values["Tp01"] = 2.2
            let snapshot = try HardwareReader.snapshot(smc)
            try expect(snapshot.average("CPU") == 40, "inactive-core low values do not corrupt average")
            smc.delayedModeWrites = 5
            try controller.set(fan: 0, rpm: 2000)
            try expect(smc.values["F0Md"] == 1, "waits for actual mode instead of successful write return")
            try controller.restoreAll()
            smc.values["Tp01"] = 150
            try rejects("out-of-range high sensor") { try controller.set(fan: 0, rpm: 2000) }
        }
        do {
            let (smc, controller) = make()
            smc.requireUnlock = true
            try controller.set(fan: 0, rpm: 2000)
            try expect(smc.values["F0Md"] == 1 && smc.values["F0Tg"] == 2000, "M4 unlock then target")
            try expect(smc.values["Ftst"] == 1 && controller.targets[0] == 2000, "diagnostic ownership recorded")
            try controller.set(fan: 1, rpm: 2400)
            try controller.restore(fan: 0)
            try expect(smc.values["F1Md"] == 1 && smc.values["Ftst"] == 1, "one fan auto preserves other controlled fan")
            try controller.restore(fan: 1)
            try expect(smc.values["Ftst"] == 0 && !controller.hasControl, "last fan releases global diagnostic mode")
        }
        do {
            let (smc, controller) = make()
            smc.requireUnlock = true
            smc.fail = { key, value in key == "F0Tg" && value == 2000 }
            try rejects("partial target failure") { try controller.set(fan: 0, rpm: 2000) }
            try expect(smc.values["F0Md"] == 0 && smc.values["Ftst"] == 0, "partial write rolls back mode and global unlock")
            try expect(!controller.hasControl, "successful rollback releases ownership")
        }
        for cause in ["heartbeat", "exit", "temperature", "missing-sensors", "firmware-reclaim"] {
            let (smc, controller) = make()
            try controller.set(fan: 0, rpm: 2000)
            if cause == "temperature" { smc.values["Te05"] = 95 }
            if cause == "missing-sensors" {
                smc.values.removeValue(forKey: "Te05"); smc.values.removeValue(forKey: "Tg1U")
            }
            if cause == "firmware-reclaim" { smc.values["F0Md"] = 3 }
            controller.watchdog(heartbeatAge: cause == "heartbeat" ? 9 : 1, appAlive: cause != "exit")
            try expect(!controller.hasControl && [0.0, 3.0].contains(smc.values["F0Md"] ?? -1), "watchdog resets on \(cause)")
            try expect(!controller.lastNotice.isEmpty, "watchdog records reason \(cause)")
        }
        do {
            let (smc, controller) = make()
            try controller.set(fan: 0, rpm: 2000)
            smc.fail = { key, value in key == "F0Md" && value == 0 }
            try rejects("restore write failure") { try controller.restoreAll() }
            try expect(controller.hasControl && controller.targets[0] != nil, "failed restore retains ownership for retry")
            smc.fail = nil
            controller.watchdog(heartbeatAge: 1, appAlive: true)
            try expect(!controller.hasControl && smc.values["F0Md"] == 0, "watchdog retries failed restore")
        }
        do {
            let (smc, controller) = make()
            smc.requireUnlock = true
            try controller.set(fan: 0, rpm: 2000)
            smc.fail = { key, value in key == "Ftst" && value == 0 }
            try rejects("diagnostic release failure") { try controller.restoreAll() }
            try expect(controller.hasControl, "failed diagnostic release retains ownership")
            smc.fail = nil
            controller.watchdog(heartbeatAge: 1, appAlive: true)
            try expect(!controller.hasControl && smc.values["Ftst"] == 0, "diagnostic release is retried")
        }
        do {
            let (smc, controller) = make()
            smc.requireUnlock = true
            try controller.set(fans: [0, 1], rpm: 2000)
            try expect(controller.targets.count == 2 && smc.values["F0Tg"] == 2000 && smc.values["F1Tg"] == 2000,
                       "one batch applies the same target to both fans")
            try controller.restore(fans: [0, 1])
            try expect(!controller.hasControl && smc.values["F0Md"] == 0 && smc.values["F1Md"] == 0,
                       "batch automatic restores both fans")
        }
        do {
            let (smc, controller) = make()
            smc.values["F1Mn"] = 2500
            try rejects("batch range mismatch") { try controller.set(fans: [0, 1], rpm: 2000) }
            try expect(smc.writes.isEmpty, "all selected ranges validated before any write")
            try rejects("empty batch") { try controller.set(fans: [], rpm: 2000) }
            try rejects("unknown fan in batch") { try controller.set(fans: [0, 99], rpm: 2000) }
            try expect(smc.writes.isEmpty, "invalid batch selection never touches hardware")
        }
        do {
            let (smc, controller) = make()
            smc.fail = { key, value in key == "F1Tg" && value == 2000 }
            try rejects("second fan write failure") { try controller.set(fans: [0, 1], rpm: 2000) }
            try expect(!controller.hasControl && smc.values["F0Md"] == 0 && smc.values["F1Md"] == 0,
                       "later fan failure rolls the entire batch back to automatic")
            try expect(smc.values["Ftst"] == 0, "failed batch releases diagnostic mode")
        }
        do {
            let (smc, controller) = make()
            smc.values.merge(["FNum": 3, "F2Ac": 0, "F2Mn": 1800, "F2Mx": 4000, "F2Tg": 0, "F2Md": 3]) { _, value in value }
            try controller.set(fans: [0, 1, 2], rpm: 2000)
            try expect(controller.targets.count == 3 && smc.values["F2Tg"] == 2000, "batch supports more than two fans")
            try controller.restore(fans: [0, 2])
            try expect(controller.targets.keys.sorted() == [1] && smc.values["F1Md"] == 1 && smc.values["Ftst"] == 1,
                       "restoring selected fans preserves another controlled fan")
            try controller.restore(fans: [1])
            try expect(!controller.hasControl && smc.values["Ftst"] == 0, "last selected fan releases global mode")
        }
        do {
            let (smc, controller) = make()
            try controller.set(fan: 0, rpm: 2000)
            smc.values["F1Md"] = 1
            smc.writes.removeAll()
            try rejects("foreign fan in automatic batch") { try controller.restore(fans: [0, 1]) }
            try expect(smc.writes.isEmpty && controller.targets[0] == 2000,
                       "automatic batch rejects foreign ownership before changing any fan")
        }
        do {
            let (smc, controller) = make()
            try controller.set(fans: [0, 1], rpm: 3000)
            smc.values["F0Md"] = 3
            smc.values["F1Md"] = 3
            smc.values["Ftst"] = 0
            smc.fail = { key, value in (key.hasSuffix("Md") || key == "Ftst") && value == 0 }
            controller.watchdog(heartbeatAge: 1, appAlive: true)
            try expect(!controller.hasControl, "system mode 3 clears ownership even when redundant auto writes return 0x82")
            smc.fail = nil
            try controller.set(fans: [0, 1], rpm: 3000)
            controller.watchdog(heartbeatAge: 1, appAlive: true)
            try expect(controller.targets.count == 2 && smc.values["F0Md"] == 1 && smc.values["F1Md"] == 1,
                       "retry after firmware reclaim is not immediately cancelled by stale recovery state")
        }
        do {
            let (smc, controller) = make()
            try controller.set(fan: 0, rpm: 3000)
            smc.fail = { key, value in key == "F0Md" && value == 0 }
            try rejects("pending restore before new target") { try controller.restoreAll() }
            smc.fail = nil
            try controller.set(fan: 0, rpm: 2500)
            controller.watchdog(heartbeatAge: 1, appAlive: true)
            try expect(controller.targets[0] == 2500 && smc.values["F0Md"] == 1,
                       "successful new target cannot retain the previous restore flag")
        }
        do {
            let (smc, controller) = make()
            try controller.set(fan: 0, rpm: 3000)
            smc.ignore = { key, value in key == "F0Md" && value == 0 }
            try rejects("unconfirmed automatic mode") { try controller.restoreAll() }
            try expect(controller.hasControl && controller.targets[0] != nil,
                       "accepted but ignored restore writes cannot falsely release ownership")
            smc.ignore = nil
            controller.watchdog(heartbeatAge: 1, appAlive: true)
            try expect(!controller.hasControl, "ignored restore can recover on a later verified retry")
        }
        print("PASS: \(checks) hardware-free checks; no real fan writes.")
    }
}
