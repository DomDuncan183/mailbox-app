import Foundation

enum MailboxNameRules {
    static func resolved(_ input: String) -> String {
        let value = input.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return value.isEmpty ? "Home" : value
    }
    static func key(_ input: String) -> String {
        resolved(input).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    static func error(_ input: String, existingNames: [String]) -> String? {
        let name = resolved(input)
        if name.count > 40 { return "Use 40 characters or fewer." }
        if existingNames.contains(where: { key($0) == key(name) }) {
            return "A mailbox already uses this name. Choose another name."
        }
        return nil
    }

}
