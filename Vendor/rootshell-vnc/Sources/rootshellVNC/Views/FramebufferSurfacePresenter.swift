import CoreGraphics
import CoreVideo
import Foundation
import QuartzCore

/// Shows the framebuffer of a Standard or plain VNC connection on a layer.
///
/// The session fills display surfaces off the main thread and hands each one
/// here to be shown. A surface is shown as it is: nothing is copied or
/// converted on the way to the screen, which an image published for every
/// frame cannot avoid.
///
/// A host places ``layer`` and gives it a frame, as it does for the High
/// Performance renderers' layers. A session uses it when its configuration
/// asks for ``VNCConfiguration/FramebufferPresentation/layer``.
@MainActor
public final class FramebufferSurfacePresenter {
    /// The layer the picture is shown on. It stretches the picture to its
    /// bounds, and smooths it when that makes it smaller.
    public let layer = CALayer()

    /// How many pictures have been shown since this was made. A host can
    /// count the pictures a second from it.
    public private(set) var presentedFrameCount: UInt64 = 0

    /// The size in pixels of the picture now shown, or nil when there is
    /// none.
    public private(set) var presentedPixelSize: CGSize?

    // The system reads a surface for a short while after the next one has
    // replaced it. Holding the last two keeps either from being reused
    // early.
    private var displayed: CVPixelBuffer?
    private var previous: CVPixelBuffer?
    /// Shown instead of a surface when none could be made.
    private var displayedImage: CGImage?

    public init() {
        layer.contentsGravity = .resize
        layer.minificationFilter = .trilinear
        layer.magnificationFilter = .linear
        layer.isOpaque = true
        layer.actions = [
            "contents": NSNull(), "bounds": NSNull(), "position": NSNull(),
            "hidden": NSNull(),
        ]
    }

    /// True while a picture is shown.
    public var hasContents: Bool { displayed != nil || displayedImage != nil }

    /// The picture now shown, copied into an image of its own. Nil when
    /// there is none.
    public func snapshotImage() -> CGImage? {
        guard let displayed else { return displayedImage }
        CVPixelBufferLockBaseAddress(displayed, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(displayed, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(displayed) else { return nil }
        let width = CVPixelBufferGetWidth(displayed)
        let height = CVPixelBufferGetHeight(displayed)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(displayed)
        // A copy: the surface is written again a few frames from now.
        let data = Data(bytes: base, count: bytesPerRow * height)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            // What an image of the framebuffer has always carried, and what
            // the system shows the same as the surface's sRGB.
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue:
                CGImageAlphaInfo.noneSkipFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent)
    }

    func present(_ buffer: CVPixelBuffer) {
        guard let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else {
            return
        }
        setContents(surface)
        previous = displayed
        displayed = buffer
        displayedImage = nil
        presentedPixelSize = CGSize(
            width: CVPixelBufferGetWidth(buffer),
            height: CVPixelBufferGetHeight(buffer))
        presentedFrameCount &+= 1
    }

    /// For a framebuffer no surface could be made from.
    func present(_ image: CGImage) {
        setContents(image)
        previous = nil
        displayed = nil
        displayedImage = image
        presentedPixelSize = CGSize(width: image.width, height: image.height)
        presentedFrameCount &+= 1
    }

    func clear() {
        guard hasContents || layer.contents != nil else { return }
        setContents(nil)
        previous = nil
        displayed = nil
        displayedImage = nil
        presentedPixelSize = nil
    }

    private func setContents(_ contents: Any?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = contents
        CATransaction.commit()
    }
}
