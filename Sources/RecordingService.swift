import AppKit
import AVFoundation
import Darwin
import UniformTypeIdentifiers

struct RecordingRuntime: Decodable {
    let whisperPython: String
    let speakerPython: String
    let model: String
    let segmentation: String
    let embedding: String
    let ffmpeg: String

    static func load() -> RecordingRuntime? {
        guard let url = Bundle.main.url(forResource: "recording-runtime", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
    var ready: Bool {
        [whisperPython, speakerPython, ffmpeg].allSatisfy { FileManager.default.isExecutableFile(atPath: $0) }
        && [segmentation, embedding, (model as NSString).appendingPathComponent("weights.safetensors")].allSatisfy { FileManager.default.fileExists(atPath: $0) }
    }
}

@MainActor final class RecordingService: ObservableObject {
    static let shared = RecordingService()
    @Published private(set) var directory: URL?
    @Published private(set) var entries: [RecordingEntry] = []
    @Published private(set) var isRecording = false
    @Published private(set) var isPreparing = false
    @Published private(set) var isFinishing = false
    @Published private(set) var isImporting = false
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var activeJob: UUID?
    @Published private(set) var microphoneAllowed = false
    @Published private(set) var systemAllowed = false
    @Published var message: String?
    @Published var isError = false
    @Published var microphone: Bool { didSet { UserDefaults.standard.set(microphone, forKey: "recording.microphone") } }
    @Published var systemAudio: Bool { didSet { UserDefaults.standard.set(systemAudio, forKey: "recording.systemAudio") } }
    @Published var autoTranscribe: Bool { didSet { UserDefaults.standard.set(autoTranscribe, forKey: "recording.autoTranscribe") } }
    var dismissPopover: (() -> Void)?
    var sources: RecordingSources { .init(microphone: microphone, systemAudio: systemAudio) }
    var runtimeReady: Bool { RecordingRuntime.load()?.ready == true }
    var canChangeDirectory: Bool { !isRecording && !isPreparing && !isImporting && activeJob == nil && jobs.isEmpty }
    var canStart: Bool { directory != nil && !sources.isEmpty && !isPreparing && !isFinishing && !isImporting }
    var canImport: Bool { !quitting && !isRecording && !isPreparing && !isFinishing && !isImporting }
    var pendingCount: Int { jobs.count + (activeJob == nil ? 0 : 1) }
    private struct Job { let id: UUID; let transcribe: Bool }
    private var jobs: [Job] = []
    private var capture: NativeAudioCapture?
    private var activeRecording: UUID?
    private var timer: Timer?
    private var startedAt: Date?
    private var captureFailure: String?
    private var worker: Process?
    private var importTask: Task<Void, Never>?
    private var quitting = false

    private init() {
        let defaults = UserDefaults.standard
        microphone = defaults.object(forKey: "recording.microphone") as? Bool ?? true
        systemAudio = defaults.object(forKey: "recording.systemAudio") as? Bool ?? true
        autoTranscribe = defaults.object(forKey: "recording.autoTranscribe") as? Bool ?? true
        if let path = defaults.string(forKey: "recording.directory") {
            directory = URL(fileURLWithPath: path, isDirectory: true)
            do { entries = try RecordingStore.load(in: directory!) }
            catch { message = "原保存目录暂时无法读取，请重新选择目录。"; isError = true }
        }
        refreshPermissions()
    }

    func refreshPermissions() {
        microphoneAllowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        systemAllowed = CGPreflightScreenCaptureAccess()
    }
    func requestMicrophone() {
        refreshPermissions()
        guard !microphoneAllowed else { return }
        Task {
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            }
            refreshPermissions()
            if !microphoneAllowed, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
        }
    }
    func requestSystemAudio() { ScreenTools.shared.requestScreenPermission(); refreshPermissions() }

    func chooseDirectory(completion: (() -> Void)? = nil) {
        guard canChangeDirectory else { return }
        dismissPopover?()
        let panel = NSOpenPanel()
        panel.title = "选择录音保存目录"
        panel.prompt = "选择目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = directory
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                guard let self else { return }
                do {
                    let entries = try RecordingStore.load(in: url)
                    self.directory = url
                    self.entries = entries
                    UserDefaults.standard.set(url.path, forKey: "recording.directory")
                    self.message = "每次录音将按开始时间创建文件夹。"
                    self.isError = false
                    completion?()
                } catch { self.report("保存目录无法读取：\(error.localizedDescription)") }
            }
        }
    }

    func chooseAudioFile() {
        guard canImport else { return }
        guard let directory else {
            chooseDirectory { [weak self] in self?.chooseAudioFile() }
            return
        }
        dismissPopover?()
        let panel = NSOpenPanel()
        panel.title = "上传录音"
        panel.prompt = "上传并转写"
        panel.allowedContentTypes = [.audio]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        isImporting = true
        panel.begin { [weak self] response in
            guard let self else { return }
            guard response == .OK, let url = panel.url, !self.quitting else {
                self.isImporting = false
                self.processNext()
                return
            }
            AppDelegate.openRecording?()
            self.importTask = Task { await self.importAudio(from: url, in: directory) }
        }
    }

    private func importAudio(from url: URL, in directory: URL) async {
        defer { isImporting = false; importTask = nil; processNext() }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let duration: Double
            do {
                let asset = AVURLAsset(url: url)
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                duration = try await asset.load(.duration).seconds
                guard !tracks.isEmpty, duration.isFinite, duration > 0 else { throw WorkbenchError.message("无效音频") }
            } catch {
                throw WorkbenchError.message("无法读取这个录音文件，请确认文件完整且包含音频。")
            }
            var entry = try await Task.detached(priority: .utility) {
                try RecordingStore.importAudio(from: url, in: directory, duration: duration)
            }.value
            if quitting {
                entry.state = .saved
                entry.detail = "上传录音已保存，可手动转写。"
                try RecordingStore.save(entry)
            }
            entries.insert(entry, at: 0)
            if !quitting { jobs.append(Job(id: entry.id, transcribe: true)) }
            message = "已保存「\(url.lastPathComponent)」，已加入转写队列。"
            isError = false
        } catch { report("上传录音未完成：\(error.localizedDescription)") }
    }

    func toggleRecording() {
        if isRecording { Task { await stop() } }
        else if directory == nil { AppDelegate.openRecording?(); chooseDirectory() }
        else { Task { await start() } }
    }

    func start() async {
        guard canStart, !isRecording, let directory else { return }
        isPreparing = true
        defer { isPreparing = false; processNext() }
        message = nil
        captureFailure = nil
        refreshPermissions()
        if microphone && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            refreshPermissions()
        }
        guard !microphone || microphoneAllowed else { report("请允许麦克风访问后再开始录音。"); return }
        guard !systemAudio || systemAllowed else { report("录制系统声音需要屏幕录制权限，请在右侧允许系统声音。"); return }
        do {
            let entry = try RecordingStore.create(in: directory, sources: sources)
            entries.insert(entry, at: 0)
            activeRecording = entry.id
            let capture = NativeAudioCapture(directory: entry.directory, sources: sources)
            self.capture = capture
            capture.onFailure = { [weak self] detail in
                guard let self, self.activeRecording == entry.id else { return }
                self.captureFailure = detail
                if self.isRecording { Task { await self.stop() } }
            }
            try await capture.start()
            if let captureFailure { throw WorkbenchError.message(captureFailure) }
            isRecording = true
            elapsed = 0
            startedAt = Date()
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let startedAt = self.startedAt else { return }
                    self.elapsed = Date().timeIntervalSince(startedAt)
                }
            }
        } catch {
            _ = await capture?.stop()
            if let id = activeRecording { update(id) { $0.state = .failed; $0.detail = error.localizedDescription } }
            self.capture = nil
            activeRecording = nil
            report("录音未能启动：\(error.localizedDescription)")
        }
    }

    func stop() async {
        guard isRecording, !isFinishing, let capture, let id = activeRecording else { return }
        isFinishing = true
        timer?.invalidate()
        timer = nil
        update(id) { $0.state = .saving }
        let result = await capture.stop()
        self.capture = nil
        isRecording = false
        activeRecording = nil
        isFinishing = false
        elapsed = max(elapsed, result.duration)
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        do {
            guard !result.tracks.isEmpty else { throw WorkbenchError.message(result.warning ?? "没有收到可保存的声音，请检查音源。") }
            try JSONEncoder().encode(result.tracks).write(to: entry.directory.appendingPathComponent(".tracks.json"), options: .atomic)
            update(id) { $0.duration = result.duration; $0.audioWarning = result.warning; $0.detail = nil; $0.state = quitting ? .saved : .saving }
            if !quitting { jobs.append(Job(id: id, transcribe: autoTranscribe)); processNext() }
        } catch {
            update(id) { $0.state = .failed; $0.detail = error.localizedDescription }
            report("录音音轨已保留，保存未完成：\(error.localizedDescription)")
        }
    }

    func transcribe(_ id: UUID) {
        guard let entry = entries.first(where: { $0.id == id }), !entry.state.busy else { return }
        guard FileManager.default.fileExists(atPath: entry.audioURL.path) || FileManager.default.fileExists(atPath: entry.directory.appendingPathComponent(".tracks.json").path) else {
            report("这条记录没有可读取的录音文件。"); return
        }
        update(id) { $0.state = .queued; $0.detail = nil }
        jobs.append(Job(id: id, transcribe: true))
        processNext()
    }

    private func processNext() {
        guard !quitting, !isRecording, !isPreparing, !isImporting, activeJob == nil, !jobs.isEmpty else { return }
        let job = jobs.removeFirst()
        guard let entry = entries.first(where: { $0.id == job.id }) else { processNext(); return }
        activeJob = entry.id
        Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "处理已保存的录音")
            defer { ProcessInfo.processInfo.endActivity(activity); activeJob = nil; processNext() }
            do {
                guard let runtime = RecordingRuntime.load() else { throw WorkbenchError.message("没有找到本地转写环境，请重新准备录音工具。") }
                if !FileManager.default.fileExists(atPath: entry.audioURL.path) {
                    update(entry.id) { $0.state = .saving; $0.detail = "正在保存合并录音…" }
                    try await run("prepare", entry: entry, runtime: runtime)
                }
                guard job.transcribe else { update(entry.id) { $0.state = .saved; $0.detail = nil }; return }
                update(entry.id) { $0.state = .transcribing; $0.detail = "正在区分说话人…" }
                var speakerError = ""
                do { try await run("diarize", entry: entry, runtime: runtime) }
                catch {
                    if quitting { throw CancellationError() }
                    speakerError = "说话人区分未完成：\(error.localizedDescription)"
                }
                update(entry.id) { $0.detail = "正在将声音转成文字…" }
                try await run("transcribe", entry: entry, runtime: runtime, speakerError: speakerError)
                let data = try Data(contentsOf: entry.directory.appendingPathComponent(".workbench-transcript.json"))
                let result = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                let empty = result?["empty"] as? Bool == true
                let hasSpeakers = result?["has_speakers"] as? Bool == true
                update(entry.id) {
                    $0.state = empty || hasSpeakers ? .ready : .partial
                    $0.detail = empty ? "未识别到清晰的人声，原始录音已保存。" : (hasSpeakers ? nil : (speakerError.isEmpty ? "未能稳定区分说话人，可重新转写。" : speakerError))
                }
            } catch {
                update(entry.id) { $0.state = quitting ? .saved : .failed; $0.detail = quitting ? "转写尚未完成，可手动继续。" : error.localizedDescription }
            }
        }
    }

    private func run(_ command: String, entry: RecordingEntry, runtime: RecordingRuntime, speakerError: String = "") async throws {
        guard !quitting || command == "prepare" else { throw CancellationError() }
        guard let script = Bundle.main.url(forResource: "recording_worker", withExtension: "py") else { throw WorkbenchError.message("录音处理组件缺失，请重新打开最新工作台。") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command == "diarize" ? runtime.speakerPython : runtime.whisperPython)
        process.arguments = [script.path, command, "--directory", entry.directory.path, "--ffmpeg", runtime.ffmpeg,
                             "--model", runtime.model, "--segmentation", runtime.segmentation, "--embedding", runtime.embedding,
                             "--speaker-error", speakerError]
        process.environment = ProcessInfo.processInfo.environment.merging([
            "HF_HUB_OFFLINE": "1", "PYTHONDONTWRITEBYTECODE": "1", "PYTHONUNBUFFERED": "1",
            "PATH": "\((runtime.ffmpeg as NSString).deletingLastPathComponent):\(ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin")"
        ]) { _, new in new }
        process.qualityOfService = .utility
        process.currentDirectoryURL = entry.directory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let log = entry.directory.appendingPathComponent(".workbench-\(command).log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        process.standardError = handle
        worker = process
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var watchdog: Task<Void, Never>?
            var timedOut = false
            process.terminationHandler = { [weak self] completed in
                handle.closeFile()
                Task { @MainActor in
                    watchdog?.cancel()
                    if self?.worker === completed { self?.worker = nil }
                    if timedOut { continuation.resume(throwing: WorkbenchError.message("后台处理超时，录音已保留，可以重试。")) }
                    else if self?.quitting == true && command != "prepare" { continuation.resume(throwing: CancellationError()) }
                    else if completed.terminationStatus == 0 { continuation.resume() }
                    else {
                        let detail = (try? String(contentsOf: log, encoding: .utf8)).map { String($0.suffix(1200)) } ?? "本地处理进程未完成。"
                        continuation.resume(throwing: WorkbenchError.message(detail))
                    }
                }
            }
            do {
                try process.run()
                watchdog = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(max(90, entry.duration * 2)) * 1_000_000_000)
                    guard !Task.isCancelled, process.isRunning else { return }
                    timedOut = true
                    process.terminate()
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    if !Task.isCancelled, process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
            catch { handle.closeFile(); worker = nil; continuation.resume(throwing: error) }
        }
    }

    private func update(_ id: UUID, _ change: (inout RecordingEntry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        change(&entries[index])
        do { try RecordingStore.save(entries[index]) }
        catch { report("文件状态保存失败：\(error.localizedDescription)") }
    }
    private func report(_ value: String) { message = value; isError = true }
    func reveal(_ entry: RecordingEntry) { NSWorkspace.shared.open(entry.directory) }
    func play(_ entry: RecordingEntry) { NSWorkspace.shared.open(entry.audioURL) }
    func readTranscript(_ entry: RecordingEntry) -> String? { try? String(contentsOf: entry.transcriptURL, encoding: .utf8) }

    func shutdown() async {
        quitting = true
        worker?.terminate()
        await importTask?.value
        let recording = activeRecording
        if isRecording { await stop() }
        if let id = recording, let entry = entries.first(where: { $0.id == id }),
           !FileManager.default.fileExists(atPath: entry.audioURL.path), let runtime = RecordingRuntime.load() {
            do {
                try await run("prepare", entry: entry, runtime: runtime)
                update(id) { $0.state = .saved; $0.detail = "录音已保存，可手动转写。" }
            } catch { update(id) { $0.state = .failed; $0.detail = "原始音轨已保留：\(error.localizedDescription)" } }
        }
        for job in jobs { update(job.id) { $0.state = .saved; $0.detail = "任务尚未完成，可手动转写。" } }
        jobs.removeAll()
    }
}
