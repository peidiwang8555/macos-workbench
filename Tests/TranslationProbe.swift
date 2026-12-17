import Foundation
import Translation

@main enum TranslationProbe {
    static func main() async throws {
        let source = Locale.Language(identifier: "en")
        let target = Locale.Language(identifier: "zh-Hans")
        let status = await LanguageAvailability().status(from: source, to: target)
        print("System English → Simplified Chinese model status: \(status)")
        if #available(macOS 26.0, *), status == .installed {
            let response = try await TranslationSession(installedSource: source, target: target).translate("Hello, world!")
            print("Translation: \(response.targetText)")
            guard !response.targetText.isEmpty, response.targetText != response.sourceText else {
                throw NSError(domain: "WorkbenchTranslationProbe", code: 1)
            }
            print("PASS: installed system translation produces a translated response.")
        } else {
            print("Language models must be downloaded through the app's system translation prompt before an end-to-end translation test.")
        }
    }
}
