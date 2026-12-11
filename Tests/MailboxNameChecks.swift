import Foundation

@main
struct MailboxNameChecks {
    static func main() {
        precondition(MailboxNameRules.resolved(" \n ") == "Home")
        precondition(MailboxNameRules.error("", existingNames: []) == nil)
        precondition(MailboxNameRules.error("", existingNames: ["Home"]) != nil)
        precondition(MailboxNameRules.error(" home ", existingNames: ["HOME"]) != nil)
        precondition(MailboxNameRules.error("Cafe", existingNames: ["Café"]) != nil)
        precondition(MailboxNameRules.error("Lake   House", existingNames: ["Lake House"]) != nil)
        precondition(MailboxNameRules.error("Office", existingNames: ["Home"]) == nil)
        precondition(MailboxNameRules.error(String(repeating: "a", count: 41), existingNames: []) != nil)
        print("Mailbox name validation checks passed.")
    }
}
