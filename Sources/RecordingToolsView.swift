import SwiftUI

private let recordingAccent = Color(red: 0.96, green: 0.43, blue: 0.55)

struct RecordingToolsView: View {
    @ObservedObject var service: RecordingService
    @State private var expanded: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    eyebrow("TOOL 03 / AUDIO NOTES")
                    Text("录音与转写").font(.system(size: 29, weight: .semibold))
                    Text("先留住声音，结束后再整理成文字。").foregroundStyle(muted)
                }
                Spacer()
                Button { service.chooseAudioFile() } label: {
                    Label(service.isImporting ? "正在导入…" : "上传录音", systemImage: "square.and.arrow.up")
                }.disabled(!service.canImport).accessibilityLabel("上传录音文件")
                    .help("选择本地音频，保存到当前目录并自动转写。")
                Label(service.runtimeReady ? "本地模型已就绪" : "本地模型未就绪", systemImage: service.runtimeReady ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .font(.system(size: 10)).foregroundStyle(service.runtimeReady ? green : .orange)
            }.padding(.top, 3)

            if let message = service.message {
                HStack {
                    notice(message, error: service.isError)
                    Button { service.message = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(muted).accessibilityLabel("关闭录音提示")
                }
            }

            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 24) {
                    HStack {
                        Text("声音记录").font(.system(size: 13, weight: .semibold))
                        Spacer()
                        HStack(spacing: 6) {
                            Circle().fill(service.isRecording ? recordingAccent : muted).frame(width: 5, height: 5)
                            Text(service.isRecording ? "REC" : "READY")
                        }.font(.system(size: 9, design: .monospaced)).foregroundStyle(service.isRecording ? recordingAccent : muted)
                    }
                    HStack(spacing: 27) {
                        Button { service.toggleRecording() } label: {
                            ZStack {
                                Circle().strokeBorder(recordingAccent.opacity(service.isRecording ? 0.65 : 0.2), lineWidth: 1)
                                Circle().fill(recordingAccent.opacity(0.08)).padding(9)
                                if service.isRecording {
                                    RoundedRectangle(cornerRadius: 5).fill(recordingAccent).frame(width: 27, height: 27)
                                } else {
                                    Circle().fill(recordingAccent).frame(width: 39, height: 39)
                                }
                            }.frame(width: 110, height: 110)
                        }.buttonStyle(.plain).disabled(captureDisabled)
                            .accessibilityLabel(service.isRecording ? "停止录音" : "开始录音")
                        VStack(alignment: .leading, spacing: 12) {
                            Text(RecordingStore.time(service.elapsed)).font(.system(size: 39, weight: .light, design: .monospaced)).monospacedDigit()
                            Text(service.isPreparing ? "等待录音启动…" : service.isFinishing ? "正在保存音轨…" : service.isRecording ? "正在记录 · \(service.sources.title)" : "\(service.sources.title) · 等待开始")
                                .font(.system(size: 11)).foregroundStyle(muted)
                            Button(service.isRecording ? "停止并保存" : "开始录音") { service.toggleRecording() }
                                .buttonStyle(.borderedProminent).tint(recordingAccent).disabled(captureDisabled)
                                .accessibilityLabel(service.isRecording ? "停止并保存录音" : "开始声音录制")
                        }
                    }.padding(.vertical, 8)
                    HStack(spacing: 12) {
                        source("麦克风", detail: "记录你的声音", icon: "mic.fill", enabled: $service.microphone)
                        source("系统声音", detail: "记录电脑播放的声音", icon: "speaker.wave.2.fill", enabled: $service.systemAudio)
                    }.disabled(service.isRecording || service.isPreparing)
                    Text("两路同时开启时保留独立音轨，并生成一份合并录音。").font(.system(size: 10)).foregroundStyle(muted)
                }.padding(22).frame(maxWidth: .infinity, alignment: .leading).card()

                VStack(alignment: .leading, spacing: 19) {
                    Text("保存与处理").font(.system(size: 13, weight: .semibold))
                    VStack(alignment: .leading, spacing: 9) {
                        Label("保存目录", systemImage: "folder").font(.system(size: 11)).foregroundStyle(muted)
                        Text(service.directory?.path ?? "尚未选择目录").font(.system(size: 11)).lineLimit(3).textSelection(.enabled)
                        Button(service.directory == nil ? "选择保存目录" : "更换目录") { service.chooseDirectory() }
                            .disabled(!service.canChangeDirectory).accessibilityLabel("选择录音保存目录")
                    }
                    Rectangle().fill(line).frame(height: 1)
                    Toggle("停止后自动转写", isOn: $service.autoTranscribe).toggleStyle(.switch).font(.system(size: 11))
                    Text("关闭后，点击录音右侧的“转写”手动处理。每次录音都按开始时间创建文件夹。").font(.system(size: 10)).foregroundStyle(muted).lineSpacing(4)
                    HStack {
                        Label("麦克风", systemImage: "mic")
                        Spacer()
                        if service.microphoneAllowed { Text("已允许").foregroundStyle(green) }
                        else { Button("允许麦克风") { service.requestMicrophone() } }
                    }.font(.system(size: 10))
                    HStack {
                        Label("系统声音", systemImage: "speaker.wave.2")
                        Spacer()
                        if service.systemAllowed { Text("已允许").foregroundStyle(green) }
                        else { Button("允许系统声音") { service.requestSystemAudio() } }
                    }.font(.system(size: 10))
                    Text("系统声音使用 macOS 的屏幕录制权限。").font(.system(size: 9)).foregroundStyle(muted)
                }.padding(20).frame(width: 280, alignment: .leading).card()
            }

            VStack(alignment: .leading, spacing: 17) {
                HStack {
                    Text("录音记录").font(.system(size: 16, weight: .semibold))
                    Text("\(service.entries.count)").font(.system(size: 10, design: .monospaced)).foregroundStyle(muted)
                    Spacer()
                    if service.pendingCount > 0 {
                        ProgressView().controlSize(.small)
                        Text("\(service.pendingCount) 项后台任务").font(.system(size: 10)).foregroundStyle(muted)
                    }
                }
                if service.entries.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "waveform").font(.system(size: 29, weight: .light)).foregroundStyle(recordingAccent.opacity(0.6))
                        Text("这里会保留录音和转写记录").font(.system(size: 12))
                        Text("选择保存目录，开始录音或上传已有音频。").font(.system(size: 10)).foregroundStyle(muted)
                    }.frame(maxWidth: .infinity).padding(.vertical, 32).card()
                } else {
                    ForEach(service.entries) { entry in
                        VStack(alignment: .leading, spacing: 15) {
                            HStack(spacing: 13) {
                                Image(systemName: "waveform").font(.system(size: 19)).foregroundStyle(recordingAccent)
                                    .frame(width: 37, height: 37).background(recordingAccent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(entry.name).font(.system(size: 12, weight: .medium, design: .monospaced))
                                    Text("\(entry.sourceTitle) · \(RecordingStore.time(entry.duration)) · \(entry.state.title)")
                                        .font(.system(size: 10)).foregroundStyle(entry.state == .failed || entry.state == .partial ? .orange : muted)
                                    if let filename = entry.importedFile {
                                        Text(filename).font(.system(size: 10)).foregroundStyle(muted).lineLimit(1).truncationMode(.middle)
                                    }
                                }
                                Spacer()
                                if entry.state.busy { ProgressView().controlSize(.small) }
                                Button("播放") { service.play(entry) }.disabled(!FileManager.default.fileExists(atPath: entry.audioURL.path))
                                Button("文件夹") { service.reveal(entry) }.accessibilityLabel("打开录音文件夹 \(entry.name)")
                                Button(entry.state == .ready ? "重新转写" : entry.state == .failed || entry.state == .partial ? "重试转写" : "转写") { service.transcribe(entry.id) }
                                    .disabled(entry.state.busy).accessibilityLabel("转写录音 \(entry.name)")
                                Button(expanded == entry.id ? "收起文字" : "查看文字") { expanded = expanded == entry.id ? nil : entry.id }
                                    .disabled(!FileManager.default.fileExists(atPath: entry.transcriptURL.path))
                            }.controlSize(.small).font(.system(size: 10))
                            if let warning = entry.audioWarning {
                                Text(warning).font(.system(size: 10)).foregroundStyle(.orange).lineLimit(3).textSelection(.enabled)
                            }
                            if let detail = entry.detail {
                                Text(detail).font(.system(size: 10)).foregroundStyle(entry.state == .failed || entry.state == .partial ? .orange : muted).lineLimit(3).textSelection(.enabled)
                            }
                            if expanded == entry.id, let text = service.readTranscript(entry) {
                                Rectangle().fill(line).frame(height: 1)
                                ScrollView { Text(text).font(.system(size: 12)).lineSpacing(7).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                                    .frame(maxHeight: 260).accessibilityLabel("录音转写文字")
                            }
                        }.padding(18).card()
                    }
                }
            }
        }
        .onAppear { service.refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in service.refreshPermissions() }
    }

    private var captureDisabled: Bool { service.isPreparing || service.isFinishing || (!service.isRecording && !service.canStart) }
    private func source(_ title: String, detail: String, icon: String, enabled: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: icon).foregroundStyle(enabled.wrappedValue ? recordingAccent : muted)
                Spacer()
                Toggle(title, isOn: enabled).labelsHidden().toggleStyle(.checkbox).accessibilityLabel("录制\(title)")
            }
            Text(title).font(.system(size: 12, weight: .medium))
            Text(detail).font(.system(size: 9)).foregroundStyle(muted)
        }.padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(enabled.wrappedValue ? recordingAccent.opacity(0.25) : line, lineWidth: 0.7))
    }
}

