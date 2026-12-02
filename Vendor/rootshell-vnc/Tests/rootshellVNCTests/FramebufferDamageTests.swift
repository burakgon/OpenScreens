import XCTest
@testable import RFBRendering

/// What changed in a framebuffer is what gets copied to the screen, so the
/// list has to cover every changed pixel and should cover little else.
final class FramebufferDamageTests: XCTestCase {
    private typealias Rect = FramebufferDamage.Rect

    func testNothingIsEmptyAndEverythingIsNot() {
        XCTAssertTrue(FramebufferDamage.nothing.isEmpty)
        XCTAssertFalse(FramebufferDamage.everything.isEmpty)
        XCTAssertTrue(FramebufferDamage.everything.coversEverything)
    }

    func testARectangleWithNoAreaIsIgnored() {
        var damage = FramebufferDamage()
        damage.add(x: 4, y: 4, width: 0, height: 10)
        damage.add(x: 4, y: 4, width: 10, height: 0)
        damage.add(x: 4, y: 4, width: -3, height: 5)
        XCTAssertTrue(damage.isEmpty)
    }

    func testARectangleInsideAnotherIsNotKeptTwice() {
        var damage = FramebufferDamage()
        damage.add(x: 0, y: 0, width: 100, height: 100)
        damage.add(x: 10, y: 10, width: 20, height: 20)
        XCTAssertEqual(damage.rects, [Rect(x: 0, y: 0, width: 100, height: 100)])
    }

    func testALargerRectangleReplacesTheOnesItCovers() {
        var damage = FramebufferDamage()
        damage.add(x: 10, y: 10, width: 20, height: 20)
        damage.add(x: 40, y: 40, width: 5, height: 5)
        damage.add(x: 200, y: 0, width: 8, height: 8)
        damage.add(x: 0, y: 0, width: 100, height: 100)
        XCTAssertEqual(damage.rects, [
            Rect(x: 200, y: 0, width: 8, height: 8),
            Rect(x: 0, y: 0, width: 100, height: 100),
        ])
    }

    func testRectanglesApartStayApart() {
        var damage = FramebufferDamage()
        damage.add(x: 0, y: 0, width: 8, height: 8)
        damage.add(x: 3000, y: 1400, width: 8, height: 8)
        // Two carets at opposite corners are 128 pixels, not a whole screen.
        XCTAssertEqual(damage.rects.count, 2)
        XCTAssertEqual(damage.rects.reduce(0) { $0 + $1.width * $1.height }, 128)
    }

    func testMoreRectanglesThanTheLimitFoldIntoTheBoxAroundThem() {
        var damage = FramebufferDamage()
        for index in 0...FramebufferDamage.maximumRectCount {
            damage.add(x: index * 10, y: index * 4, width: 4, height: 2)
        }
        let last = FramebufferDamage.maximumRectCount
        XCTAssertEqual(damage.rects, [
            Rect(x: 0, y: 0, width: last * 10 + 4, height: last * 4 + 2),
        ])
        // What comes after the fold is still tracked.
        damage.add(x: 5000, y: 5000, width: 1, height: 1)
        XCTAssertEqual(damage.rects.count, 2)
    }

    func testEverythingAbsorbsWhatIsAdded() {
        var damage = FramebufferDamage.everything
        damage.add(x: 1, y: 2, width: 3, height: 4)
        XCTAssertTrue(damage.coversEverything)
        XCTAssertTrue(damage.rects.isEmpty)
        XCTAssertEqual(
            damage.clipped(width: 64, height: 48),
            [Rect(x: 0, y: 0, width: 64, height: 48)])
    }

    func testAUnionKeepsBothSidesAndEverythingWins() {
        var damage = FramebufferDamage()
        damage.add(x: 0, y: 0, width: 4, height: 4)
        var other = FramebufferDamage()
        other.add(x: 100, y: 100, width: 4, height: 4)
        damage.formUnion(other)
        XCTAssertEqual(damage.rects.count, 2)

        damage.formUnion(.everything)
        XCTAssertTrue(damage.coversEverything)

        var nothing = FramebufferDamage.nothing
        nothing.formUnion(.nothing)
        XCTAssertTrue(nothing.isEmpty)
    }

    func testClippingTrimsWhatCrossesAnEdgeAndDropsWhatLiesOutside() {
        var damage = FramebufferDamage()
        damage.add(x: -10, y: -10, width: 30, height: 30)
        damage.add(x: 90, y: 40, width: 30, height: 30)
        damage.add(x: 500, y: 500, width: 10, height: 10)
        XCTAssertEqual(damage.clipped(width: 100, height: 50), [
            Rect(x: 0, y: 0, width: 20, height: 20),
            Rect(x: 90, y: 40, width: 10, height: 10),
        ])
        XCTAssertEqual(damage.clipped(width: 0, height: 50), [])
    }
}
