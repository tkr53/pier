import Foundation
import Testing
@testable import PierLocalization

@Suite("表示言語")
struct LocalizationTests {
    @Test("利用者の優先言語のうち、訳のある言語を選ぶ。どれにも訳がなければ英語にする", arguments: [
        (["ja-JP"], "ja"),
        (["en-US"], "en"),
        (["fr-FR"], "en"),
        (["fr-FR", "ja-JP"], "ja"),
        (["en-US", "ja-JP"], "en"),
    ])
    func selectsLanguage(preferences: [String], expected: String) {
        #expect(PierLocalization.language(available: ["ja"], preferences: preferences) == expected)
    }

    @Test("選んだ言語の訳を引き、英語なら英語のキーをそのまま返す")
    func looksUpTranslation() {
        let japanese = PierLocalization.bundle(in: Bundle.module, preferences: ["ja-JP"])
        let english = PierLocalization.bundle(in: Bundle.module, preferences: ["en-US"])

        #expect(String(localized: "Quit", bundle: japanese) == "終了")
        #expect(String(localized: "Quit", bundle: english) == "Quit")
    }

    @Test("訳のファイルのすべてのキーに日本語訳があり、書式指定子の並びがキーと一致する")
    func catalogIsComplete() throws {
        let url = try #require(Bundle.module.url(forResource: "ja", withExtension: "lproj")?.appendingPathComponent("Localizable.strings"))
        let translations = try #require(NSDictionary(contentsOf: url) as? [String: String])
        #expect(!translations.isEmpty)
        for (key, value) in translations {
            #expect(!value.isEmpty, "\(key) の訳が空です")
            // Swift の文字列補間から作られるキーは位置指定を持たないため、キーにあればコードから引けない
            #expect(!key.contains(/%\d+\$/), "\(key) のキーに位置指定があります")
            #expect(Self.formatSpecifiers(in: key).sorted() == Self.formatSpecifiers(in: value).sorted(), "\(key) と \(value) の書式指定子が違います")
        }
    }

    private static func formatSpecifiers(in text: String) -> [String] {
        text.matches(of: /%(?:\d+\$)?(?:lld|ld|d|@|f|\.\d+f)/).map { match in
            // 位置指定（%1$@）を外して種類だけを比べる
            String(match.output).replacing(/\d+\$/, with: "")
        }
    }
}
