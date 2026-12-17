import AVFoundation
import ScreenCaptureKit
import CoreMedia

struct AudioCaptureResult {
    let tracks: [RecordingTrack]
    let duration: Double
    let warning: String?
}

final class AudioTrackWriter {
    let file: String
    let offset: Double
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private(set) var duration: Double = 0
    private let firstTime: CMTime

    init(sample: CMSampleBuffer, directory: URL, file: String, sessionStart: Double) throws {
        guard let format = CMSampleBufferGetFormatDescription(sample),
              let description = CMAudioFormatDescriptionGetStreamBasicDescription(format) else {
            throw WorkbenchError.message("没有收到有效的音频格式。")
        }
        self.file = file
        firstTime = CMSampleBufferGetPresentationTimeStamp(sample)
        offset = max(0, firstTime.seconds - sessionStart)
        writer = try AVAssetWriter(outputURL: directory.appendingPathComponent(file), fileType: .m4a)
        input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: min(2, Int(description.pointee.mChannelsPerFrame)),
            AVEncoderBitRateKey: 128_000
        ], sourceFormatHint: format)
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else { throw WorkbenchError.message("无法保存当前音源的音频格式。") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? WorkbenchError.message("无法创建录音文件。") }
        writer.startSession(atSourceTime: firstTime)
    }

    func append(_ sample: CMSampleBuffer) throws {
        guard input.isReadyForMoreMediaData, input.append(sample) else {
            throw writer.error ?? WorkbenchError.message("录音文件写入受阻，已停止录音以保留已有内容。")
        }
        let end = CMSampleBufferGetPresentationTimeStamp(sample) + CMSampleBufferGetDuration(sample)
        if end.isNumeric { duration = max(duration, (end - firstTime).seconds) }
    }

    func finish() async throws {
        if writer.status == .writing {
            input.markAsFinished()
            await withCheckedContinuation { continuation in writer.finishWriting { continuation.resume() } }
        }
        guard writer.status == .completed else { throw writer.error ?? WorkbenchError.message("录音文件未能完整保存。") }
    }
}

final class NativeAudioCapture: NSObject, SCStreamOutput, SCStreamDelegate, AVAudioRecorderDelegate {
    var onFailure: ((String) -> Void)?
    private let directory: URL
    private let sources: RecordingSources
    private let queue = DispatchQueue(label: "com.windigo.workbench.audio-writer")
    private var stream: SCStream?
    private var microphone: AVAudioRecorder?
    private var writers: [String: AudioTrackWriter] = [:]
    private var stopped = false
    private var failure: String?
    private var sessionStart: Double = 0

    init(directory: URL, sources: RecordingSources) {
        self.directory = directory
        self.sources = sources
        super.init()
    }

    func start() async throws {
        if sources.systemAudio {
            if sources.microphone, #unavailable(macOS 15.0) {
                throw WorkbenchError.message("同时录制麦克风和系统声音需要 macOS 15 或更新版本。")
            }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first else { throw WorkbenchError.message("没有找到可录制系统声音的显示器。") }
            let configuration = SCStreamConfiguration()
            configuration.width = 2
            configuration.height = 2
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            configuration.showsCursor = false
            configuration.capturesAudio = true
            configuration.excludesCurrentProcessAudio = true
            configuration.sampleRate = 48_000
            configuration.channelCount = 2
            if #available(macOS 15.0, *) { configuration.captureMicrophone = sources.microphone }
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
            self.stream = stream
            try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
            if #available(macOS 15.0, *), sources.microphone {
                try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
            }
            sessionStart = CMClockGetTime(CMClockGetHostTimeClock()).seconds
            try await stream.startCapture()
        } else {
            let recorder = try AVAudioRecorder(url: directory.appendingPathComponent("麦克风.m4a"), settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000
            ])
            recorder.delegate = self
            microphone = recorder
            guard recorder.prepareToRecord(), recorder.record() else { throw WorkbenchError.message("麦克风录音无法启动，请检查输入设备与权限。") }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard !stopped, type != .screen, sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        let file = type == .audio ? "系统声音.m4a" : "麦克风.m4a"
        do {
            let writer: AudioTrackWriter
            if let existing = writers[file] { writer = existing }
            else {
                writer = try AudioTrackWriter(sample: sampleBuffer, directory: directory, file: file, sessionStart: sessionStart)
                writers[file] = writer
            }
            try writer.append(sampleBuffer)
        } catch {
            let format = CMSampleBufferGetFormatDescription(sampleBuffer).flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0) }
            let detail = format.map { "\(Int($0.pointee.mSampleRate)) Hz / \($0.pointee.mChannelsPerFrame) 声道" } ?? "未知格式"
            fail("\(type == .audio ? "系统声音" : "麦克风")（\(detail)）：\(error.localizedDescription)")
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { if !self.stopped { self.fail(error.localizedDescription) } }
    }

    func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        queue.async { self.fail(error?.localizedDescription ?? "麦克风录音写入失败。") }
    }

    private func fail(_ message: String) {
        guard failure == nil else { return }
        failure = message
        DispatchQueue.main.async { self.onFailure?(message) }
    }

    func stop() async -> AudioCaptureResult {
        var tracks: [RecordingTrack] = []
        var duration = microphone?.currentTime ?? 0
        microphone?.stop()
        if microphone != nil, FileManager.default.fileExists(atPath: directory.appendingPathComponent("麦克风.m4a").path) {
            tracks.append(RecordingTrack(file: "麦克风.m4a", offset: 0))
        }
        if let stream {
            do { try await stream.stopCapture() }
            catch { queue.sync { if failure == nil { failure = error.localizedDescription } } }
        }
        let active = queue.sync { () -> [AudioTrackWriter] in stopped = true; return Array(writers.values) }
        for writer in active {
            do {
                try await writer.finish()
                tracks.append(RecordingTrack(file: writer.file, offset: writer.offset))
                duration = max(duration, writer.offset + writer.duration)
            } catch { queue.sync { if failure == nil { failure = error.localizedDescription } } }
        }
        let expected = (sources.microphone ? 1 : 0) + (sources.systemAudio ? 1 : 0)
        let warning = queue.sync { failure } ?? (tracks.count < expected ? "部分音源没有收到可保存的数据，已保留收到的录音。" : nil)
        return AudioCaptureResult(tracks: tracks.sorted { $0.file < $1.file }, duration: duration, warning: warning)
    }
}