struct QuickRecordingView: View {
    @ObservedObject var service: RecordingService
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "waveform").foregroundStyle(recordingAccent)
                Text(service.isRecording ? "正在录音" : "录音待命").font(.system(size: 12, weight: .medium))
                Spacer()
                Text(RecordingStore.time(service.elapsed)).font(.system(size: 22, weight: .light, design: .monospaced)).monospacedDigit()
            }
            HStack {
                Toggle("麦克风", isOn: $service.microphone)
                Toggle("系统声音", isOn: $service.systemAudio)
            }.toggleStyle(.checkbox).font(.system(size: 11)).disabled(service.isRecording || service.isPreparing)
            Text(service.directory?.lastPathComponent ?? "请先选择保存目录").font(.system(size: 10)).foregroundStyle(muted)
            Button(service.isRecording ? "停止并保存" : "开始录音") { service.toggleRecording() }
                .buttonStyle(.borderedProminent).tint(recordingAccent).frame(maxWidth: .infinity)
                .disabled(service.isPreparing || service.isFinishing || service.isImporting || service.sources.isEmpty)
                .accessibilityLabel("快捷录音开始或停止")
            Toggle("停止后自动转写", isOn: $service.autoTranscribe).toggleStyle(.switch).font(.system(size: 11))
            if let entry = service.entries.first, !entry.state.busy {
                HStack {
                    Text(entry.state.title).font(.system(size: 10)).foregroundStyle(muted)
                    Spacer()
                    Button("转写上次录音") { service.transcribe(entry.id) }.font(.system(size: 10))
                }
            }
            if let message = service.message { notice(message, error: service.isError) }
            Button("上传录音") { service.chooseAudioFile() }.disabled(!service.canImport)
                .font(.system(size: 11)).accessibilityLabel("快捷上传录音文件")
            Button("打开录音与转写") { service.dismissPopover?(); AppDelegate.openRecording?() }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(green)
        }.padding(15).card()
    }
}
