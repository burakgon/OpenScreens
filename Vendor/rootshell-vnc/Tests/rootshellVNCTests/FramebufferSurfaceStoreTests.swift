import CoreVideo
import XCTest
@testable import RFBProtocol
@testable import RFBRendering

/// A display surface is brought up to date with only what changed since it
/// was last shown. Whatever was written, in whatever order, it has to end up
/// holding exactly the framebuffer, and a small change has to stay small.
final class FramebufferSurfaceStoreTests: XCTestCase {

    // MARK: - Reading pixels back

    /// The surface's pixels as BGRA words, row by row from the top.
    private func pixels(_ buffer: CVPixelBuffer) -> [UInt32] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let base = CVPixelBufferGetBaseAddress(buffer)!
        var result = [UInt32]()
        result.reserveCapacity(width * height)
        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt32.self)
            result.append(contentsOf: UnsafeBufferPointer(start: row, count: width))
        }
        return result
    }

    /// What a surface showing this part of a 32-bit framebuffer must hold:
    /// its pixels, each made opaque.
    private func expected(
        _ framebuffer: Framebuffer, x: Int = 0, y: Int = 0, width: Int, height: Int
    ) -> [UInt32] {
        let data = framebuffer.getPixels(x: x, y: y, width: width, height: height)
        return data.withUnsafeBytes { raw in
            (0..<(width * height)).map {
                raw.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self) | 0xff00_0000
            }
        }
    }

    private func rawRect(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> FramebufferRect {
        FramebufferRect(
            x: UInt16(x), y: UInt16(y), width: UInt16(width), height: UInt16(height),
            encoding: .raw)
    }

    /// Raw pixels of one colour, with the padding byte a server may leave
    /// at zero.
    private func solid(_ width: Int, _ height: Int, blue: UInt8, green: UInt8, red: UInt8) -> Data {
        var data = Data(capacity: width * height * 4)
        for _ in 0..<(width * height) {
            data.append(contentsOf: [blue, green, red, 0])
        }
        return data
    }

    private func makeRenderer(width: Int, height: Int) -> (Framebuffer, FramebufferRenderer) {
        let framebuffer = Framebuffer(width: width, height: height, pixelFormat: .bgra8888)
        return (framebuffer, FramebufferRenderer(framebuffer: framebuffer, pixelFormat: .bgra8888))
    }

    /// Holds the last two frames the way the screen does, so earlier ones go
    /// back to the pool and are handed out again.
    private struct Screen {
        var displayed: CVPixelBuffer?
        var previous: CVPixelBuffer?
        mutating func show(_ buffer: CVPixelBuffer) {
            previous = displayed
            displayed = buffer
        }
    }

    // MARK: - Tests

    func testTheFirstFrameIsTheWholeFramebufferMadeOpaque() throws {
        let (framebuffer, renderer) = makeRenderer(width: 64, height: 48)
        try renderer.applyRect(
            rect: rawRect(0, 0, 64, 48),
            data: solid(64, 48, blue: 0x10, green: 0x20, red: 0x30))

        let frame = try XCTUnwrap(renderer.makeSurfaceFrame())

        XCTAssertEqual(CVPixelBufferGetWidth(frame), 64)
        XCTAssertEqual(CVPixelBufferGetHeight(frame), 48)
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(frame), kCVPixelFormatType_32BGRA)
        XCTAssertNotNil(CVPixelBufferGetIOSurface(frame), "a layer shows a surface, not memory")
        let shown = pixels(frame)
        XCTAssertEqual(shown, expected(framebuffer, width: 64, height: 48))
        // The server's zero padding byte must not reach the screen as alpha.
        XCTAssertEqual(shown[0], 0xff30_2010)
        XCTAssertEqual(renderer.lastSurfaceFrameCopiedPixelCount, 64 * 48)
    }

    func testAFramebufferNothingWasWrittenToIsStillShownWhole() throws {
        let (framebuffer, renderer) = makeRenderer(width: 16, height: 8)
        let frame = try XCTUnwrap(renderer.makeSurfaceFrame())
        XCTAssertEqual(pixels(frame), expected(framebuffer, width: 16, height: 8))
        XCTAssertEqual(pixels(frame), [UInt32](repeating: 0xff00_0000, count: 16 * 8))
    }

    func testASmallChangeCopiesOnlyWhatChanged() throws {
        let width = 640, height = 400
        let (framebuffer, renderer) = makeRenderer(width: width, height: height)
        try renderer.applyRect(
            rect: rawRect(0, 0, width, height),
            data: solid(width, height, blue: 0x40, green: 0x40, red: 0x40))
        var screen = Screen()

        // Let every surface in rotation be filled once.
        for _ in 0..<6 {
            screen.show(try XCTUnwrap(renderer.makeSurfaceFrame()))
        }
        XCTAssertEqual(
            renderer.lastSurfaceFrameCopiedPixelCount, 0,
            "a frame with nothing changed copies nothing")

        // A caret: two pixels wide, sixteen high, blinking.
        for blink in 0..<8 {
            let on: UInt8 = blink.isMultiple(of: 2) ? 0xff : 0x40
            try renderer.applyRect(
                rect: rawRect(300, 200, 2, 16),
                data: solid(2, 16, blue: on, green: on, red: on))
            let frame = try XCTUnwrap(renderer.makeSurfaceFrame())
            screen.show(frame)

            XCTAssertEqual(pixels(frame), expected(framebuffer, width: width, height: height))
            // The same 32 pixels, however many frames the surface missed.
            XCTAssertEqual(renderer.lastSurfaceFrameCopiedPixelCount, 32)
        }
    }

    func testEverySurfaceCatchesUpOnTheFramesItMissed() throws {
        let width = 64, height = 64
        let (framebuffer, renderer) = makeRenderer(width: width, height: height)
        var screen = Screen()
        for _ in 0..<4 {
            screen.show(try XCTUnwrap(renderer.makeSurfaceFrame()))
        }

        // Each frame changes a different corner. A surface that comes back
        // three frames later has to pick up the corners it did not see.
        let corners = [(0, 0), (56, 0), (0, 56), (56, 56)]
        for step in 0..<12 {
            let (x, y) = corners[step % corners.count]
            let shade = UInt8(20 + step * 15)
            try renderer.applyRect(
                rect: rawRect(x, y, 8, 8),
                data: solid(8, 8, blue: shade, green: shade, red: shade))
            let frame = try XCTUnwrap(renderer.makeSurfaceFrame())
            screen.show(frame)
            XCTAssertEqual(
                pixels(frame), expected(framebuffer, width: width, height: height),
                "frame \(step) does not show the framebuffer")
            XCTAssertLessThanOrEqual(renderer.lastSurfaceFrameCopiedPixelCount, 4 * 64)
        }
    }

    /// The pool lets a surface go when it has been unused for a second, and
    /// the system gives the number it had to the next surface that is made.
    /// A surface is known by what is written on it and not by its number,
    /// so that a new and empty one is never taken for one that held the
    /// picture and given only what changed.
    func testASurfaceMadeAfterThePoolLetOneGoShowsTheFramebuffer() throws {
        let width = 64, height = 64
        let (framebuffer, renderer) = makeRenderer(width: width, height: height)
        try renderer.applyRect(
            rect: rawRect(0, 0, width, height),
            data: solid(width, height, blue: 200, green: 150, red: 100))

        // More surfaces held at once than the pool keeps.
        var held: [CVPixelBuffer] = []
        for _ in 0..<6 {
            held.append(try XCTUnwrap(renderer.makeSurfaceFrame()))
        }
        held.removeAll()
        // Long enough for the pool to let go of the ones it does not keep.
        Thread.sleep(forTimeInterval: 1.6)

        for step in 0..<7 {
            try renderer.applyRect(
                rect: rawRect(step, 0, 1, 1),
                data: solid(1, 1, blue: 1, green: 2, red: 3))
            let frame = try XCTUnwrap(renderer.makeSurfaceFrame())
            held.append(frame)
            XCTAssertEqual(
                pixels(frame), expected(framebuffer, width: width, height: height),
                "frame \(step) does not show the framebuffer")
        }
    }

    func testAnyMixOfUpdatesHeldForAnyNumberOfFramesShowsTheFramebuffer() throws {
        let width = 97, height = 61
        let (framebuffer, renderer) = makeRenderer(width: width, height: height)
        var generator = SystemRandomNumberGenerator()
        var held: [CVPixelBuffer] = []

        for step in 0..<400 {
            for _ in 0..<Int.random(in: 0...3, using: &generator) {
                let w = Int.random(in: 1...40, using: &generator)
                let h = Int.random(in: 1...30, using: &generator)
                let x = Int.random(in: 0...(width - 1), using: &generator)
                let y = Int.random(in: 0...(height - 1), using: &generator)
                // Some rectangles run past the right and bottom edges, as a
                // server's may after a resize it has not caught up with.
                if Bool.random(using: &generator) {
                    let clippedW = min(w, width - x), clippedH = min(h, height - y)
                    renderer.applyCopyRect(
                        rect: FramebufferRect(
                            x: UInt16(x), y: UInt16(y),
                            width: UInt16(clippedW), height: UInt16(clippedH),
                            encoding: .copyRect),
                        srcX: UInt16(Int.random(in: 0...(width - clippedW), using: &generator)),
                        srcY: UInt16(Int.random(in: 0...(height - clippedH), using: &generator)))
                } else {
                    try renderer.applyRect(
                        rect: rawRect(x, y, w, h),
                        data: solid(
                            w, h,
                            blue: UInt8.random(in: 0...255, using: &generator),
                            green: UInt8.random(in: 0...255, using: &generator),
                            red: UInt8.random(in: 0...255, using: &generator)))
                }
            }

            let frame = try XCTUnwrap(renderer.makeSurfaceFrame())
            XCTAssertEqual(
                pixels(frame), expected(framebuffer, width: width, height: height),
                "frame \(step) does not show the framebuffer")

            // Keep between none and a dozen frames alive, so surfaces come
            // back after one frame, after many, or are new.
            held.append(frame)
            let keep = Int.random(in: 0...12, using: &generator)
            if held.count > keep {
                held.removeFirst(held.count - keep)
            }
        }
    }

    func testOneDisplayOfSeveralIsASurfaceOfItsOwnSize() throws {
        let (framebuffer, renderer) = makeRenderer(width: 96, height: 32)
        try renderer.applyRect(
            rect: rawRect(0, 0, 48, 32),
            data: solid(48, 32, blue: 0xff, green: 0, red: 0))
        try renderer.applyRect(
            rect: rawRect(48, 0, 48, 32),
            data: solid(48, 32, blue: 0, green: 0, red: 0xff))
        let second = FramebufferDamage.Rect(x: 48, y: 0, width: 48, height: 32)
        var screen = Screen()

        for _ in 0..<5 {
            let frame = try XCTUnwrap(renderer.makeSurfaceFrame(region: second))
            screen.show(frame)
            XCTAssertEqual(CVPixelBufferGetWidth(frame), 48)
            XCTAssertEqual(CVPixelBufferGetHeight(frame), 32)
            XCTAssertEqual(pixels(frame), expected(framebuffer, x: 48, y: 0, width: 48, height: 32))
        }

        // A change on the display that is not shown costs nothing.
        try renderer.applyRect(
            rect: rawRect(4, 4, 8, 8), data: solid(8, 8, blue: 9, green: 9, red: 9))
        screen.show(try XCTUnwrap(renderer.makeSurfaceFrame(region: second)))
        XCTAssertEqual(renderer.lastSurfaceFrameCopiedPixelCount, 0)

        // One that straddles the two is copied as far as it shows.
        try renderer.applyRect(
            rect: rawRect(44, 10, 8, 4), data: solid(8, 4, blue: 1, green: 2, red: 3))
        let frame = try XCTUnwrap(renderer.makeSurfaceFrame(region: second))
        screen.show(frame)
        XCTAssertEqual(renderer.lastSurfaceFrameCopiedPixelCount, 4 * 4)
        XCTAssertEqual(pixels(frame), expected(framebuffer, x: 48, y: 0, width: 48, height: 32))

        // Choosing the other display starts from a whole copy of it.
        let first = FramebufferDamage.Rect(x: 0, y: 0, width: 48, height: 32)
        let other = try XCTUnwrap(renderer.makeSurfaceFrame(region: first))
        XCTAssertEqual(pixels(other), expected(framebuffer, x: 0, y: 0, width: 48, height: 32))
        XCTAssertEqual(renderer.lastSurfaceFrameCopiedPixelCount, 48 * 32)
    }

    func testARegionThatMissesTheFramebufferShowsAllOfIt() throws {
        let (framebuffer, renderer) = makeRenderer(width: 32, height: 16)
        let stale = FramebufferDamage.Rect(x: 400, y: 0, width: 32, height: 16)
        let frame = try XCTUnwrap(renderer.makeSurfaceFrame(region: stale))
        XCTAssertEqual(CVPixelBufferGetWidth(frame), 32)
        XCTAssertEqual(pixels(frame), expected(framebuffer, width: 32, height: 16))
    }

    func testAResizedFramebufferIsShownWholeAtItsNewSize() throws {
        let (framebuffer, renderer) = makeRenderer(width: 32, height: 16)
        var screen = Screen()
        for _ in 0..<4 {
            screen.show(try XCTUnwrap(renderer.makeSurfaceFrame()))
        }

        renderer.handleDesktopResize(width: 40, height: 24)
        try renderer.applyRect(
            rect: rawRect(30, 14, 8, 8), data: solid(8, 8, blue: 0xaa, green: 0xbb, red: 0xcc))
        let frame = try XCTUnwrap(renderer.makeSurfaceFrame())

        XCTAssertEqual(CVPixelBufferGetWidth(frame), 40)
        XCTAssertEqual(CVPixelBufferGetHeight(frame), 24)
        XCTAssertEqual(pixels(frame), expected(framebuffer, width: 40, height: 24))
        XCTAssertEqual(renderer.lastSurfaceFrameCopiedPixelCount, 40 * 24)
    }

    func testAnAdaptiveCodecRectangleIsCopiedOutToTheTilesItDrew() throws {
        let (framebuffer, renderer) = makeRenderer(width: 32, height: 32)
        var screen = Screen()
        for _ in 0..<4 {
            screen.show(try XCTUnwrap(renderer.makeSurfaceFrame()))
        }

        // One white tile and three repeats of it. The rectangle says twelve
        // pixels a side; the codec draws whole tiles, sixteen a side.
        var payload = Data([0, 0, 0, 9, 0, 15, 25, 0, 0, 8])
        payload.append(contentsOf: [0x01, 0x88, 0x00])
        try renderer.applyRect(
            rect: FramebufferRect(
                x: 3, y: 5, width: 12, height: 12,
                encoding: .appleMultiVariantScreenshare),
            data: payload)
        XCTAssertEqual(
            framebuffer.getPixels(x: 18, y: 20, width: 1, height: 1),
            Data([0xff, 0xff, 0xff, 0xff]),
            "the codec is expected to draw past the rectangle's edge")

        let frame = try XCTUnwrap(renderer.makeSurfaceFrame())
        XCTAssertEqual(pixels(frame), expected(framebuffer, width: 32, height: 32))
        XCTAssertEqual(renderer.lastSurfaceFrameCopiedPixelCount, 16 * 16)
    }

    func testQuantizationTablesAloneCopyNothing() throws {
        let (_, renderer) = makeRenderer(width: 32, height: 32)
        var screen = Screen()
        for _ in 0..<4 {
            screen.show(try XCTUnwrap(renderer.makeSurfaceFrame()))
        }
        var tables = Data([0, 0, 0, 129, 2])
        tables.append(Data(repeating: 1, count: 128))
        try renderer.applyRect(
            rect: FramebufferRect(
                x: 0, y: 0, width: 32, height: 32,
                encoding: .appleMultiVariantScreenshare),
            data: tables)
        screen.show(try XCTUnwrap(renderer.makeSurfaceFrame()))
        XCTAssertEqual(renderer.lastSurfaceFrameCopiedPixelCount, 0)
    }

    func testThousandsOfColoursAreWidenedToFullRange() throws {
        let framebuffer = Framebuffer(width: 4, height: 1, pixelFormat: .rgb555)
        let renderer = FramebufferRenderer(framebuffer: framebuffer, pixelFormat: .rgb555)
        // Little-endian XRGB1555: white, red, a mid grey, and blue with the
        // unused top bit set.
        let words: [UInt16] = [0x7fff, 0x7c00, 16 << 10 | 16 << 5 | 16, 0x801f]
        var data = Data()
        for word in words {
            data.append(UInt8(word & 0xff))
            data.append(UInt8(word >> 8))
        }
        try renderer.applyRect(rect: rawRect(0, 0, 4, 1), data: data)

        let frame = try XCTUnwrap(renderer.makeSurfaceFrame())

        XCTAssertEqual(pixels(frame), [
            0xffff_ffff,  // full white, not 0xf8f8f8
            0xffff_0000,
            0xff84_8484,
            0xff00_00ff,
        ])
    }

    func testCopyingRefusesADestinationThatIsNotInsideTheFramebuffer() {
        let framebuffer = Framebuffer(width: 8, height: 8, pixelFormat: .bgra8888)
        var target = [UInt32](repeating: 0x1234_5678, count: 16 * 16)
        let everything = [FramebufferDamage.Rect(x: 0, y: 0, width: 16, height: 16)]
        let copied = target.withUnsafeMutableBytes {
            framebuffer.copyOpaqueBGRA(
                everything, to: $0.baseAddress!, bytesPerRow: 64, width: 16, height: 16)
        }
        XCTAssertFalse(copied)
        XCTAssertEqual(target, [UInt32](repeating: 0x1234_5678, count: 16 * 16))
    }

    func testCopyingLeavesPixelsOutsideTheRectanglesAlone() {
        let framebuffer = Framebuffer(width: 8, height: 4, pixelFormat: .bgra8888)
        framebuffer.fillRect(
            x: 0, y: 0, width: 8, height: 4, pixel: Data([0x11, 0x22, 0x33, 0x00]))
        // A destination with rows longer than its pixels, as surfaces have.
        let bytesPerRow = 48
        var target = [UInt8](repeating: 0xee, count: bytesPerRow * 4)
        let copied = target.withUnsafeMutableBytes {
            framebuffer.copyOpaqueBGRA(
                [FramebufferDamage.Rect(x: 2, y: 1, width: 3, height: 2)],
                to: $0.baseAddress!, bytesPerRow: bytesPerRow, width: 8, height: 4)
        }
        XCTAssertTrue(copied)
        for y in 0..<4 {
            for x in 0..<12 {
                let offset = y * bytesPerRow + x * 4
                let pixel = Array(target[offset..<(offset + 4)])
                let inside = (2..<5).contains(x) && (1..<3).contains(y)
                XCTAssertEqual(
                    pixel, inside ? [0x11, 0x22, 0x33, 0xff] : [0xee, 0xee, 0xee, 0xee],
                    "pixel \(x),\(y)")
            }
        }
    }
}
