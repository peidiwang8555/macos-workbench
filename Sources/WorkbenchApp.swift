import AppKit
import SwiftUI
import Charts

let ink = Color(red: 0.91, green: 0.95, blue: 0.96)
let muted = Color(red: 0.48, green: 0.55, blue: 0.59)
let green = Color(red: 0.37, green: 0.94, blue: 0.82)
let canvas = Color(red: 0.035, green: 0.047, blue: 0.057)
let panel = Color(red: 0.061, green: 0.078, blue: 0.090)
let line = Color(red: 0.14, green: 0.19, blue: 0.21)

// Add future tools here and supply their view in WorkbenchView's content switch.
enum WorkbenchTool: String, CaseIterable, Identifiable {
    case fans, screenshots, recording
    var id: String { rawValue }
    var title: String {
        switch self { case .fans: return "风扇控制"; case .screenshots: return "截屏与翻译"; case .recording: return "录音与转写" }
    }
    var icon: String {
        switch self { case .fans: return "fanblades"; case .screenshots: return "viewfinder"; case .recording: return "waveform" }
    }
    var summary: String {
        switch self { case .fans: return "温度监测与风扇调速"; case .screenshots: return "截屏、贴图、OCR 与划词翻译"; case .recording: return "双音源录音与本地后台转写" }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    static var openConsole: (() -> Void)?
    static var openScreenshots: (() -> Void)?
    static var openRecording: (() -> Void)?
    private var statusBar: StatusBarController?
    let monitor = Monitor()
    let login = LoginLaunchService()
    var isMenuBarVisible: Bool { statusBar?.isVisible == true }
    @Published var showsInDock = UserDefaults.standard.object(forKey: "app.showsInDock") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showsInDock, forKey: "app.showsInDock")
            NSApp.setActivationPolicy(showsInDock ? .regular : .accessory)
        }
    }

    private func installStatusBar() {
        if statusBar == nil { statusBar = StatusBarController(monitor: monitor, login: login, screens: ScreenTools.shared, recordings: RecordingService.shared, appDelegate: self) }
    }
    func showQuickConsole() { statusBar?.toggle() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        ScreenTools.shared.shutdown()
        Task { @MainActor in
            await RecordingService.shared.shutdown()
            ControlService.shared.finish { sender.reply(toApplicationShouldTerminate: true) }
        }
        return .terminateLater
    }
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(showsInDock ? .regular : .accessory)
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        installStatusBar()
        ScreenTools.shared.startHotkeys()
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showConsole()
        return true
    }
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        let show = menu.addItem(withTitle: "打开控制台", action: #selector(showConsole), keyEquivalent: "")
        show.target = self
        let automatic = menu.addItem(withTitle: "恢复风扇自动", action: #selector(restoreAutomatic), keyEquivalent: "")
        automatic.target = self
        automatic.isEnabled = ControlService.shared.connected && !ControlService.shared.busy && !ControlService.shared.controlledFans.isEmpty
        menu.addItem(.separator())
        for (index, action) in ScreenAction.allCases.enumerated() {
            let item = menu.addItem(withTitle: action.title, action: #selector(performScreenAction(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.isEnabled = action == .pin ? ScreenTools.shared.lastCapture != nil : !ScreenTools.shared.busy
        }
        menu.addItem(.separator())
        let record = menu.addItem(withTitle: RecordingService.shared.isRecording ? "停止并保存录音" : "开始录音", action: #selector(toggleRecording), keyEquivalent: "")
        record.target = self
        record.isEnabled = !RecordingService.shared.isPreparing && !RecordingService.shared.isFinishing
        menu.autoenablesItems = false
        return menu
    }
    @objc func showConsole() {
        if let openConsole = Self.openConsole { openConsole() }
        else {
            NSApp.windows.first { $0.identifier?.rawValue == "workbench" }?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
    @objc private func restoreAutomatic() { ControlService.shared.reset() }
    @objc private func toggleRecording() { RecordingService.shared.toggleRecording() }
    @objc private func performScreenAction(_ sender: NSMenuItem) { ScreenTools.shared.perform(ScreenAction.allCases[sender.tag]) }
}

struct WorkbenchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var screens = ScreenTools.shared
    @StateObject private var recordings = RecordingService.shared

    var body: some Scene {
        Window("工具工作台", id: "workbench") {
            WorkbenchView(monitor: delegate.monitor, login: delegate.login, screens: screens, recordings: recordings, appDelegate: delegate, showQuickConsole: { delegate.showQuickConsole() })
                .preferredColorScheme(.dark)
        }
        .defaultSize(width: 1180, height: 840)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("显示控制台") { AppDelegate.openConsole?() }.keyboardShortcut("1", modifiers: .command)
            }
        }
    }
}

struct WorkbenchView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var login: LoginLaunchService
    @ObservedObject var screens: ScreenTools
    @ObservedObject var recordings: RecordingService
    @ObservedObject var appDelegate: AppDelegate
    let showQuickConsole: () -> Void
    @ObservedObject private var control = ControlService.shared
    @State private var selected: WorkbenchTool?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(line).frame(width: 1)
            VStack(spacing: 0) {
                HStack {
                    Text("WORKSPACE").font(.system(size: 9, weight: .medium, design: .monospaced)).tracking(1.8).foregroundStyle(muted)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(muted)
                    Text(selected?.title ?? "控制台").foregroundStyle(ink)
                    Spacer()
                    Button(action: showQuickConsole) {
                        Label("快捷控制", systemImage: "menubar.rectangle").font(.system(size: 10)).foregroundStyle(muted)
                    }.buttonStyle(.plain).accessibilityLabel("打开菜单栏控制台").padding(.trailing, 15)
                    Circle().fill(monitor.error == nil && monitor.snapshot != nil ? green : Color.orange).frame(width: 6, height: 6)
                    Text(monitor.error == nil && monitor.snapshot != nil ? "设备已连接" : "正在连接设备").foregroundStyle(muted)
                }
                .font(.system(size: 11)).padding(.horizontal, 30).frame(height: 57)
                Rectangle().fill(line).frame(height: 1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if selected == .fans {
                            FanDashboard(monitor: monitor, control: control)
                        } else if selected == .screenshots {
                            ScreenToolsView(tools: screens)
                        } else if selected == .recording {
                            RecordingToolsView(service: recordings)
                        } else {
                            ConsoleView(monitor: monitor, control: control, recordings: recordings, showsInDock: appDelegate.showsInDock, showFans: { selected = .fans }, showScreenshots: { selected = .screenshots }, showRecording: { selected = .recording })
                        }
                    }.padding(30).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.background(canvas)
        }
        .foregroundStyle(ink)
        .font(.system(size: 13))
        .tint(green)
        .frame(minWidth: 1100, minHeight: 780)
        .onAppear {
            AppDelegate.openConsole = {
                selected = nil
                openWindow(id: "workbench")
                NSApp.activate(ignoringOtherApps: true)
            }
            AppDelegate.openScreenshots = {
                selected = .screenshots
                openWindow(id: "workbench")
                NSApp.activate(ignoringOtherApps: true)
            }
            AppDelegate.openRecording = {
                selected = .recording
                openWindow(id: "workbench")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in login.refresh() }
        .onChange(of: control.busy) { wasBusy, isBusy in
            if wasBusy && !isBusy { monitor.refresh() }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "square.grid.2x2.fill").font(.system(size: 18, weight: .medium))
                    .foregroundStyle(green)
                    .frame(width: 35, height: 35).background(green.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text("工具工作台").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    Text("WORKBENCH").font(.system(size: 8, weight: .medium, design: .monospaced)).tracking(1.6)
                        .foregroundStyle(.white.opacity(0.4))
                }
            }.padding(.top, 45).padding(.bottom, 40)
            Text("工作空间").font(.system(size: 10, weight: .medium)).foregroundStyle(muted).padding(.leading, 12).padding(.bottom, 11)
            navigation("控制台", icon: "square.grid.2x2", active: selected == nil) { selected = nil }
            HStack {
                Text("我的工具")
                Spacer()
                Text(String(WorkbenchTool.allCases.count)).font(.system(size: 10, design: .monospaced))
            }.font(.system(size: 10, weight: .medium)).foregroundStyle(.white.opacity(0.35))
                .padding(.horizontal, 12).padding(.top, 29).padding(.bottom, 11)
            ForEach(WorkbenchTool.allCases) { tool in
                navigation(tool.title, icon: tool.icon, active: selected == tool) { selected = tool }
            }
            Spacer()
            DockVisibilityToggle(showsInDock: $appDelegate.showsInDock).padding(.horizontal, 8).padding(.bottom, 16)
            LoginLaunchToggle(service: login).padding(.horizontal, 8).padding(.bottom, 22)
            Rectangle().fill(line).frame(height: 1).padding(.bottom, 18)
            HStack(spacing: 9) {
                Image(systemName: "laptopcomputer").font(.system(size: 17)).foregroundStyle(.white.opacity(0.55))
                VStack(alignment: .leading, spacing: 4) {
                    Text(monitor.chip).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.85))
                    Text("本地运行 · v0.5.1").font(.system(size: 10)).foregroundStyle(muted)
                }
            }.padding(.leading, 8).padding(.bottom, 23)
        }
        .padding(.horizontal, 15).frame(width: 188)
        .background(Color(red: 0.026, green: 0.035, blue: 0.043))
    }

    private func navigation(_ title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon).font(.system(size: 15)).frame(width: 18)
                Text(title).font(.system(size: 12, weight: active ? .semibold : .regular))
                Spacer()
                if active { Circle().frame(width: 5, height: 5) }
            }
            .foregroundStyle(active ? green : muted)
            .padding(.horizontal, 13).frame(height: 41)
            .background(active ? green.opacity(0.085) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

}

