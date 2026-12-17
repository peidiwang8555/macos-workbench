import SwiftUI

struct ScreenToolsView: View {
    @ObservedObject var tools: ScreenTools

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    eyebrow("TOOL 02 / CAPTURE & TRANSLATE")
                    Text("截屏与翻译").font(.system(size: 29, weight: .semibold))
                    Text("捕捉画面、贴在屏幕上，也能识别并翻译文字。").foregroundStyle(muted)
                }
                Spacer()
                if tools.busy { ProgressView().controlSize(.small) }
                Text("\(tools.pinCount) 张贴图").font(.system(size: 10, design: .monospaced)).foregroundStyle(muted)
                Button("关闭全部贴图") { tools.closeAllPins() }.disabled(tools.pinCount == 0)
            }.padding(.top, 3)

            if let message = tools.message {
                HStack {
                    notice(message, error: tools.isError)
                    Button { tools.message = nil } label: { Image(systemName: "xmark").font(.system(size: 10)) }
                        .buttonStyle(.plain).foregroundStyle(muted).accessibilityLabel("关闭截屏提示")
                }
            }

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                ForEach(ScreenAction.allCases) { action in
                    ScreenActionButton(action: action, tools: tools, compact: false)
                }
            }

            HStack(alignment: .top, spacing: 16) {
                preview.frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 16) {
                    preferences
                    permissions
                }.frame(width: 310)
            }
            shortcuts
        }
        .onAppear { tools.refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in tools.refreshPermissions() }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("上一次截图").font(.system(size: 13, weight: .semibold))
                Spacer()
                if let image = tools.lastCapture, let bitmap = try? ScreenImage.cgImage(image) {
                    Text("\(bitmap.width) × \(bitmap.height)").font(.system(size: 9, design: .monospaced)).foregroundStyle(muted)
                }
            }
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(Color.black.opacity(0.25))
                if let image = tools.lastCapture {
                    Image(nsImage: image).resizable().scaledToFit().padding(10).accessibilityLabel("上次截图预览")
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "viewfinder").font(.system(size: 30, weight: .light)).foregroundStyle(green.opacity(0.7))
                        Text("尚无截图").font(.system(size: 12)).foregroundStyle(muted)
                        Text("点击常规截屏，框选需要的区域").font(.system(size: 10)).foregroundStyle(muted)
                    }
                }
            }.frame(height: 235)
            HStack(spacing: 9) {
                Button("复制") { tools.copyLastCapture() }
                Button("贴到屏幕") { tools.pinLastCapture() }
                Button("存储…") { tools.saveLastCapture() }
                Spacer(minLength: 0)
                Button("识别翻译") { if let image = tools.lastCapture { tools.recognizeAndTranslate(image) } }
                    .disabled(tools.busy)
            }.controlSize(.small).font(.system(size: 11)).disabled(tools.lastCapture == nil)
            Text("保留最近一张截图，取消框选会保留原图。").font(.system(size: 10)).foregroundStyle(muted)
        }.padding(20).card()
    }

    private var preferences: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("截屏与贴图设置").font(.system(size: 13, weight: .semibold))
            Toggle("截屏后自动复制", isOn: $tools.copyAfterCapture)
                .toggleStyle(.switch).font(.system(size: 11)).accessibilityLabel("截屏后自动复制")
            Text("关闭后可在预览或贴图中手动复制。").font(.system(size: 10)).foregroundStyle(muted)
            Rectangle().fill(line).frame(height: 1)
            Picker("贴图双击", selection: $tools.pinDoubleClick) {
                ForEach(PinDoubleClick.allCases) { Text($0.title).tag($0) }
            }.font(.system(size: 11)).accessibilityLabel("贴图双击操作")
            Picker("贴图滚轮", selection: $tools.pinWheel) {
                ForEach(PinWheel.allCases) { Text($0.title).tag($0) }
            }.font(.system(size: 11)).accessibilityLabel("贴图滚轮操作")
            Text("拖动移动 · 右键可隔空投送\n按住 Shift 切换缩放 / 透明度\nEsc 关闭贴图").font(.system(size: 10)).foregroundStyle(muted).lineSpacing(5)
        }.padding(20).card()
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("系统权限").font(.system(size: 12, weight: .semibold))
            HStack {
                Image(systemName: tools.screenPermission ? "checkmark.circle.fill" : "record.circle").foregroundStyle(tools.screenPermission ? green : muted)
                Text("屏幕录制").font(.system(size: 11))
                Spacer()
                if tools.screenPermission { Text("已允许").font(.system(size: 10)).foregroundStyle(green) }
                else { Button("允许截屏") { tools.requestScreenPermission() }.font(.system(size: 10)) }
            }
            HStack {
                Image(systemName: tools.selectionPermission ? "checkmark.circle.fill" : "hand.point.up").foregroundStyle(tools.selectionPermission ? green : muted)
                Text("辅助功能").font(.system(size: 11))
                Spacer()
                if tools.selectionPermission { Text("已允许").font(.system(size: 10)).foregroundStyle(green) }
                else { Button("允许划词") { tools.requestSelectionPermission() }.font(.system(size: 10)) }
            }
            Text("划词只在你触发操作时读取所选文字。").font(.system(size: 9)).foregroundStyle(muted)
        }.padding(18).card()
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("全局快捷键").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("点击组合键重新录制，Esc 取消").font(.system(size: 10)).foregroundStyle(muted)
            }
            ForEach(ScreenAction.allCases) { action in
                HStack(spacing: 12) {
                    Image(systemName: action.icon).foregroundStyle(green).frame(width: 20)
                    Text(action.title).font(.system(size: 11)).frame(width: 90, alignment: .leading)
                    if let error = tools.shortcutErrors[action] { Text(error).font(.system(size: 10)).foregroundStyle(.orange) }
                    Spacer()
                    ShortcutRecorder(shortcut: tools.shortcuts[action] ?? action.defaultShortcut) { tools.setShortcut(action, shortcut: $0) }
                        .frame(width: 145, height: 26)
                    Button("重置") { tools.setShortcut(action, shortcut: action.defaultShortcut) }.font(.system(size: 10))
                        .accessibilityLabel("重置\(action.title)快捷键")
                }
            }
            Label(tools.lastShortcutTrigger.map { "最近触发：\($0)" } ?? "等待快捷键触发", systemImage: "keyboard")
                .font(.system(size: 10)).foregroundStyle(tools.lastShortcutTrigger == nil ? muted : green)
        }.padding(20).card()
    }
}

