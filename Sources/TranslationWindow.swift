import AppKit
import SwiftUI
import Translation
import NaturalLanguage

@available(macOS 15.0, *)
@MainActor final class TranslationModel: ObservableObject {
    @Published var sourceText: String
    @Published var translatedText = ""
    @Published var target = UserDefaults.standard.string(forKey: "screen.translationTarget") ?? "zh-Hans"
    @Published var recognizing = false
    @Published var translating = false
    @Published var error: String?
    @Published var configuration: TranslationSession.Configuration?
    @Published var sourceLanguage = "自动识别"
    let image: NSImage?
    let title: String
    private(set) var generation = UUID()

    init(text: String, image: NSImage?, title: String, error: String? = nil) {
        sourceText = text
        self.image = image
        self.title = title
        self.error = error
    }
    func translate() {
        guard !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !recognizing else { return }
        generation = UUID()
        error = nil
        translatedText = ""
        translating = true
        UserDefaults.standard.set(target, forKey: "screen.translationTarget")
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sourceText)
        let source = recognizer.dominantLanguage.map { Locale.Language(identifier: $0.rawValue) }
        if configuration == nil { configuration = .init(source: source, target: .init(identifier: target)) }
        else {
            configuration?.source = source
            configuration?.target = .init(identifier: target)
            configuration?.invalidate()
        }
    }
    func run(_ session: TranslationSession) async {
        let current = generation
        let text = sourceText
        do {
            let response = try await session.translate(text)
            guard current == generation, !Task.isCancelled else { return }
            translatedText = response.targetText
            sourceLanguage = Locale.current.localizedString(forLanguageCode: response.sourceLanguage.languageCode?.identifier ?? "") ?? "原文"
            translating = false
        } catch {
            guard current == generation, !Task.isCancelled else { return }
            translating = false
            self.error = "翻译未完成：\(error.localizedDescription) 可检查系统语言包后重试。"
        }
    }
}

@available(macOS 15.0, *)
@MainActor final class TranslationWindowController: NSWindowController {
    let model: TranslationModel
    init(text: String, image: NSImage?, title: String, error: String? = nil) {
        model = TranslationModel(text: text, image: image, title: title, error: error)
        let window: NSWindow
        if image == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 680, height: 460),
                                styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isFloatingPanel = true
            panel.hidesOnDeactivate = false
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window = panel
        } else {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 580),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        }
        super.init(window: window)
        window.title = title
        window.minSize = image == nil ? NSSize(width: 620, height: 420) : NSSize(width: 640, height: 480)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentViewController = NSHostingController(rootView: TranslationResultView(model: model).preferredColorScheme(.dark))
        window.center()
    }
    required init?(coder: NSCoder) { nil }
}

@available(macOS 15.0, *)
private struct TranslationResultView: View {
    @ObservedObject var model: TranslationModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 13) {
                Image(systemName: model.image == nil ? "character.cursor.ibeam" : "text.viewfinder")
                    .font(.system(size: 23)).foregroundStyle(green)
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.title).font(.system(size: 22, weight: .semibold))
                    Text("系统翻译 · 原文可编辑").font(.system(size: 11)).foregroundStyle(muted)
                }
                Spacer()
                Picker("译文语言", selection: $model.target) {
                    Text("简体中文").tag("zh-Hans")
                    Text("English").tag("en")
                    Text("日本語").tag("ja")
                    Text("한국어").tag("ko")
                }.frame(width: 155).accessibilityLabel("译文语言")
            }
            if let image = model.image {
                HStack(spacing: 12) {
                    Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: 170, maxHeight: 60)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                    Text(model.recognizing ? "正在识别图片中的文字…" : "OCR 在本机完成，可修正识别结果后重新翻译。")
                        .font(.system(size: 11)).foregroundStyle(muted)
                    Spacer()
                }.padding(12).card()
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("原文").font(.system(size: 12, weight: .semibold))
                        Text(model.sourceLanguage).font(.system(size: 10)).foregroundStyle(muted)
                        Spacer()
                        Button("复制") { copy(model.sourceText) }.disabled(model.sourceText.isEmpty).accessibilityLabel("复制原文")
                    }
                    TextEditor(text: $model.sourceText).font(.system(size: 14)).scrollContentBackground(.hidden)
                        .accessibilityLabel("原文输入").disabled(model.recognizing)
                }.padding(16).card()
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("译文").font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Button("复制") { copy(model.translatedText) }.disabled(model.translatedText.isEmpty).accessibilityLabel("复制译文")
                    }
                    ScrollView {
                        Text(model.translatedText.isEmpty ? "译文将在这里显示" : model.translatedText)
                            .font(.system(size: 14)).foregroundStyle(model.translatedText.isEmpty ? muted : ink)
                            .lineSpacing(7).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }.padding(16).card()
            }.frame(minHeight: 190)
            if let error = model.error { notice(error, error: true) }
            HStack {
                if model.recognizing || model.translating {
                    ProgressView().controlSize(.small)
                    Text(model.recognizing ? "正在识别…" : "正在翻译，首次使用请完成系统语言包下载。").font(.system(size: 10)).foregroundStyle(muted)
                } else {
                    Text("自动识别原文语言 → 所选目标语言").font(.system(size: 10)).foregroundStyle(muted)
                }
                Spacer()
                Button(model.error == nil ? "重新翻译" : "重试翻译") { model.translate() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(model.recognizing || model.translating || model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(25).background(canvas).foregroundStyle(ink).tint(green)
        .onAppear { if !model.sourceText.isEmpty { model.translate() } }
        .onChange(of: model.target) { _, _ in model.translate() }
        .translationTask(model.configuration) { session in await model.run(session) }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
