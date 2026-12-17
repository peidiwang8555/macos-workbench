import Foundation

@main struct Probe {
    static func main() throws {
        let snapshot = try HardwareReader.snapshot(SMC())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(snapshot), as: UTF8.self))
    }
}
