/// 操作ログは平文のファイルに残るため、コマンド引数のうち秘密になりうる値を伏せてから記録する。
/// 取りこぼすより伏せすぎる方を選ぶ（例: mkdir -p の後ろも伏せる）。ログは表示用で、再実行には使わないため。
enum CommandRedactor {
    static let mask = "***"
    private static let flagsFollowedBySecret: Set<String> = [
        "-H", "--header", "-p", "--password", "-u", "--user", "--token", "--api-key",
    ]
    private static var secretKeyPattern: Regex<(Substring, Substring)> { #/(?i)(token|secret|password|passwd|pwd|key|auth|credential)/# }
    private static var urlUserInfoPattern: Regex<Substring> { #/://[^/@\s]+@/# }

    static func redact(_ command: [String]) -> [String] {
        var redacted: [String] = []
        var isNextArgumentSecret = false
        for argument in command {
            if isNextArgumentSecret {
                redacted.append(mask)
                isNextArgumentSecret = false
                continue
            }
            if flagsFollowedBySecret.contains(argument) {
                redacted.append(argument)
                isNextArgumentSecret = true
                continue
            }
            redacted.append(redactInline(argument))
        }
        return redacted
    }

    private static func redactInline(_ argument: String) -> String {
        if let separator = argument.firstIndex(of: "=") {
            let key = String(argument[..<separator])
            if key.contains(secretKeyPattern) || flagsFollowedBySecret.contains(key) {
                return "\(key)=\(mask)"
            }
        }
        return argument.replacing(urlUserInfoPattern, with: "://\(mask)@")
    }
}