struct DockVisibilityToggle: View {
    @Binding var showsInDock: Bool

    var body: some View {
        Toggle("在 Dock 中显示", isOn: $showsInDock)
            .toggleStyle(.checkbox).font(.system(size: 11)).foregroundStyle(ink)
            .accessibilityLabel("在 Dock 中显示")
            .help("关闭后只在顶部菜单栏显示，仍可打开完整工作台。")
    }
}

struct FanDashboard: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var control: ControlService
    @State private var showSensors = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    eyebrow("TOOL 01 / THERMALS")
                    Text("风扇控制").font(.system(size: 29, weight: .semibold))
                    Text("掌握温度与转速，调整这台 Mac 的散热。").foregroundStyle(muted)
                }
                Spacer()
                Button { control.reset() } label: {
                    Label("结束手动控制", systemImage: "arrow.counterclockwise").font(.system(size: 11, weight: .medium))
                }.buttonStyle(.bordered).controlSize(.large)
                    .disabled(!control.connected || control.busy || control.controlledFans.isEmpty)
            }.padding(.top, 3)

            if let error = monitor.error { notice(error, error: true) }
            if let message = control.message {
                HStack(alignment: .top) {
                    notice(message, error: control.isError)
                    Button { control.dismissMessage() } label: { Image(systemName: "xmark").font(.system(size: 10)) }
                        .buttonStyle(.plain).foregroundStyle(muted).padding(.top, 14)
                }
            }

            HStack(spacing: 14) {
                Metric(title: "CPU 平均温度", value: temperature(monitor.snapshot?.average("CPU")), unit: "°C", icon: "cpu", footnote: "有效 CPU 传感器均值 · 已滤除异常低值")
                Metric(title: "GPU 平均温度", value: temperature(monitor.snapshot?.average("GPU")), unit: "°C", icon: "square.stack.3d.up", footnote: "有效 GPU 传感器均值")
                Metric(title: "芯片最高温度", value: temperature(monitor.snapshot?.hottest), unit: "°C", icon: "thermometer.medium", footnote: "已识别的 CPU / GPU 传感器峰值")
            }

            historyCard

            HStack {
                Text("风扇").font(.system(size: 16, weight: .semibold))
                Text("\(monitor.snapshot?.fans.count ?? 0)").font(.system(size: 11, design: .monospaced)).foregroundStyle(muted)
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(control.connected ? green : muted).frame(width: 5, height: 5)
                    Text(control.connected ? "控制已授权" : "监测可用 · 控制未授权")
                }.font(.system(size: 10)).foregroundStyle(muted)
            }.padding(.top, 1)

            if let app = control.competingApp {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle")
                    Text("Macs Fan Control 正在运行，调速前请先退出。")
                    Spacer()
                    Button("退出该应用") { app.terminate() }.buttonStyle(.bordered)
                }.font(.system(size: 11)).foregroundStyle(Color(red: 0.54, green: 0.40, blue: 0.17))
                    .padding(13).background(Color.orange.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
            }

            if !control.connected {
                HStack(spacing: 13) {
                    Image(systemName: "lock.shield").font(.system(size: 22)).foregroundStyle(green)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("需要调速时，再启用控制").font(.system(size: 12, weight: .medium))
                        Text("通过系统管理员验证后，可在本次会话中调整转速。").font(.system(size: 11)).foregroundStyle(muted)
                    }
                    Spacer()
                    if control.busy { ProgressView().controlSize(.small) }
                    Button(control.busy ? "正在连接…" : (control.needsApproval ? "前往系统设置" : "启用控制")) { control.enable() }
                        .buttonStyle(.borderedProminent).tint(green).controlSize(.large).disabled(control.busy || monitor.error != nil)
                }.padding(17).card()
            }

            if let snapshot = monitor.snapshot {
                if snapshot.fans.isEmpty {
                    Text("这台设备没有报告可用风扇。").foregroundStyle(muted).padding(20).card()
                } else {
                    if snapshot.fans.count > 1 {
                        SynchronizedFanControl(fans: snapshot.fans, control: control, readingsAvailable: monitor.error == nil)
                    }
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(snapshot.fans) { fan in
                            FanCard(fan: fan, control: control, readingsAvailable: monitor.error == nil)
                        }
                    }
                }
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield").foregroundStyle(green)
                    Text("退出或断联时恢复自动 · 芯片达到 90°C 时交还系统控制")
                    Spacer()
                    Text("每 2 秒更新").font(.system(size: 10, design: .monospaced))
                }.font(.system(size: 10)).foregroundStyle(muted)
                DisclosureGroup(isExpanded: $showSensors) {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 0) {
                        ForEach(snapshot.temperatures) { sensor in
                            HStack {
                                Text(sensor.name).font(.system(size: 10))
                                Text(sensor.id).font(.system(size: 9, design: .monospaced)).foregroundStyle(muted)
                                Spacer()
                                Text(String(format: "%.1f°C", sensor.value)).monospacedDigit().font(.system(size: 11))
                            }.padding(.vertical, 10).padding(.horizontal, 12)
                        }
                    }.padding(.top, 12)
                } label: {
                    Text("温度传感器").font(.system(size: 12, weight: .medium))
                    Text("\(snapshot.temperatures.count) 个读数").font(.system(size: 10)).foregroundStyle(muted)
                }.tint(green).padding(18).card()
            }
        }
    }

    private var historyCard: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text("温度趋势").font(.system(size: 13, weight: .semibold))
                Spacer()
                legend("CPU", color: green)
                legend("GPU", color: Color(red: 0.42, green: 0.65, blue: 0.94))
                Text("最近 5 分钟").font(.system(size: 10)).foregroundStyle(muted).padding(.leading, 12)
            }
            if monitor.history.count >= 2 {
                Chart {
                    ForEach(monitor.history) { point in
                        if let value = point.cpu {
                            LineMark(x: .value("时间", point.date), y: .value("温度", value), series: .value("传感器", "CPU"))
                                .foregroundStyle(green).lineStyle(StrokeStyle(lineWidth: 2)).interpolationMethod(.linear)
                        }
                        if let value = point.gpu {
                            LineMark(x: .value("时间", point.date), y: .value("温度", value), series: .value("传感器", "GPU"))
                                .foregroundStyle(Color(red: 0.42, green: 0.65, blue: 0.94)).lineStyle(StrokeStyle(lineWidth: 1.7)).interpolationMethod(.linear)
                        }
                    }
                }
                .chartYScale(domain: 20...110)
                .chartXScale(domain: (monitor.history.last!.date.addingTimeInterval(-300))...monitor.history.last!.date)
                .chartYAxis {
                    AxisMarks(position: .leading, values: [30, 50, 70, 90, 110]) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 4])).foregroundStyle(line)
                        AxisValueLabel { if let value = value.as(Int.self) { Text("\(value)°").font(.system(size: 9)).foregroundStyle(muted) } }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .stride(by: .minute)) { value in
                        AxisValueLabel(format: .dateTime.hour().minute()).font(.system(size: 9)).foregroundStyle(muted)
                    }
                }
                .frame(height: 130)
                .accessibilityLabel("CPU 和 GPU 最近五分钟平均温度曲线")
            } else {
                Text("正在记录温度，曲线会随真实读数逐步生成。").font(.system(size: 11)).foregroundStyle(muted)
                    .frame(maxWidth: .infinity).frame(height: 130)
            }
        }.padding(21).card()
    }

    private func legend(_ name: String, color: Color) -> some View {
        HStack(spacing: 5) { Circle().fill(color).frame(width: 5, height: 5); Text(name).foregroundStyle(muted) }.font(.system(size: 10))
    }
}

