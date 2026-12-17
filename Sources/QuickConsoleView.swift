import AppKit
import SwiftUI

struct QuickConsoleView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var control: ControlService
    @ObservedObject var login: LoginLaunchService
    @ObservedObject var screens: ScreenTools
    @ObservedObject var recordings: RecordingService
    @ObservedObject var appDelegate: AppDelegate
    let openWorkbench: () -> Void
    @State private var selectedTool: WorkbenchTool = .fans

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 9) {
                Image(systemName: "square.grid.2x2.fill").foregroundStyle(green)
                    .frame(width: 32, height: 32).background(green.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text("工具工作台").font(.system(size: 13, weight: .semibold))
                    Text("QUICK CONSOLE").font(.system(size: 8, design: .monospaced)).tracking(1.4).foregroundStyle(muted)
                }
                Spacer()
                Button(action: openWorkbench) {
                    Image(systemName: "arrow.up.right.square").font(.system(size: 15)).foregroundStyle(muted)
                }.buttonStyle(.plain).accessibilityLabel("打开完整工作台").help("打开完整工作台")
            }
            Picker("快捷工具", selection: $selectedTool) {
                Text("散热").tag(WorkbenchTool.fans)
                Text("截屏翻译").tag(WorkbenchTool.screenshots)
                Text("录音").tag(WorkbenchTool.recording)
            }.pickerStyle(.segmented).labelsHidden().accessibilityLabel("快捷工具")
            if selectedTool == .screenshots {
                QuickScreenToolsView(tools: screens)
            } else if selectedTool == .recording {
                QuickRecordingView(service: recordings)
            } else {
            HStack(spacing: 10) {
                temperatureTile("CPU", value: monitor.snapshot?.average("CPU"))
                temperatureTile("GPU", value: monitor.snapshot?.average("GPU"))
            }

            VStack(spacing: 12) {
                ForEach(monitor.snapshot?.fans ?? []) { fan in
                    HStack(spacing: 9) {
                        Image(systemName: "fanblades.fill").font(.system(size: 16)).foregroundStyle(green)
                        Text("风扇 \(fan.id + 1)").font(.system(size: 11))
                        Text(fan.isAutomatic ? "AUTO" : (fan.mode == nil ? "—" : "MANUAL"))
                            .font(.system(size: 8, design: .monospaced)).foregroundStyle(muted)
                        Spacer()
                        Text(fan.actual.map { String(Int($0.rounded())) } ?? "—")
                            .font(.system(size: 20, weight: .medium, design: .monospaced)).monospacedDigit()
                        Text("RPM").font(.system(size: 8, design: .monospaced)).foregroundStyle(muted)
                    }
                }
            }.padding(15).card()

            if let error = monitor.error { notice(error, error: true) }
            if let message = control.message { notice(message, error: control.isError) }

            if !control.connected {
                HStack {
                    Label("调速需系统授权", systemImage: "lock.shield").font(.system(size: 10)).foregroundStyle(muted)
                    Spacer()
                    Button(control.busy ? "正在连接…" : (control.needsApproval ? "前往系统设置" : "启用控制")) { control.enable() }
                        .buttonStyle(.borderedProminent).tint(green).font(.system(size: 10))
                        .disabled(control.busy || monitor.error != nil)
                }
            }

            if let snapshot = monitor.snapshot {
                if snapshot.fans.count > 1 {
                    SynchronizedFanControl(fans: snapshot.fans, control: control,
                                           readingsAvailable: monitor.error == nil, compact: true)
                } else if let fan = snapshot.fans.first {
                    FanCard(fan: fan, control: control, readingsAvailable: monitor.error == nil)
                } else {
                    Text("这台设备没有报告可用风扇。").font(.system(size: 11)).foregroundStyle(muted)
                }
            }

            HStack(spacing: 10) {
                Button { selectedTool = .recording } label: {
                    Label(recordings.isRecording ? "正在录音" : "录音与转写", systemImage: "waveform").font(.system(size: 10)).foregroundStyle(.pink)
                        .padding(12).frame(maxWidth: .infinity).card()
                }.buttonStyle(.plain).accessibilityLabel("打开录音快捷操作")
                Button { selectedTool = .screenshots } label: {
                    Label("截屏与翻译", systemImage: "viewfinder").font(.system(size: 10)).foregroundStyle(green)
                        .padding(12).frame(maxWidth: .infinity).card()
                }.buttonStyle(.plain).accessibilityLabel("打开截屏快捷操作")
            }
            }
            Rectangle().fill(line).frame(height: 1)
            DockVisibilityToggle(showsInDock: $appDelegate.showsInDock)
            HStack(alignment: .top) {
                LoginLaunchToggle(service: login)
                Button("退出") { NSApp.terminate(nil) }.buttonStyle(.plain).font(.system(size: 10)).foregroundStyle(muted)
                    .accessibilityLabel("退出工具工作台")
            }
        }
        .padding(18).frame(width: 380).background(canvas).foregroundStyle(ink).tint(green)
        .onAppear { login.refresh(); monitor.refresh() }
        .onChange(of: control.busy) { wasBusy, isBusy in if wasBusy && !isBusy { monitor.refresh() } }
    }

    private func temperatureTile(_ title: String, value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(muted)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(temperature(value)).font(.system(size: 27, weight: .medium, design: .monospaced)).monospacedDigit()
                Text("°C").font(.system(size: 11)).foregroundStyle(muted)
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).card()
    }

}
