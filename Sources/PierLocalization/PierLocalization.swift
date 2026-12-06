import Foundation

public extension Bundle {
    /// アプリの外（CLI・ライブラリ）から表示する文字列の訳を引くバンドル。訳がない言語では英語のキーがそのまま出る。
    static let pierLocalized: Bundle = {
        let base = PierLocalization.resourceBundle()
        return PierLocalization.bundle(in: base, preferences: Locale.preferredLanguages)
    }()
}

public enum PierLocalization {
    private static let developmentLanguage = "en"
    private static let resourceBundleName = "Pier_PierLocalization.bundle"

    static func language(available: [String], preferences: [String]) -> String {
        Bundle.preferredLocalizations(from: available + [developmentLanguage], forPreferences: preferences).first ?? developmentLanguage
    }

    /// 選んだ言語の .lproj をバンドルとして開く。英語（開発言語）は .lproj を持たないので元のバンドルを返し、キーがそのまま出る。
    // CFBundle は、Info.plist に対応言語のない実行ファイル（CLI）では付属バンドルの訳まで開発言語に絞ってしまうため、言語は自分で選ぶ
    static func bundle(in base: Bundle, preferences: [String]) -> Bundle {
        let language = language(available: base.localizations, preferences: preferences)
        return base.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)) ?? base
    }

    // SwiftPM が生成する Bundle.module はアプリ直下とビルド時の絶対パスしか探さず、見つからないと落ちる。
    // 配布したアプリ（Contents/Resources）や同梱の CLI（Contents/Helpers）から見つけられるよう、先に自分で探す
    static func resourceBundle() -> Bundle {
        let executableDirectory = Bundle.main.executableURL?.deletingLastPathComponent()
        let candidates = [
            Bundle.main.resourceURL,
            executableDirectory?.deletingLastPathComponent().appendingPathComponent("Resources"),
            executableDirectory,
        ]
        for directory in candidates.compactMap({ $0 }) {
            if let bundle = Bundle(url: directory.appendingPathComponent(resourceBundleName)) {
                return bundle
            }
        }
        return Bundle.module
    }
}
