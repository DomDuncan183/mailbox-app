import Foundation

enum SetupPassword {
    static func words(in value: String) -> [Substring] {
        value.split(whereSeparator: isSeparator)
    }

    static func display(_ value: String) -> String {
        let words = words(in: value)
        guard !words.isEmpty else { return "" }
        let trailingBreak = value.last.map(isSeparator) == true ? "\n" : ""
        return words.joined(separator: "\n") + trailingBreak
    }

    static func formattedEdit(_ value: String, cursor: Int) -> (text: String, cursor: Int) {
        let formatted = display(value)
        let offset = min(max(0, cursor), value.utf16.count)
        let prefix = (value as NSString).substring(to: offset)
        let formattedOffset = display(prefix).utf16.count
        return (formatted, min(formattedOffset, formatted.utf16.count))
    }

    static func scanned(_ value: String) -> String? {
        let words = words(in: value)
        guard words.count == 5, words.allSatisfy({ word in
            word.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        }) else { return nil }
        return words.joined(separator: "\n")
    }

    nonisolated private static func isSeparator(_ character: Character) -> Bool {
        character.isWhitespace || character == "-"
    }
}
