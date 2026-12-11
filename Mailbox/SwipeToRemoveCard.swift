import SwiftUI
import UIKit

struct SwipeToRemoveCard<Content: View>: View {
    let onRemove: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var offset: CGFloat = 0
    @State private var startingOffset: CGFloat = 0
    private let actionWidth: CGFloat = 100

    var body: some View {
        content()
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.card)
            .offset(x: offset)
            .background(alignment: .trailing) {
                Button(role: .destructive, action: onRemove) {
                    Label("Remove", systemImage: "trash")
                        .labelStyle(.titleOnly)
                        .foregroundStyle(.white)
                        .frame(width: actionWidth)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            .background(.red)
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .contentShape(RoundedRectangle(cornerRadius: 24))
            .gesture(HorizontalCardPan { pan in
                let translation = pan.translation(in: pan.view).x
                switch pan.state {
                case .changed:
                    offset = min(0, max(-actionWidth, startingOffset + translation))
                case .ended:
                    let projectedOffset = startingOffset + translation + pan.velocity(in: pan.view).x * 0.15
                    withAnimation(.snappy) {
                        offset = projectedOffset < -actionWidth / 2 ? -actionWidth : 0
                        startingOffset = offset
                    }
                case .cancelled:
                    withAnimation(.snappy) { offset = startingOffset }
                default:
                    break
                }
            })
            .accessibilityAction(named: "Remove mailbox", onRemove)
    }
}

/// Claim sideways drags before a card button can treat them as taps.
private struct HorizontalCardPan: UIGestureRecognizerRepresentable {
    let onPan: (UIPanGestureRecognizer) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        return pan
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        onPan(recognizer)
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }
    }
}