struct SynchronizedFanControl: View {
    let fans: [FanReading]
    @ObservedObject var control: ControlService
    let readingsAvailable: Bool
    var compact = false
    @State private var selectedIDs: Set<Int> = []
    @State private var manual = false
    @State private var rpmText = "2000"

    private var selectedFans: [FanReading] { fans.filter { selectedIDs.contains($0.id) } }
    private var limits: ClosedRange<Double>? {
        guard !selectedFans.isEmpty, selectedFans.allSatisfy(\.canControl),
              let minimum = selectedFans.compactMap(\.minimum).map(ceil).max(),
              let maximum = selectedFans.compactMap(\.maximum).map(floor).min(), minimum <= maximum else { return nil }
        return minimum...maximum
    }
    private var enteredRPM: Double? {
        guard let value = Int(rpmText.trimmingCharacters(in: .whitespacesAndNewlines)),
              let limits, limits.contains(Double(value)) else { return nil }
        return Double(value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 9) {
                Image(systemName: "link").foregroundStyle(green)
                Text("同步控制").font(.system(size: 14, weight: .semibold))
                Spacer()
                Text("已选 \(selectedIDs.count) 只风扇").font(.system(size: 10)).foregroundStyle(muted)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), alignment: .leading)], alignment: .leading, spacing: 10) {
                ForEach(fans) { fan in
                    Toggle("风扇 \(fan.id + 1)", isOn: Binding(
                        get: { selectedIDs.contains(fan.id) },
                        set: { if $0 { selectedIDs.insert(fan.id) } else { selectedIDs.remove(fan.id) } }
                    ))
                    .toggleStyle(.checkbox).font(.system(size: 12))
                    .accessibilityLabel("同步控制风扇 \(fan.id + 1)")
                    .disabled(!fan.canControl || control.busy)
                }
            }
            if compact {
                modePicker
                HStack(spacing: 8) {
                    if manual { rpmInput }
                    else { Text("由 macOS 自动调节").font(.system(size: 10)).foregroundStyle(muted) }
                    Spacer(minLength: 0)
                    applyButton
                }
            } else {
                HStack(spacing: 10) {
                    modePicker.frame(width: 180)
                    if manual { rpmInput }
                    Spacer(minLength: 0)
                    applyButton
                }
            }
            if selectedIDs.count < 2 {
                Text("请选择至少两只风扇。").font(.system(size: 10)).foregroundStyle(muted)
            } else if manual {
                if let limits {
                    Text("共同范围：\(Int(limits.lowerBound))–\(Int(limits.upperBound)) RPM，请填写整数。")
                        .font(.system(size: 10)).foregroundStyle(enteredRPM == nil ? Color.orange : muted)
                } else {
                    Text("所选风扇没有共同的转速范围，请分别控制。").font(.system(size: 10)).foregroundStyle(Color.orange)
                }
            }
        }.padding(compact ? 16 : 21).card()
        .onAppear { selectedIDs = Set(fans.filter(\.canControl).map(\.id)) }
        .onChange(of: fans.map(\.id)) { _, ids in selectedIDs.formIntersection(Set(ids)) }
    }

    private var modePicker: some View {
        Picker("同步控制方式", selection: $manual) {
            Text("系统自动").tag(false)
            Text("固定转速").tag(true)
        }.pickerStyle(.segmented).labelsHidden()
    }

    private var rpmInput: some View {
        HStack(spacing: 7) {
            TextField("输入转速", text: $rpmText)
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 85)
                .font(.system(size: 12, design: .monospaced)).accessibilityLabel("同步目标转速输入")
            Text("RPM").font(.system(size: 10, design: .monospaced)).foregroundStyle(muted)
        }
    }

    private var applyButton: some View {
        Button {
            guard !manual || enteredRPM != nil else { return }
            control.apply(fans: selectedIDs.sorted(), rpm: manual ? enteredRPM : nil)
        } label: {
            Text(control.busy ? "处理中…" : "同步应用").font(.system(size: 11, weight: .medium))
        }.buttonStyle(.borderedProminent).tint(green).controlSize(.large)
            .disabled(!control.connected || control.busy || !readingsAvailable || selectedIDs.count < 2 || (manual && enteredRPM == nil))
    }
}

