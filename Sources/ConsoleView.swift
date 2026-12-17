import SwiftUI

struct ConsoleView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var control: ControlService
    @ObservedObject var recordings: RecordingService
    let showsInDock: Bool
    let showFans: () -> Void
    let showScreenshots: () -> Void
    let showRecording: () -> Void

    private var fans: [FanReading] { monitor.snapshot?.fans ?? [] }
    private var mode: String {
        guard !fans.isEmpty else { return "等待设备" }
        if fans.allSatisfy(\.isAutomatic) { return "系统自动" }
        return fans.contains { $0.mode == nil } ? "模式未知" : "手动控制"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 23) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 9) {
                    eyebrow("YOUR DESKTOP. UNDER CONTROL.")
                    Text("控制台").font(.system(size: 34, weight: .semibold))
                    Text("常用操作，触手可及。").font(.system(size: 12)).foregroundStyle(muted)
                }
                Spacer()
                HStack(spacing: 7) {
                    Circle().fill(green).frame(width: 5, height: 5)
                    Text("03").foregroundStyle(ink)
                    Text("已接入").foregroundStyle(muted)
                }.font(.system(size: 10, design: .monospaced)).padding(.bottom, 4)
            }.padding(.top, 3)

            if let error = monitor.error { notice(error, error: true) }
            if let message = control.message {
                HStack {
                    notice(message, error: control.isError)
                    Button { control.dismissMessage() } label: { Image(systemName: "xmark").font(.system(size: 10)) }
                        .buttonStyle(.plain).foregroundStyle(muted).accessibilityLabel("关闭提示")
                }
            }

            HStack(alignment: .top, spacing: 20) {
                VStack(spacing: 16) {
                    thermalCard
                    if fans.count > 1 {
                        SynchronizedFanControl(fans: fans, control: control, readingsAvailable: monitor.error == nil)
                    } else if let fan = fans.first {
                        FanCard(fan: fan, control: control, readingsAvailable: monitor.error == nil)
                    }
                }.frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("快捷操作").font(.system(size: 12, weight: .medium))
                        Spacer()
                        Text("UP NEXT").font(.system(size: 8, design: .monospaced)).tracking(1.3).foregroundStyle(muted)
                    }.padding(.vertical, 4)
                    Button(action: showScreenshots) {
                        VStack(alignment: .leading, spacing: 18) {
                            HStack {
                                Image(systemName: "viewfinder").font(.system(size: 22, weight: .light)).foregroundStyle(green)
                                    .frame(width: 42, height: 42).background(green.opacity(0.07), in: RoundedRectangle(cornerRadius: 11))
                                Spacer()
                                Image(systemName: "arrow.up.right").font(.system(size: 11)).foregroundStyle(muted)
                            }
                            VStack(alignment: .leading, spacing: 7) {
                                Text("截屏与翻译").font(.system(size: 16, weight: .medium)).foregroundStyle(ink)
                                Text("截屏 · 贴图 · OCR · 划词").font(.system(size: 10)).foregroundStyle(muted)
                            }
                        }.padding(19).card()
                    }.buttonStyle(.plain).accessibilityLabel("打开截屏与翻译工具")
                    Button(action: showRecording) {
                        VStack(alignment: .leading, spacing: 18) {
                            HStack {
                                Image(systemName: "waveform").font(.system(size: 22, weight: .light)).foregroundStyle(.pink)
                                    .frame(width: 42, height: 42).background(Color.pink.opacity(0.07), in: RoundedRectangle(cornerRadius: 11))
                                Spacer()
                                Image(systemName: "arrow.up.right").font(.system(size: 11)).foregroundStyle(muted)
                            }
                            VStack(alignment: .leading, spacing: 7) {
                                Text(recordings.isRecording ? "正在录音" : "录音与转写").font(.system(size: 16, weight: .medium)).foregroundStyle(ink)
                                Text(recordings.isRecording ? RecordingStore.time(recordings.elapsed) : "双音源 · 自动 / 手动转写").font(.system(size: 10)).foregroundStyle(muted)
                            }
                        }.padding(19).card()
                    }.buttonStyle(.plain).accessibilityLabel("打开录音与转写工具")
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "square.stack.3d.up").padding(.top, 2)
                        Text("更多工具会接入这里，\n保持同一个操作入口。").lineSpacing(5)
                    }.font(.system(size: 10)).foregroundStyle(muted).padding(.horizontal, 4).padding(.top, 6)
                }.frame(width: 226)
            }

            HStack(spacing: 7) {
                Image(systemName: showsInDock ? "dock.rectangle" : "menubar.rectangle")
                Text(showsInDock ? "关闭窗口后仍在 Dock 与菜单栏运行" : "关闭窗口后仍在菜单栏运行")
                Text("·")
                Text("⌘Q 退出")
                Spacer()
                if let date = monitor.snapshot?.date {
                    Text("更新于 \(date.formatted(.dateTime.hour().minute().second()))")
                        .font(.system(size: 9, design: .monospaced)).monospacedDigit()
                }
            }.font(.system(size: 10)).foregroundStyle(muted).padding(.top, 1)
        }
    }

    private var thermalCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Text("01").font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(green)
                Text("散热控制").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(action: showFans) {
                    HStack(spacing: 5) {
                        Text("详细控制")
                        Image(systemName: "arrow.up.right")
                    }.font(.system(size: 10)).foregroundStyle(muted)
                }.buttonStyle(.plain).accessibilityLabel("打开风扇详细控制")
            }.padding(.horizontal, 23).padding(.top, 21)

            HStack(spacing: 25) {
                FanInstrument(automatic: fans.allSatisfy(\.isAutomatic), available: !fans.isEmpty)
                    .frame(width: 170, height: 170).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 6) {
                        Circle().fill(green).frame(width: 5, height: 5)
                        Text(mode).font(.system(size: 10, weight: .medium)).foregroundStyle(green)
                    }
                    if fans.isEmpty {
                        Text("正在读取风扇…").font(.system(size: 12)).foregroundStyle(muted)
                    } else {
                        ForEach(fans) { fan in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("风扇 \(fan.id + 1)").font(.system(size: 11)).foregroundStyle(muted)
                                Spacer(minLength: 0)
                                Text(fan.actual.map { String(Int($0.rounded())) } ?? "—")
                                    .font(.system(size: 27, weight: .medium, design: .monospaced)).monospacedDigit()
                                    .contentTransition(.numericText())
                                Text("RPM").font(.system(size: 8, design: .monospaced)).foregroundStyle(muted)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity)
            }.padding(.horizontal, 26).padding(.vertical, 12)

            HStack(spacing: 0) {
                thermalReading("CPU", value: monitor.snapshot?.average("CPU"), icon: "cpu")
                Rectangle().fill(line).frame(width: 1, height: 30)
                thermalReading("GPU", value: monitor.snapshot?.average("GPU"), icon: "square.stack.3d.up")
                Rectangle().fill(line).frame(width: 1, height: 30)
                thermalReading("最高", value: monitor.snapshot?.hottest, icon: "thermometer.medium")
            }.padding(.vertical, 16).background(Color.black.opacity(0.13))

            HStack(spacing: 8) {
                Image(systemName: control.connected ? "checkmark.shield" : "lock.shield").foregroundStyle(green)
                Text(control.connected ? "控制已授权 · 每 2 秒更新" : "监测已连接 · 调速需系统授权")
                    .font(.system(size: 10)).foregroundStyle(muted)
                Spacer()
                if !control.connected {
                    Button(control.busy ? "正在连接…" : (control.needsApproval ? "前往系统设置" : "启用控制")) { control.enable() }
                        .font(.system(size: 10, weight: .medium)).buttonStyle(.borderedProminent).tint(green)
                        .disabled(control.busy || monitor.error != nil)
                } else {
                    Button("恢复自动") { control.reset() }.font(.system(size: 10)).buttonStyle(.bordered)
                        .disabled(control.busy || control.controlledFans.isEmpty)
                }
            }.padding(.horizontal, 20).padding(.vertical, 14)

            if let app = control.competingApp {
                HStack {
                    Text("调速前请先退出 Macs Fan Control。").font(.system(size: 10)).foregroundStyle(.orange)
                    Spacer()
                    Button("退出该应用") { app.terminate() }.font(.system(size: 10))
                }.padding(.horizontal, 20).padding(.bottom, 14)
            }
        }
        .background {
            RadialGradient(colors: [green.opacity(0.045), .clear], center: .topLeading, startRadius: 0, endRadius: 330)
        }
        .card()
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private func thermalReading(_ title: String, value: Double?, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 9))
                Text(title).font(.system(size: 9, weight: .medium, design: .monospaced))
            }.foregroundStyle(muted)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(temperature(value)).font(.system(size: 23, weight: .medium, design: .monospaced)).monospacedDigit()
                Text("°C").font(.system(size: 10)).foregroundStyle(muted)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 23)
    }
}

private struct FanInstrument: View {
    let automatic: Bool
    let available: Bool

    var body: some View {
        ZStack {
            Circle().fill(green.opacity(0.025)).padding(10)
            Circle().stroke(green.opacity(0.06), lineWidth: 1).padding(22)
            Circle().stroke(line, lineWidth: 1).padding(2)
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                for tick in 0..<60 {
                    let angle = Double(tick) * .pi / 30 - .pi / 2
                    let outer = size.width / 2 - 9
                    let inner = outer - (tick % 5 == 0 ? 9 : 4)
                    var path = Path()
                    path.move(to: CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
                    path.addLine(to: CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
                    context.stroke(path, with: .color(tick < 44 ? green.opacity(0.6) : line), lineWidth: tick % 5 == 0 ? 2 : 1)
                }
            }
            VStack(spacing: 9) {
                Image(systemName: "fanblades.fill").font(.system(size: 47, weight: .light)).foregroundStyle(green)
                    .shadow(color: green.opacity(0.22), radius: 16)
                Text(available ? (automatic ? "AUTO" : "MANUAL") : "—")
                    .font(.system(size: 8, weight: .medium, design: .monospaced)).tracking(2.5).foregroundStyle(muted)
            }
        }
    }
}

