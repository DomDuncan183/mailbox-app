import SwiftUI
import UIKit

struct FullscreenPhoto: Identifiable {
    let id = UUID()
    let image: UIImage
}

struct PhotoViewer: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            ZoomablePhoto(image: image, onDismiss: { dismiss() }).ignoresSafeArea()
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.body.weight(.semibold))
                    .foregroundStyle(.white).frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding(16)
            .accessibilityLabel("Close photo")
        }
        .statusBarHidden()
    }
}

/// UIKit handles bounded zoom, panning, and gesture coordination without scaling the controls.
private struct ZoomablePhoto: UIViewRepresentable {
    let image: UIImage
    let onDismiss: () -> Void
    func makeUIView(context: Context) -> PhotoScrollView {
        let view = PhotoScrollView()
        view.setImage(image)
        view.onDismiss = onDismiss
        return view
    }
    func updateUIView(_ view: PhotoScrollView, context: Context) {
        view.setImage(image)
        view.onDismiss = onDismiss
    }
}

private final class PhotoScrollView: UIScrollView, UIScrollViewDelegate {
    private let photo = UIImageView()
    private var previousSize = CGSize.zero
    var onDismiss: (() -> Void)?
    private let dismissDelegate = PhotoDismissDelegate()
    var canStartDismissal: Bool {
        PhotoDismissRules.isFullyZoomedOut(zoomScale: zoomScale, minimum: minimumZoomScale) && !isZooming && !isZoomBouncing
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        backgroundColor = .black
        minimumZoomScale = 1
        maximumZoomScale = 6
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        photo.contentMode = .scaleAspectFit
        photo.isAccessibilityElement = true
        photo.accessibilityLabel = "Mailbox photo. Pinch or double-tap to zoom. When fully zoomed out, swipe down firmly to close."
        addSubview(photo)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
        let dismissPan = UIPanGestureRecognizer(target: self, action: #selector(swipeToDismiss(_:)))
        dismissPan.maximumNumberOfTouches = 1
        dismissDelegate.photoView = self
        dismissPan.delegate = dismissDelegate
        addGestureRecognizer(dismissPan)
        // The dismiss recognizer declines immediately while zoomed in, leaving normal panning intact.
        panGestureRecognizer.require(toFail: dismissPan)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setImage(_ image: UIImage) {
        guard photo.image !== image else { return }
        setZoomScale(1, animated: false)
        photo.image = image
        previousSize = .zero
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != previousSize, bounds.width > 0, bounds.height > 0,
           let image = photo.image, image.size.width > 0, image.size.height > 0 {
            previousSize = bounds.size
            setZoomScale(1, animated: false)
            let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
            photo.frame = CGRect(origin: .zero, size: CGSize(width: image.size.width * scale, height: image.size.height * scale))
            contentSize = photo.bounds.size
        }
        centerPhoto()
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPhoto() }
    private func centerPhoto() {
        contentInset = UIEdgeInsets(top: max(0, (bounds.height - photo.frame.height) / 2), left: max(0, (bounds.width - photo.frame.width) / 2), bottom: 0, right: 0)
    }
    @objc private func swipeToDismiss(_ gesture: UIPanGestureRecognizer) {
        let distance = gesture.translation(in: superview)
        switch gesture.state {
        case .changed:
            guard canStartDismissal else { resetDismissal(); return }
            transform = CGAffineTransform(translationX: 0, y: min(180, max(0, distance.y) * 0.6))
        case .ended:
            if canStartDismissal && PhotoDismissRules.isFirmDownwardSwipe(distance: distance, velocity: gesture.velocity(in: superview)) {
                onDismiss?()
            } else { resetDismissal() }
        case .cancelled, .failed: resetDismissal()
        default: break
        }
    }
    private func resetDismissal() {
        UIView.animate(withDuration: 0.2, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) { self.transform = .identity }
    }

    @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
        if zoomScale > 1.01 { setZoomScale(1, animated: true); return }
        let point = gesture.location(in: photo)
        let scale: CGFloat = 3
        zoom(to: CGRect(x: point.x - bounds.width / scale / 2, y: point.y - bounds.height / scale / 2,
                        width: bounds.width / scale, height: bounds.height / scale), animated: true)
    }
}

private final class PhotoDismissDelegate: NSObject, UIGestureRecognizerDelegate {
    weak var photoView: PhotoScrollView?
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let photoView, photoView.canStartDismissal,
              let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
        return PhotoDismissRules.isDownward(velocity: pan.velocity(in: photoView.superview))
    }
}


struct RemoteMailboxPhoto: View {
    let url: URL
    let onOpen: (UIImage) -> Void
    @State private var image: UIImage?
    @State private var failed = false
    @State private var attempt = UUID()
    var body: some View {
        Group {
            if let image {
                Button { onOpen(image) } label: { Image(uiImage: image).resizable().scaledToFit() }
                    .buttonStyle(.plain).accessibilityLabel("Open mailbox photo full screen")
            } else if failed {
                VStack(spacing: 8) {
                    Text("Photo unavailable").font(.headline)
                    Button("Try again") { attempt = UUID() }.buttonStyle(.bordered)
                }
            } else { ProgressView("Loading photo…") }
        }
        .task(id: attempt) {
            failed = false
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                try Task.checkCancellation()
                guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 128 * 1024,
                      let decoded = UIImage(data: data) else { failed = true; return }
                image = decoded
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        .id(url)
    }
}
