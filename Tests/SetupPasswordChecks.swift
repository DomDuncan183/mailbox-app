import Foundation

@main
struct SetupPasswordChecks {
    static func main() {
        var text = ""
        var cursor = 0
        for character in "--one  -two\n\nthree-four five" {
            let replacement = String(character)
            let raw = (text as NSString).replacingCharacters(in: NSRange(location: cursor, length: 0), with: replacement)
            let edit = SetupPassword.formattedEdit(raw, cursor: cursor + replacement.utf16.count)
            text = edit.text
            cursor = edit.cursor
        }
        precondition(text == "one\ntwo\nthree\nfour\nfive")
        precondition(cursor == text.utf16.count)
        let middleEdit = SetupPassword.formattedEdit("one -\ntwo", cursor: 6)
        precondition(middleEdit.text == "one\ntwo" && middleEdit.cursor == 4)
        let middleWord = SetupPassword.formattedEdit("one\ntXwo", cursor: 6)
        precondition(middleWord.text == "one\ntXwo" && middleWord.cursor == 6)
        for value in ["", " -\n ", "one\n", "one\n\n", "one two-three\nfour-five"] {
            let formatted = SetupPassword.display(value)
            precondition(SetupPassword.display(formatted) == formatted)
            precondition(!formatted.contains("\n\n"))
        }
        precondition(SetupPassword.scanned("one-two-three-four-five") == "one\ntwo\nthree\nfour\nfive")
        precondition(SetupPassword.scanned("letterpeek://mailbox/MB-A3F2") == nil)
        print("Password separator input, caret position, and QR parsing checks passed.")
    }
}