struct FanCard: View {
    let fan: FanReading
    @ObservedObject var control: ControlService
    let readingsAvailable: Bool
    @State private var manual = false
    @State private var rpmText = "2000"
    @State private var editing = false

    private var minimum: Double { ceil(fan.minimum ?? 1350) }
    private var maximum: Double { floor(fan.maximum ?? 5777) }
    private var ownsFan: Bool { control.controlledFans.contains(fan.id) }
    private var enteredRPM: Double? {
        guard let value = Int(rpmText.trimmingCharacters(in: .whitespacesAndNewlines)),
              Double(value) >= minimum, Double(value) <= maximum else { return nil }
        return Double(value)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 10) {
                Image(systemName: "fanblades.fill").font(.system(size: 22)).foregroundStyle(green)
                    .frame(width: 39, height: 39).background(green.opacity(0.07), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 4) {
                    Text("风扇 \(fan.id + 1)").font(.system(size: 13, weight: .semibold))
                    Text(fan.isAutomatic ? "系统自动" : (ownsFan ? "工作台手动控制" : "其他程序手动控制"))
                        .font(.system(size: 10)).foregroundStyle(muted)
                }
                Spacer()
                Text(fan.isAutomatic ? "AUTO" : "MANUAL").font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundStyle(green).padding(.horizontal, 8).padding(.vertical, 4).background(green.opacity(0.07), in: Capsule())
            }
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(fan.actual.map { String(Int($0.rounded())) } ?? "—").font(.system(size: 31, weight: .medium, design: .monospaced)).monospacedDigit()
                Text("RPM").font(.system(size: 10, design: .monospaced)).foregroundStyle(muted)
                Spacer()
                if let actual = fan.actual, actual < 10 { Text("当前停转").font(.system(size: 10)).foregroundStyle(muted) }
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(line.opacity(0.55))
                    Capsule().fill(green.opacity(0.65)).frame(width: geometry.size.width * max(0, min(1, (fan.actual ?? 0) / maximum)))
                }
            }.frame(height: 4)
            Picker("控制方式", selection: Binding(get: { manual }, set: { manual = $0; editing = true })) {
                Text("系统自动").tag(false)
                Text("固定转速").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            if manual && fan.canControl {
                VStack(spacing: 8) {
                    HStack {
                        Text("目标转速").font(.system(size: 10)).foregroundStyle(muted)
                        Spacer()
                        TextField("输入转速", text: Binding(get: { rpmText }, set: { rpmText = $0; editing = true }))
                            .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 85)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .accessibilityLabel("风扇 \(fan.id + 1) 目标转速输入")
                        Text("RPM").font(.system(size: 10, design: .monospaced)).foregroundStyle(muted)
                    }
                    Text("可填 \(Int(minimum))–\(Int(maximum)) RPM，请填写整数。")
                        .font(.system(size: 10)).foregroundStyle(enteredRPM == nil ? Color.orange : muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 66)
            } else {
                Text(fan.canControl ? "由 macOS 根据温度自动调整转速，低负载时可能停转。" : "这只风扇暂不支持调速，可继续查看读数。")
                    .font(.system(size: 11)).foregroundStyle(muted).lineSpacing(5)
                    .frame(maxWidth: .infinity, minHeight: 66, alignment: .topLeading)
            }
            Button {
                guard !manual || enteredRPM != nil else { return }
                control.apply(fan: fan.id, rpm: manual ? enteredRPM : nil)
                editing = false
            } label: {
                Text(control.busy ? "处理中…" : "应用").font(.system(size: 11, weight: .medium)).frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).tint(green).controlSize(.large)
                .disabled(!control.connected || control.busy || !fan.canControl || !readingsAvailable || (!manual && !ownsFan) || (manual && enteredRPM == nil))
        }
        .padding(21).frame(maxWidth: .infinity, alignment: .leading).card()
        .onAppear { syncDraft() }
        .onChange(of: fan.mode) { _, _ in if !editing { syncDraft() } }
        .onChange(of: fan.target) { _, _ in if !editing { syncDraft() } }
    }

    private func syncDraft() {
        manual = !fan.isAutomatic
        rpmText = String(Int(min(maximum, max(minimum, fan.target ?? minimum))))
        editing = false
    }
}

