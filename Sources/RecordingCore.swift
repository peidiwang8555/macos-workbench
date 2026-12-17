import Foundation

struct RecordingSources: Codable, Equatable {
    var microphone = true
    var systemAudio = true
    var isEmpty: Bool { !microphone && !systemAudio }
    var title: String { microphone && systemAudio ? "麦克风 + 系统声音" : (microphone ? "麦克风" : "系统声音") }
}

enum RecordingState: String, Codable {
    case recording, saving, saved, queued, transcribing, ready, partial, failed
    var title: String {
        switch self {
        case .recording: return "正在录音"
        case .saving: return "正在保存"
        case .saved: return "录音已保存"
        case .queued: return "等待转写"
        case .transcribing: return "正在转写"
        case .ready: return "转写完成"
        case .partial: return "文字已完成 · 说话人待重试"
        case .failed: return "需要重试"
        }
    }
    var busy: Bool { self == .recording || self == .saving || self == .queued || self == .transcribing }
}

struct RecordingTrack: Codable {
    let file: String
    let offset: Double
}

struct RecordingEntry: Codable, Identifiable {
    let id: UUID
    let createdAt: Date
    var directory: URL
    let sources: RecordingSources
    var importedFile: String?
    var duration: Double = 0
    var state: RecordingState = .recording
    var detail: String?
    var audioWarning: String?
    var audioURL: URL { directory.appendingPathComponent("录音.m4a") }
    var transcriptURL: URL { directory.appendingPathComponent("转写.txt") }
    var name: String { directory.lastPathComponent }
    var sourceTitle: String { importedFile == nil ? sources.title : "上传录音" }
}

enum RecordingStore {
    static let manifest = ".workbench-recording.json"
    static func create(in root: URL, at date: Date = Date(), sources: RecordingSources, importedFile: String? = nil) throws -> RecordingEntry {
        guard !sources.isEmpty || importedFile != nil else { throw WorkbenchError.message("请至少选择一个录音来源。") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let base = formatter.string(from: date)
        var suffix = 1
        while true {
            let name = suffix == 1 ? base : "\(base)-\(String(format: "%02d", suffix))"
            let directory = root.appendingPathComponent(name, isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                let entry = RecordingEntry(id: UUID(), createdAt: date, directory: directory, sources: sources, importedFile: importedFile)
                try save(entry)
                return entry
            } catch {
                if (error as NSError).code == NSFileWriteFileExistsError { suffix += 1; continue }
                throw error
            }
        }
    }
    static func importAudio(from source: URL, in root: URL, duration: Double, at date: Date = Date()) throws -> RecordingEntry {
        var entry = try create(in: root, at: date, sources: .init(microphone: false, systemAudio: false), importedFile: source.lastPathComponent)
        do {
            let original = entry.directory.appendingPathComponent("原始录音").appendingPathExtension(source.pathExtension)
            try FileManager.default.copyItem(at: source, to: original)
            try JSONEncoder().encode([RecordingTrack(file: original.lastPathComponent, offset: 0)])
                .write(to: entry.directory.appendingPathComponent(".tracks.json"), options: .atomic)
            entry.duration = duration
            entry.state = .queued
            try save(entry)
            return entry
        } catch {
            try? FileManager.default.removeItem(at: entry.directory)
            throw error
        }
    }
    static func save(_ entry: RecordingEntry) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(entry).write(to: entry.directory.appendingPathComponent(manifest), options: .atomic)
    }
    static func load(in root: URL) throws -> [RecordingEntry] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let directories = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        return directories.compactMap { directory in
            guard let data = try? Data(contentsOf: directory.appendingPathComponent(manifest)),
                  var entry = try? decoder.decode(RecordingEntry.self, from: data) else { return nil }
            entry.directory = directory
            if entry.state.busy {
                entry.state = .saved
                entry.detail = "上次任务未完成，原文件已保留，可手动转写。"
            }
            return entry
        }.sorted { $0.createdAt > $1.createdAt }
    }
    static func time(_ seconds: Double) -> String {
        let value = max(0, Int(seconds.isFinite ? seconds : 0))
        return String(format: "%02d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
    }
}
