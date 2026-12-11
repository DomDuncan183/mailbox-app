import SwiftUI
import UIKit

struct SetupPasswordField: View {
    @Binding var text: String
    @Binding var isFocused: Bool
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 140

    var body: some View {
        PasswordTextView(text: $text, isFocused: $isFocused)
            .frame(height: height)
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text("Five-word setup password")
                        .foregroundStyle(.secondary)
                        .padding(.top, 8)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

private struct PasswordTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        view.textContainer.lineFragmentPadding = 0
        view.autocapitalizationType = .none
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.inlinePredictionType = .no
        view.writingToolsBehavior = .none
        view.smartDashesType = .no
        view.smartQuotesType = .no
        view.smartInsertDeleteType = .no
        view.keyboardType = .asciiCapable
        view.accessibilityLabel = "Five-word setup password"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        if view.markedTextRange == nil, view.text != text {
            let caret = min(view.selectedRange.location, text.utf16.count)
            view.text = text
            view.selectedRange = NSRange(location: caret, length: 0)
        }
        guard view.isFirstResponder != isFocused else { return }
        let requestedFocus = isFocused
        guard context.coordinator.pendingFocus != requestedFocus else { return }
        context.coordinator.pendingFocus = requestedFocus
        DispatchQueue.main.async { [weak view, weak coordinator = context.coordinator] in
            guard let view, let coordinator, coordinator.pendingFocus == requestedFocus else { return }
            coordinator.pendingFocus = nil
            guard coordinator.parent.isFocused == requestedFocus,
                  view.isFirstResponder != requestedFocus else { return }
            if requestedFocus { view.becomeFirstResponder() }
            else { view.resignFirstResponder() }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: PasswordTextView
        var pendingFocus: Bool?
        init(parent: PasswordTextView) { self.parent = parent }

        func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard view.markedTextRange == nil else { return true }
            let raw = (view.text as NSString).replacingCharacters(in: range, with: text)
            let edit = SetupPassword.formattedEdit(raw, cursor: range.location + text.utf16.count)
            guard edit.text != raw else { return true }
            view.text = edit.text
            view.selectedRange = NSRange(location: edit.cursor, length: 0)
            parent.text = edit.text
            return false
        }

        func textViewDidChange(_ view: UITextView) {
            guard view.markedTextRange == nil else { return }
            let edit = SetupPassword.formattedEdit(view.text, cursor: view.selectedRange.location)
            if view.text != edit.text {
                view.text = edit.text
                view.selectedRange = NSRange(location: edit.cursor, length: 0)
            }
            parent.text = edit.text
        }

        func textViewDidBeginEditing(_ view: UITextView) {
            if !parent.isFocused { parent.isFocused = true }
        }
        func textViewDidEndEditing(_ view: UITextView) {
            if parent.isFocused { parent.isFocused = false }
        }
    }
}
