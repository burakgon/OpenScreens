import Foundation
import RFBProtocol
import XCTest
@testable import rootshellVNC

final class UndrawablePictureTrackerTests: XCTestCase {
    private let failed = (
        encoding: Encoding.appleMultiVariantScreenshare,
        failure: String?("Apple DCT requires a 32-bit framebuffer"))
    private let drawn = (encoding: Encoding.appleMultiVariantScreenshare, failure: String?.none)

    /// A picture that fails now and then is not given up on. One whose
    /// rectangles fail one after another is, once, with what went wrong.
    func testGivesUpOnceWhenRectanglesFailInARow() {
        var tracker = UndrawablePictureTracker()
        let almost = Array(repeating: failed, count: UndrawablePictureTracker.limit - 1)

        XCTAssertNil(tracker.ingest(almost + [drawn]))
        // The drawn rectangle started the count again.
        XCTAssertNil(tracker.ingest(almost))
        XCTAssertEqual(
            tracker.ingest([failed]),
            "pictures sent as Apple Adaptive DCT could not be drawn "
                + "(Apple DCT requires a 32-bit framebuffer)")
        XCTAssertNil(tracker.ingest(almost + almost))

        XCTAssertEqual(tracker.counts.drawn, 1)
        XCTAssertEqual(tracker.counts.notDrawn, almost.count * 4 + 1)
    }

    /// Only rectangles with pixels to decode are counted. Copies of pixels
    /// already there, and Apple's messages that carry quantization tables,
    /// would otherwise make a picture that cannot be drawn look drawn.
    func testOnlyRectanglesWithPixelsToDecodeAreCounted() {
        func rect(_ encoding: Encoding) -> FramebufferRect {
            FramebufferRect(x: 0, y: 0, width: 1, height: 1, encoding: encoding)
        }
        func adaptive(type: UInt8) -> Data { Data([0, 0, 0, 0, type]) }
        let policy = StandardFramebufferPresentationPolicy.self

        XCTAssertTrue(policy.decodesPixels(rect(.zrle), payload: Data()))
        XCTAssertTrue(policy.decodesPixels(rect(.appleMultiVariantScreenshare), payload: adaptive(type: 0)))
        XCTAssertTrue(policy.decodesPixels(rect(.appleMultiVariantScreenshare), payload: adaptive(type: 1)))
        XCTAssertFalse(policy.decodesPixels(rect(.appleMultiVariantScreenshare), payload: adaptive(type: 2)))
        XCTAssertFalse(policy.decodesPixels(rect(.copyRect), payload: Data(count: 4)))
        XCTAssertFalse(policy.decodesPixels(rect(.unknown(1102)), payload: Data()))
    }
}
