import Foundation

@main enum RecordingCoreTests {
    static var checks = 0
    static func expect(_ condition: Bool, _ message: String) throws {
        guard condition else { throw WorkbenchError.message("FAIL: \(message)") }
        checks += 1
    }
    static func main() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("workbench-recording-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let date = Date(timeIntervalSince1970: 1793147400)
        let first = try RecordingStore.create(in: root, at: date, sources: RecordingSources())
        let second = try RecordingStore.create(in: root, at: date, sources: RecordingSources(microphone: false, systemAudio: true))
        try expect(first.directory != second.directory && second.name.hasSuffix("-02"), "same-second recordings never overwrite an earlier folder")
        try expect(first.sources.microphone && first.sources.systemAudio, "both sources are on by default")
        do {
            _ = try RecordingStore.create(in: root, sources: .init(microphone: false, systemAudio: false))
            throw WorkbenchError.message("FAIL: empty sources accepted")
        } catch let error as WorkbenchError {
            try expect(error.localizedDescription.contains("至少"), "empty source selection is rejected")
        }
        var finished = first
        finished.state = .ready
        finished.duration = 3723
        try RecordingStore.save(finished)
        let transcript = "[00:00:01] A：你好\n[00:00:03] B：早上好\n"
        try transcript.write(to: finished.transcriptURL, atomically: true, encoding: .utf8)
        let moved = root.appendingPathComponent("用户改名后的录音")
        try FileManager.default.moveItem(at: finished.directory, to: moved)
        let entries = try RecordingStore.load(in: root)
        let restored = entries.first { $0.id == first.id }!
        try expect(restored.directory.resolvingSymlinksInPath().path == moved.resolvingSymlinksInPath().path && restored.state == .ready && restored.duration == 3723,
                   "history survives folder rename and keeps finished state: \(restored.directory.path), \(moved.path), \(restored.state), \(restored.duration)")
        try expect(try String(contentsOf: restored.transcriptURL, encoding: .utf8) == transcript, "speaker transcript stays with the renamed folder")
        let interrupted = entries.first { $0.id == second.id }!
        try expect(interrupted.state == .saved && interrupted.detail != nil, "interrupted jobs are recoverable instead of remaining busy forever")
        try expect(RecordingStore.time(3723) == "01:02:03" && RecordingStore.time(-3) == "00:00:00", "duration formatting is bounded")
        let source = root.appendingPathComponent("已有会议.wav")
        let original = Data("source audio fixture".utf8)
        try original.write(to: source)
        let imported = try RecordingStore.importAudio(from: source, in: root, duration: 57, at: date)
        try expect(imported.state == .queued && imported.duration == 57 && imported.sources.isEmpty && imported.sourceTitle == "上传录音",
                   "uploaded files queue for transcription without enabling capture sources")
        try expect(try Data(contentsOf: imported.directory.appendingPathComponent("原始录音.wav")) == original && Data(contentsOf: source) == original,
                   "upload keeps an unchanged copy and never moves the selected source")
        let tracks = try JSONDecoder().decode([RecordingTrack].self, from: Data(contentsOf: imported.directory.appendingPathComponent(".tracks.json")))
        try expect(tracks.count == 1 && tracks[0].file == "原始录音.wav" && tracks[0].offset == 0,
                   "upload uses the same audio preparation pipeline as captured recordings")
        let repeated = try RecordingStore.importAudio(from: source, in: root, duration: 57, at: date)
        try expect(repeated.directory != imported.directory, "repeated uploads never replace earlier recordings")
        let beforeFailure = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        do {
            _ = try RecordingStore.importAudio(from: root.appendingPathComponent("missing.wav"), in: root, duration: 57, at: date)
            throw WorkbenchError.message("FAIL: missing upload source accepted")
        } catch is CocoaError {}
        try expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == beforeFailure,
                   "failed upload leaves no incomplete recording folder")
        let restoredUpload = try RecordingStore.load(in: root).first { $0.id == imported.id }!
        try expect(restoredUpload.importedFile == source.lastPathComponent && restoredUpload.sourceTitle == "上传录音" && restored.importedFile == nil,
                   "uploaded filename persists and earlier recording manifests remain compatible")
        print("PASS: \(checks) recording storage checks; no microphone or system audio captured.")
    }
}
