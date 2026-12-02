import Foundation

/// The parts of a framebuffer that changed, in pixels from the top left.
///
/// Presenting a framebuffer copies it somewhere the display can read. Copying
/// only what changed is what keeps a small update small: a blinking caret on
/// a 5K desktop is a few hundred bytes to move, not 59 MB.
public struct FramebufferDamage: Sendable, Equatable {
    public struct Rect: Sendable, Equatable {
        public var x: Int
        public var y: Int
        public var width: Int
        public var height: Int

        public init(x: Int, y: Int, width: Int, height: Int) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        var maxX: Int { x + width }
        var maxY: Int { y + height }
        var area: Int { width * height }

        func contains(_ other: Rect) -> Bool {
            other.x >= x && other.y >= y && other.maxX <= maxX && other.maxY <= maxY
        }

        func union(_ other: Rect) -> Rect {
            let minX = min(x, other.x)
            let minY = min(y, other.y)
            return Rect(
                x: minX, y: minY,
                width: max(maxX, other.maxX) - minX,
                height: max(maxY, other.maxY) - minY)
        }

        func clipped(width boundsWidth: Int, height boundsHeight: Int) -> Rect? {
            let minX = max(0, x)
            let minY = max(0, y)
            let clippedMaxX = min(boundsWidth, maxX)
            let clippedMaxY = min(boundsHeight, maxY)
            guard clippedMaxX > minX, clippedMaxY > minY else { return nil }
            return Rect(x: minX, y: minY, width: clippedMaxX - minX, height: clippedMaxY - minY)
        }
    }

    /// More rectangles than this are folded into the box around them all. A
    /// server that redraws a screen in hundreds of strips has changed most of
    /// it anyway, and a long list costs more to walk than it saves.
    static let maximumRectCount = 48

    public private(set) var rects: [Rect] = []
    /// True when everything must be copied: a new or resized framebuffer, or
    /// a surface whose history is not known.
    public private(set) var coversEverything = false

    public init() {}

    public static let nothing = FramebufferDamage()

    public static let everything: FramebufferDamage = {
        var damage = FramebufferDamage()
        damage.coversEverything = true
        return damage
    }()

    public var isEmpty: Bool { !coversEverything && rects.isEmpty }

    public mutating func add(x: Int, y: Int, width: Int, height: Int) {
        guard !coversEverything, width > 0, height > 0 else { return }
        add(Rect(x: x, y: y, width: width, height: height))
    }

    public mutating func add(_ rect: Rect) {
        guard !coversEverything, rect.width > 0, rect.height > 0 else { return }
        if rects.contains(where: { $0.contains(rect) }) { return }
        rects.removeAll { rect.contains($0) }
        rects.append(rect)
        if rects.count > Self.maximumRectCount {
            let box = rects.dropFirst().reduce(rects[0]) { $0.union($1) }
            rects = [box]
        }
    }

    public mutating func formUnion(_ other: FramebufferDamage) {
        guard !coversEverything else { return }
        if other.coversEverything {
            self = .everything
            return
        }
        for rect in other.rects { add(rect) }
    }

    /// The rectangles to copy for a framebuffer of this size: everything
    /// outside it is dropped, and "everything" becomes the one full rectangle.
    public func clipped(width: Int, height: Int) -> [Rect] {
        guard width > 0, height > 0 else { return [] }
        if coversEverything {
            return [Rect(x: 0, y: 0, width: width, height: height)]
        }
        return rects.compactMap { $0.clipped(width: width, height: height) }
    }
}
