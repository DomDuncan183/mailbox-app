import Foundation

/// Require both deliberate travel and downward speed; slow drags and zoomed panning stay open.
enum PhotoDismissRules {
    static func isFullyZoomedOut(zoomScale: CGFloat, minimum: CGFloat) -> Bool {
        abs(zoomScale - minimum) <= 0.001
    }
    static func isDownward(velocity: CGPoint) -> Bool {
        velocity.y > 0 && velocity.y > abs(velocity.x) * 1.5
    }
    static func isFirmDownwardSwipe(distance: CGPoint, velocity: CGPoint) -> Bool {
        distance.y >= 90 && distance.y > abs(distance.x) * 1.5 &&
        velocity.y >= 850 && isDownward(velocity: velocity)
    }
}