struct ScreenActionButton: View {
    let action: ScreenAction
    @ObservedObject var tools: ScreenTools
    let compact: Bool

    var body: some View {
        Button { tools.perform(action) } label: {
            HStack(spacing: compact ? 10 : 14) {
                Image(systemName: action.icon).font(.system(size: compact ? 18 : 24, weight: .light)).foregroundStyle(green)
                    .frame(width: compact ? 24 : 36)
                VStack(alignment: .leading, spacing: compact ? 5 : 8) {
                    Text(action.title).font(.system(size: compact ? 12 : 15, weight: .medium)).foregroundStyle(ink)
                    if !compact { Text(action.detail).font(.system(size: 10)).foregroundStyle(muted) }
                    Text((tools.shortcuts[action] ?? action.defaultShortcut).label)
                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(green.opacity(0.75))
                }
                Spacer(minLength: 0)
                if !compact { Image(systemName: "arrow.up.right").font(.system(size: 11)).foregroundStyle(muted) }
            }.padding(compact ? 13 : 20).frame(maxWidth: .infinity, alignment: .leading).card().contentShape(Rectangle())
        }.buttonStyle(.plain)
        .disabled((action != .pin && tools.busy) || (action == .pin && tools.lastCapture == nil))
        .accessibilityLabel(action.title)
    }
}

struct QuickScreenToolsView: View {
    @ObservedObject var tools: ScreenTools

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(ScreenAction.allCases) { ScreenActionButton(action: $0, tools: tools, compact: true) }
            }
            Toggle("截屏后自动复制", isOn: $tools.copyAfterCapture).toggleStyle(.switch).font(.system(size: 11))
            if let image = tools.lastCapture {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity).frame(height: 135)
                    .padding(8).card().accessibilityLabel("上次截图预览")
                HStack {
                    Button("复制上次截图") { tools.copyLastCapture() }
                    Spacer()
                    Text("\(tools.pinCount) 张贴图").foregroundStyle(muted)
                }.font(.system(size: 10))
            } else {
                Text("框选截屏后，可将图片贴到屏幕上。").font(.system(size: 10)).foregroundStyle(muted)
            }
            if let message = tools.message { notice(message, error: tools.isError) }
            if !tools.screenPermission || !tools.selectionPermission {
                Button("设置截屏与划词权限") { AppDelegate.openScreenshots?(); tools.dismissPopover?() }
                    .font(.system(size: 11)).foregroundStyle(green).buttonStyle(.plain)
            }
        }
    }
}
