import Foundation
import PierLocalization

/// Compose 仕様の `${VAR}`・`${VAR:-default}` などの展開。
public enum ComposeInterpolation {
    public struct Failure: Error, CustomStringConvertible, Equatable {
        public let description: String
    }

    public static func interpolate(_ text: String, environment: [String: String]) throws -> String {
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            guard character == "$", next < text.endIndex else {
                result.append(character)
                index = next
                continue
            }
            if text[next] == "$" {
                result.append("$")
                index = text.index(after: next)
            } else if text[next] == "{" {
                let bodyStart = text.index(after: next)
                guard let close = text[bodyStart...].firstIndex(of: "}") else {
                    throw Failure(description: String(localized: "\"\(text)\" has a ${ without a closing brace", bundle: .pierLocalized))
                }
                result += try resolveBraced(String(text[bodyStart..<close]), environment: environment)
                index = text.index(after: close)
            } else if isNameStart(text[next]) {
                let nameEnd = text[next...].firstIndex { !isNameCharacter($0) } ?? text.endIndex
                result += environment[String(text[next..<nameEnd])] ?? ""
                index = nameEnd
            } else {
                result.append(character)
                index = next
            }
        }
        return result
    }

    private static func resolveBraced(_ body: String, environment: [String: String]) throws -> String {
        let nameEnd = body.firstIndex { !isNameCharacter($0) } ?? body.endIndex
        let name = String(body[..<nameEnd])
        guard let first = name.first, isNameStart(first) else {
            throw Failure(description: String(localized: "\"${\(body)}\" has an invalid variable name", bundle: .pierLocalized))
        }
        let value = environment[name]
        let rest = body[nameEnd...]
        if rest.isEmpty { return value ?? "" }

        let checksEmpty = rest.hasPrefix(":")
        let operation = checksEmpty ? rest.dropFirst() : rest
        guard let symbol = operation.first, "-+?".contains(symbol) else {
            throw Failure(description: String(localized: "\"${\(body)}\" has an invalid format", bundle: .pierLocalized))
        }
        let argument = String(operation.dropFirst())
        // ":" 付きは空文字も未設定と同じに扱うのが Compose 仕様
        let hasValue = checksEmpty ? !(value ?? "").isEmpty : value != nil
        switch symbol {
        case "-": return hasValue ? (value ?? "") : argument
        case "+": return hasValue ? argument : ""
        default:
            guard hasValue else { throw Failure(description: String(localized: "Environment variable \(name) is required: \(argument)", bundle: .pierLocalized)) }
            return value ?? ""
        }
    }

    private static func isNameStart(_ character: Character) -> Bool {
        character == "_" || (character.isASCII && character.isLetter)
    }

    private static func isNameCharacter(_ character: Character) -> Bool {
        isNameStart(character) || (character.isASCII && character.isNumber)
    }
}

/// Compose ファイルと同じディレクトリの `.env`。
public enum DotEnv {
    public static func parse(_ text: String) -> [String: String] {
        var values: [String: String] = [:]
        for rawLine in text.split(whereSeparator: \.isNewline) {
            var line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line = String(line.dropFirst("export ".count)) }
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = line[..<separator].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !key.contains(where: \.isWhitespace) else { continue }
            values[key] = unquoted(line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces))
        }
        return values
    }

    private static func unquoted(_ value: String) -> String {
        guard value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" else { return value }
        return String(value.dropFirst().dropLast())
    }
}