struct Metric: View {
    let title: String
    let value: String
    let unit: String
    let icon: String
    let footnote: String
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack {
                Text(title).font(.system(size: 11)).foregroundStyle(muted)
                Spacer()
                Image(systemName: icon).font(.system(size: 13)).foregroundStyle(green.opacity(0.7))
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value).font(.system(size: 32, weight: .medium, design: .rounded)).monospacedDigit()
                Text(unit).font(.system(size: 13)).foregroundStyle(muted)
            }
            Text(footnote).font(.system(size: 9)).foregroundStyle(muted).lineLimit(1)
        }.padding(20).frame(maxWidth: .infinity, alignment: .leading).card()
    }
}

func temperature(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "—" }
func eyebrow(_ text: String) -> some View {
    Text(text).font(.system(size: 9, weight: .medium, design: .monospaced)).tracking(1.6).foregroundStyle(green)
}
func notice(_ text: String, error: Bool) -> some View {
    Label(text, systemImage: error ? "exclamationmark.circle" : "checkmark.circle")
        .font(.system(size: 11)).foregroundStyle(error ? Color.orange : green)
        .frame(maxWidth: .infinity, alignment: .leading).padding(13)
        .background((error ? Color.orange : green).opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
}
extension View {
    func card() -> some View {
        background(panel, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(line, lineWidth: 0.7))
    }
}

@main enum WorkbenchMain {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--snapshot") {
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                print(String(decoding: try encoder.encode(HardwareReader.snapshot(SMC())), as: UTF8.self))
            } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
        } else if CommandLine.arguments.contains("--ipc-self-test") {
            do { try ipcSelfTest() }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
        } else if CommandLine.arguments.contains("--permission-status") {
            do { try permissionStatus() }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
        } else if CommandLine.arguments.contains("--setup-fan-service") {
            do { try setupFanService() }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
        } else if CommandLine.arguments.contains("--daemon-self-test") {
            do { try daemonSelfTest() }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
        } else if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--daemon-client-probe" {
            do { try daemonClientProbe(path: CommandLine.arguments[2], expectsBusy: CommandLine.arguments[3] == "busy") }
            catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
        } else { WorkbenchApp.main() }
    }

    static func ipcSelfTest() throws {
        let directory = URL(fileURLWithPath: "/private/tmp/workbench-\(UUID().uuidString)")
        let path = directory.appendingPathComponent("control.sock").path
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let helper = Process()
        helper.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/WorkbenchFanHelper")
        helper.arguments = ["--serve", path, String(getpid()), String(getuid())]
        helper.environment = ProcessInfo.processInfo.environment.merging(["WORKBENCH_IPC_READ_ONLY_TEST": "1"]) { _, new in new }
        try helper.run()
        defer { helper.terminate(); helper.waitUntilExit() }
        var response: ControlResponse?
        for _ in 0..<50 {
            response = try? ControlIPC.send(.init(operation: "status"), path: path)
            if response != nil { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        guard response?.success == true else { throw WorkbenchError.message("IPC 签名身份校验或连接失败。") }
        for request in [ControlRequest(operation: "set", fan: 0, rpm: 2000),
                        ControlRequest(operation: "setMany", rpm: 2000, fans: [0, 1]),
                        ControlRequest(operation: "autoMany", fans: [0, 1])] {
            let denied = try ControlIPC.send(request, path: path)
            guard !denied.success else { throw WorkbenchError.message("只读测试会话错误地接受了写入。") }
        }
        print("PASS: signed app ↔ helper IPC, UID/PID/signature checks, read-only test rejects writes.")
    }
}
