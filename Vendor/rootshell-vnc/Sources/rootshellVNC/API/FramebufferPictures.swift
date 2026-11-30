import RFBProtocol

/// Rectangles of picture received on the current connection in Standard
/// and Full Quality, which draw the picture rectangle by rectangle. Only
/// rectangles that carry pixels to decode are counted: not CopyRect, and not
/// Apple's control-only adaptive messages.
public struct FramebufferPictureCounts: Equatable, Sendable {
    /// Decoded and drawn.
    public var drawn = 0
    /// Arrived, and turned down by their decoder.
    public var notDrawn = 0

    public init() {}
}

/// Notices pictures that keep arriving and cannot be drawn.
///
/// Such a session looks connected and its statistics show data coming in,
/// while the screen stays black. A Mac asked for Thousands of Colours in
/// Standard did exactly that: it sent its adaptive picture, which is drawn
/// in 32-bit pixels only, and not one rectangle of it could be drawn.
struct UndrawablePictureTracker {
    /// Rectangles in a row that fail before the pictures are given up on. A
    /// healthy Mac session in Standard drew every one of the 69 rectangles a
    /// 14-second probe received; the Thousands one failed every rectangle,
    /// several a second whenever anything on the screen moved.
    static let limit = 5

    private(set) var counts = FramebufferPictureCounts()
    private var failuresInARow = 0
    private var hasGivenUp = false

    /// Takes the rectangles of one update that carry pixels, in the order
    /// they arrived, each with why it could not be drawn if it could not.
    ///
    /// - Returns: What went wrong, once, when `limit` rectangles in a row
    ///   have failed; otherwise nil.
    mutating func ingest(_ rects: [(encoding: Encoding, failure: String?)]) -> String? {
        var verdict: String?
        for rect in rects {
            guard let failure = rect.failure else {
                counts.drawn += 1
                failuresInARow = 0
                continue
            }
            counts.notDrawn += 1
            failuresInARow += 1
            if failuresInARow >= Self.limit, !hasGivenUp {
                hasGivenUp = true
                verdict = "pictures sent as \(rect.encoding.displayName) could not be drawn (\(failure))"
            }
        }
        return verdict
    }
}
