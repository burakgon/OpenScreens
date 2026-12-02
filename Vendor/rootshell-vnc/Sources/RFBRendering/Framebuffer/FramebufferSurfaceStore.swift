import CoreGraphics
import CoreVideo
import Foundation
import IOSurface

/// Keeps the display surfaces a framebuffer is presented from.
///
/// A presented frame is a whole surface that the system reads at its own
/// pace, so the frame after it needs a different one. A surface comes back
/// from the pool a few frames later, still holding what it last showed, and
/// only what has changed since then is copied into it. A caret that blinks on
/// a large desktop then moves a few hundred bytes, where a snapshot of the
/// framebuffer would move all of it for every frame.
///
/// Not thread-safe: use it from the queue that writes the framebuffer.
public final class FramebufferSurfaceStore {
    /// How many frames of damage are remembered. A surface that has been
    /// away for longer than this is copied whole.
    static let historyLimit = 8

    private var pool: CVPixelBufferPool?
    private var poolWidth = 0
    private var poolHeight = 0
    private var poolOrigin = (x: 0, y: 0)
    private var generation: UInt64 = 0
    /// What each recent frame changed, oldest first.
    private var history: [(generation: UInt64, damage: FramebufferDamage)] = []
    /// The frame a surface was last brought up to date for is written on
    /// the surface itself, under this key.
    ///
    /// A table of surfaces by their numbers outlives the surfaces. The pool
    /// lets a surface go when it has been unused for a second, the system
    /// gives the number it had to the next surface that is made, and the
    /// table then takes that new and empty surface for the one that held
    /// the picture: it is given only what changed, and shows nothing else.
    /// What is written on a surface goes when the surface does.
    private static let stampKey = "com.rootshell.vnc.framebuffer-frame"
    /// Which store wrote a stamp, and in which of its runs of frames. A run
    /// ends whenever what is written on the surfaces is no longer to be
    /// believed.
    private let identity = UInt64.random(in: 1...UInt64(Int64.max))
    private var run: UInt64 = 0
    private let colorSpace: CGColorSpace?

    /// Pixels copied for the most recent frame, for statistics and tests.
    public private(set) var lastCopiedPixelCount = 0

    /// - Parameter colorSpace: What the framebuffer's values mean. RFB does
    ///   not say, and sRGB is what servers assume.
    public init(colorSpace: CGColorSpace? = CGColorSpace(name: CGColorSpace.sRGB)) {
        self.colorSpace = colorSpace
    }

    /// Forget every surface. The next frame is copied whole.
    public func reset() {
        pool = nil
        poolWidth = 0
        poolHeight = 0
        poolOrigin = (0, 0)
        history.removeAll(keepingCapacity: true)
        forgetSurfaces()
    }

    /// A surface holding the framebuffer as it is now.
    ///
    /// - Parameters:
    ///   - damage: Everything written to the framebuffer since the previous
    ///     call.
    ///   - region: The part of the framebuffer to show, for one display of
    ///     several. Nil shows all of it.
    /// - Returns: Nil when no surface could be made, or the framebuffer's
    ///   pixels cannot be presented this way.
    public func makeFrame(
        from framebuffer: Framebuffer,
        damage: FramebufferDamage,
        region: FramebufferDamage.Rect? = nil
    ) -> CVPixelBuffer? {
        let size = framebuffer.size
        let whole = FramebufferDamage.Rect(
            x: 0, y: 0, width: Int(size.width), height: Int(size.height))
        guard whole.width > 0, whole.height > 0 else { return nil }
        // A region that misses the framebuffer is a layout that has not
        // caught up with a resize; all of the picture is better than none.
        let shown = region?.clipped(width: whole.width, height: whole.height) ?? whole
        let width = shown.width
        let height = shown.height

        if pool == nil || poolWidth != width || poolHeight != height
            || poolOrigin.x != shown.x || poolOrigin.y != shown.y {
            reset()
            pool = Self.makePool(width: width, height: height)
            poolWidth = width
            poolHeight = height
            poolOrigin = (shown.x, shown.y)
        }
        guard let pool else { return nil }

        generation &+= 1
        history.append((generation, damage))
        if history.count > Self.historyLimit {
            history.removeFirst(history.count - Self.historyLimit)
        }

        var created: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &created)
                == kCVReturnSuccess,
              let buffer = created else {
            forgetSurfaces()
            return nil
        }
        let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue()

