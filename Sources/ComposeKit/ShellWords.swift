/// Compose の `command: python -c 'x y'` のような文字列を、シェルと同じ引用規則で引数に分ける（展開や変数置換はしない）。
enum ShellWords {
    struct UnterminatedQuote: Error, CustomStringConvertible {
        let input: String
        var description: String { "unterminated quote in \"\(input)\"" }
    }

    static func split(_ input: String) throws -> [String] {
        var words: [String] = []
        var current = ""
        var isInWord = false
        var quote: Character?
        var isEscaped = false

        for character in input {
            if isEscaped {
                current.append(character)
                isEscaped = false
                continue
            }
            switch (quote, character) {
            case (nil, "\\"), ("\"", "\\"):
                isEscaped = true
                isInWord = true
            case (nil, "'"), (nil, "\""):
                quote = character
                isInWord = true
            case (let open?, let closing) where open == closing:
                quote = nil
            case (nil, let space) where space.isWhitespace:
                if isInWord { words.append(current) }
                current = ""
                isInWord = false
            default:
                current.append(character)
                isInWord = true
            }
        }
        guard quote == nil, !isEscaped else { throw UnterminatedQuote(input: input) }
        if isInWord { words.append(current) }
        return words
    }
}
