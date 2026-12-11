import SwiftUI

struct MailboxNameView: View {
    let profiles: MailboxProfiles
    var excludingID: String? = nil
    var initialName = ""
    let onSave: (String) -> Void
    let onCancel: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var editing: Bool

    private var validation: String? { profiles.nameError(name, excluding: excludingID) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Home", text: $name)
                        .focused($editing).submitLabel(.done)
                        .onSubmit { save() }
                    if let validation { Text(validation).font(.footnote).foregroundStyle(.red) }
                } header: { Text("Mailbox name") }
                footer: { Text("Leave blank to use Home.") }
                .listRowBackground(AppTheme.card)
            }
            .scrollContentBackground(.hidden)
            .modifier(AppSurface())
            .navigationTitle("Name your mailbox")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onCancel(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(validation != nil)
                }
            }
            .onAppear { name = initialName; editing = true }
        }
    }
    private func save() {
        guard validation == nil else { return }
        onSave(MailboxNameRules.resolved(name))
        dismiss()
    }
}