        var needed = FramebufferDamage.everything
        if let surface,
           let known = frame(writtenOn: surface),
           let oldest = history.first,
           known &+ 1 >= oldest.generation {
            needed = .nothing
            for entry in history where entry.generation > known {
                needed.formUnion(entry.damage)
            }
        } else if let surface {
            tag(buffer, surface: surface)
        }

        let rects = needed.coversEverything
            ? [shown]
            : needed.clipped(width: whole.width, height: whole.height)
        CVPixelBufferLockBaseAddress(buffer, [])
        let copied: Bool
        if let base = CVPixelBufferGetBaseAddress(buffer),
           CVPixelBufferGetWidth(buffer) == width,
           CVPixelBufferGetHeight(buffer) == height {
            copied = framebuffer.copyOpaqueBGRA(
                rects,
                to: base,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                origin: (shown.x, shown.y),
                width: width,
                height: height)
        } else {
            copied = false
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])

        guard copied else {
            forgetSurfaces()
            return nil
        }
        lastCopiedPixelCount = rects.reduce(0) { total, rect in
            let columns = min(rect.x + rect.width, shown.x + width) - max(rect.x, shown.x)
            let rows = min(rect.y + rect.height, shown.y + height) - max(rect.y, shown.y)
            return total + max(0, columns) * max(0, rows)
        }
        if let surface {
            write(frame: generation, on: surface)
        }
        return buffer
    }

    /// After a frame that could not be made, no surface's history can be
    /// trusted: the damage handed in was not applied to anything.
    private func forgetSurfaces() {
        run &+= 1
    }

    /// The frame this store brought the surface up to date for, in the run
    /// of frames it is in now. Nil for a surface that is new, or was last
    /// written in a run that has ended.
    private func frame(writtenOn surface: IOSurfaceRef) -> UInt64? {
        guard let stamp = IOSurfaceCopyValue(surface, Self.stampKey as CFString) as? [NSNumber],
              stamp.count == 3,
              stamp[0].uint64Value == identity,
              stamp[1].uint64Value == run else { return nil }
        return stamp[2].uint64Value
    }

    private func write(frame: UInt64, on surface: IOSurfaceRef) {
        let stamp = [NSNumber(value: identity), NSNumber(value: run), NSNumber(value: frame)]
        IOSurfaceSetValue(surface, Self.stampKey as CFString, stamp as CFArray)
    }

    private func tag(_ buffer: CVPixelBuffer, surface: IOSurfaceRef) {
        guard let colorSpace else { return }
        CVBufferSetAttachment(
            buffer, kCVImageBufferCGColorSpaceKey, colorSpace, .shouldPropagate)
        if let propertyList = colorSpace.copyPropertyList() {
            IOSurfaceSetValue(surface, kIOSurfaceColorSpace, propertyList)
        } else if let name = colorSpace.name {
            IOSurfaceSetValue(surface, kIOSurfaceColorSpace, name)
        }
    }

    private static func makePool(width: Int, height: Int) -> CVPixelBufferPool? {
        let poolAttributes: [String: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey as String: 3,
        ]
        let pixelAttributes: [String: Any] = [
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfaceCoreAnimationCompatibilityKey as String: true,
        ]
        var pool: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(
            kCFAllocatorDefault,
            poolAttributes as CFDictionary,
            pixelAttributes as CFDictionary,
            &pool) == kCVReturnSuccess else { return nil }
        return pool
    }
}
