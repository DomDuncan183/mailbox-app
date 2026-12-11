import Foundation

@main
struct PhotoDismissChecks {
    static func main() {
        precondition(PhotoDismissRules.isFullyZoomedOut(zoomScale: 1, minimum: 1))
        precondition(!PhotoDismissRules.isFullyZoomedOut(zoomScale: 1.02, minimum: 1))
        precondition(!PhotoDismissRules.isFullyZoomedOut(zoomScale: 3, minimum: 1))
        precondition(!PhotoDismissRules.isFullyZoomedOut(zoomScale: 0.9, minimum: 1))
        precondition(PhotoDismissRules.isFirmDownwardSwipe(distance: CGPoint(x: 10, y: 120), velocity: CGPoint(x: 50, y: 1000)))
        precondition(!PhotoDismissRules.isFirmDownwardSwipe(distance: CGPoint(x: 10, y: 40), velocity: CGPoint(x: 50, y: 1500)))
        precondition(!PhotoDismissRules.isFirmDownwardSwipe(distance: CGPoint(x: 0, y: 200), velocity: CGPoint(x: 0, y: 200)))
        precondition(!PhotoDismissRules.isFirmDownwardSwipe(distance: CGPoint(x: 160, y: 120), velocity: CGPoint(x: 1000, y: 900)))
        precondition(!PhotoDismissRules.isFirmDownwardSwipe(distance: CGPoint(x: 0, y: -120), velocity: CGPoint(x: 0, y: -1000)))
        precondition(!PhotoDismissRules.isDownward(velocity: CGPoint(x: 1000, y: 200)))
        print("Zoom eligibility and deliberate swipe-dismiss thresholds passed.")
    }
}
