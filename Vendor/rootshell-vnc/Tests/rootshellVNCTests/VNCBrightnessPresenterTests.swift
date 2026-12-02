import CoreGraphics
import CoreVideo
import XCTest
@testable import rootshellVNC

@MainActor
final class VNCBrightnessPresenterTests: XCTestCase {
    func testUnsupportedRuntimeForcesNeutralGain() {
        XCTAssertEqual(
            VNCBrightnessCapability.effectiveGain(2.0, supported: false),
            1.0)
    }

    func testSupportedRuntimeClampsGain() {
        XCTAssertEqual(
            VNCBrightnessCapability.effectiveGain(0.5, supported: true),
            1.0)
        XCTAssertEqual(
            VNCBrightnessCapability.effectiveGain(2.0, supported: true),
            2.0)
        XCTAssertEqual(
            VNCBrightnessCapability.effectiveGain(32.0, supported: true),
            16.0)
    }

    func testNeutralGainDoesNotCreateEDRSurface() throws {
        let presenter = VNCBrightnessPresenter(contentsGravity: .resizeAspect)
        presenter.setSource(try makeImage(), gain: 1.0)

        XCTAssertFalse(presenter.isPresentingBoostedContent)
        XCTAssertNil(presenter.presentedPixelFormat)
    }

    func testBoostUsesHalfFloatSurfaceWhenAvailable() throws {
        guard VNCBrightnessCapability.isEDRPresentationAvailable else { return }
        let presenter = VNCBrightnessPresenter(contentsGravity: .resizeAspect)
        presenter.setSource(try makeImage(), gain: 1.5)

        XCTAssertTrue(presenter.isPresentingBoostedContent)
        XCTAssertEqual(
            presenter.presentedPixelFormat,
            kCVPixelFormatType_64RGBAHalf)
    }

    /// A session gives its pictures whether they are brightened or not, and
    /// the one it gave last is the one to brighten when the gain is raised.
    func testAPictureGivenBeforeTheGainWasRaisedIsBrightenedWhenItIs() throws {
        guard VNCBrightnessCapability.isEDRPresentationAvailable else { return }
        let presenter = VNCBrightnessPresenter(contentsGravity: .resize)
        presenter.setSource(try makePixelBuffer(), gain: 1.0)
        XCTAssertFalse(presenter.isPresentingBoostedContent)

        presenter.setGain(1.5)

        XCTAssertTrue(presenter.isPresentingBoostedContent)
        XCTAssertEqual(
            presenter.presentedPixelFormat,
            kCVPixelFormatType_64RGBAHalf)
    }

    func testLoweringTheGainAgainTakesTheBrightenedPictureAway() throws {
        guard VNCBrightnessCapability.isEDRPresentationAvailable else { return }
        let presenter = VNCBrightnessPresenter(contentsGravity: .resize)
        presenter.setSource(try makePixelBuffer(), gain: 1.5)
        XCTAssertTrue(presenter.isPresentingBoostedContent)

        presenter.setSource(try makePixelBuffer(), gain: 1.0)

        XCTAssertFalse(presenter.isPresentingBoostedContent)
        XCTAssertNil(presenter.presentedPixelFormat)
    }

    func testAfterAResetThereIsNoPictureLeftToBrighten() throws {
        guard VNCBrightnessCapability.isEDRPresentationAvailable else { return }
        let presenter = VNCBrightnessPresenter(contentsGravity: .resize)
        presenter.setSource(try makePixelBuffer(), gain: 1.0)

        presenter.reset()
        presenter.setGain(1.5)

        XCTAssertFalse(presenter.isPresentingBoostedContent)
    }

    private func makePixelBuffer() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        XCTAssertEqual(
            CVPixelBufferCreate(
                kCFAllocatorDefault, 4, 4, kCVPixelFormatType_32BGRA,
                attributes as CFDictionary, &buffer),
            kCVReturnSuccess)
        let made = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(made, [])
        defer { CVPixelBufferUnlockBaseAddress(made, []) }
        let bytes = try XCTUnwrap(CVPixelBufferGetBaseAddress(made))
        memset(bytes, 0xc0, CVPixelBufferGetBytesPerRow(made) * 4)
        return made
    }

    private func makeImage() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: 2,
            height: 2,
            bitsPerComponent: 8,
            bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(
            CGColor(red: 0.8, green: 0.4, blue: 0.2, alpha: 1.0))
        context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        return try XCTUnwrap(context.makeImage())
    }
}
