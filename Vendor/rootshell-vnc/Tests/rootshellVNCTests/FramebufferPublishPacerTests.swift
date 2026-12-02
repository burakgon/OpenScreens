import XCTest
import RFBProtocol
@testable import RFBRendering
@testable import rootshellVNC

/// When a changed framebuffer is shown decides both how late a picture is
/// and whether it is a picture the remote screen ever had.
final class FramebufferPublishPacerTests: XCTestCase {
    private let millisecond: UInt64 = 1_000_000
    private func pacer(
        minimumInterval: UInt64 = 16,
        minimumRunInterval: UInt64 = 0,
        quietGap: UInt64 = 3,
        longestQuietGap: UInt64? = nil,
        maximumWait: UInt64 = 8
    ) -> FramebufferPublishPacer {
        FramebufferPublishPacer(timing: .init(
            minimumInterval: minimumInterval * millisecond,
            minimumRunInterval: minimumRunInterval * millisecond,
            quietGap: quietGap * millisecond,
            longestQuietGap: longestQuietGap.map { $0 * millisecond },
            maximumWait: maximumWait * millisecond))
    }

    func testNothingIsDueUntilSomethingChanges() {
        let pacer = pacer()
        XCTAssertNil(pacer.deadline)
        XCTAssertFalse(pacer.hasPendingChange)
    }

    func testAWholeUpdateIsDueAtOnce() {
        var pacer = pacer()
        pacer.noteUpdate(.whole, at: 100 * millisecond)
        XCTAssertEqual(pacer.deadline, 100 * millisecond)
        XCTAssertTrue(pacer.pendingIsWhole)
    }

    func testWholeUpdatesAreShownNoFasterThanTheFrameRateAndTheLastOneIsNotLost() {
        var pacer = pacer(minimumInterval: 16)
        pacer.noteUpdate(.whole, at: 100 * millisecond)
        pacer.notePublished(at: 100 * millisecond)
        XCTAssertNil(pacer.deadline)

        // Two more inside one frame: one picture, when the frame is over.
        pacer.noteUpdate(.whole, at: 104 * millisecond)
        pacer.noteUpdate(.whole, at: 109 * millisecond)
        XCTAssertEqual(pacer.deadline, 116 * millisecond)
        pacer.notePublished(at: 116 * millisecond)
        XCTAssertNil(pacer.deadline)

        // Long after the last picture, the next is not held back.
        pacer.noteUpdate(.whole, at: 500 * millisecond)
        XCTAssertEqual(pacer.deadline, 500 * millisecond)
    }

    func testARunOfPartialUpdatesIsDueWhenItPauses() throws {
        var pacer = pacer(quietGap: 3, maximumWait: 20)
        // Twelve pieces of one frame, half a millisecond apart, as a Mac
        // sends them.
        var now = 100 * millisecond
        for _ in 0..<12 {
            pacer.noteUpdate(.partial, at: now)
            // Never due while pieces are still arriving.
            XCTAssertGreaterThan(try XCTUnwrap(pacer.deadline), now)
            now += millisecond / 2
        }
        let lastPiece = now - millisecond / 2
        XCTAssertEqual(pacer.deadline, lastPiece + 3 * millisecond)
        XCTAssertFalse(pacer.pendingIsWhole)
    }

    func testAPictureThatNeverStopsChangingIsStillTaken() throws {
        var pacer = pacer(quietGap: 3, maximumWait: 8)
        let start = 100 * millisecond
        var now = start
        // A piece every two milliseconds, for ever: the pause never comes.
        for _ in 0..<20 {
            pacer.noteUpdate(.partial, at: now)
            XCTAssertLessThanOrEqual(try XCTUnwrap(pacer.deadline), start + 8 * millisecond)
            now += 2 * millisecond
        }
        XCTAssertEqual(pacer.deadline, start + 8 * millisecond)

        // The wait is counted again from the first change after a picture.
        pacer.notePublished(at: start + 8 * millisecond)
        pacer.noteUpdate(.partial, at: start + 9 * millisecond)
        XCTAssertEqual(pacer.deadline, start + 12 * millisecond)
    }

    func testAPartialUpdateIsNotHeldBackByTheRateOfWholeOnes() {
        var pacer = pacer(minimumInterval: 1_000, quietGap: 3, maximumWait: 8)
        pacer.noteUpdate(.partial, at: 100 * millisecond)
        pacer.notePublished(at: 103 * millisecond)
        pacer.noteUpdate(.partial, at: 110 * millisecond)
        // The server paces these itself; a second's wait would freeze it.
        XCTAssertEqual(pacer.deadline, 113 * millisecond)
        XCTAssertTrue(pacer.mayShowRun(at: 113 * millisecond))
    }

    func testAWholeUpdateAmongPartialOnesMakesThePictureWhole() {
        var pacer = pacer()
        pacer.noteUpdate(.partial, at: 100 * millisecond)
        pacer.noteUpdate(.whole, at: 101 * millisecond)
        XCTAssertEqual(pacer.deadline, 100 * millisecond)
        XCTAssertTrue(pacer.pendingIsWhole)
    }

    // MARK: Where one run ends and the next begins

    func testAPieceAboveTheOneBeforeItBeginsANewRun() {
        var pacer = pacer(quietGap: 1_000, maximumWait: 1_000)
        var now = 100 * millisecond
        // One frame, from the top of the screen down.
        for top in [0, 88, 112, 112, 448] {
            XCTAssertFalse(
                pacer.beginsNewRun(.partial, firstTop: top, lastTop: top, at: now),
                "a piece at or below the one before it is more of the same run")
            pacer.noteUpdate(.partial, at: now)
            now += millisecond
        }
        // The next frame starts at the top again.
        XCTAssertTrue(pacer.beginsNewRun(.partial, firstTop: 24, lastTop: 24, at: now))
    }

    func testANewRunWithNothingWaitingHasNoPictureToTake() {
        var pacer = pacer(quietGap: 3)
        XCTAssertFalse(pacer.beginsNewRun(
            .partial, firstTop: 400, lastTop: 400, at: 100 * millisecond))
        pacer.noteUpdate(.partial, at: 100 * millisecond)
        // The run paused and was shown.
        pacer.notePublished(at: 103 * millisecond)
        XCTAssertFalse(
            pacer.beginsNewRun(.partial, firstTop: 0, lastTop: 0, at: 120 * millisecond),
            "the picture before this piece is on screen already")
        pacer.noteUpdate(.partial, at: 120 * millisecond)
        // The order is still followed from there.
        XCTAssertFalse(pacer.beginsNewRun(
            .partial, firstTop: 300, lastTop: 300, at: 121 * millisecond))
        pacer.noteUpdate(.partial, at: 121 * millisecond)
        XCTAssertTrue(pacer.beginsNewRun(
            .partial, firstTop: 10, lastTop: 10, at: 122 * millisecond))
    }

    func testAnUpdateOfSeveralPiecesIsPlacedByItsFirstAndFollowedFromItsLast() {
        var pacer = pacer(quietGap: 1_000, maximumWait: 1_000)
        XCTAssertFalse(pacer.beginsNewRun(
            .partial, firstTop: 100, lastTop: 500, at: 100 * millisecond))
        pacer.noteUpdate(.partial, at: 100 * millisecond)
        // Above the last piece of the update before, though below its first.
        XCTAssertTrue(pacer.beginsNewRun(
            .partial, firstTop: 300, lastTop: 900, at: 101 * millisecond))
        pacer.noteTaken()
        pacer.noteUpdate(.partial, at: 101 * millisecond)
        XCTAssertFalse(pacer.beginsNewRun(
            .partial, firstTop: 900, lastTop: 900, at: 102 * millisecond))
    }

    func testWholeUpdatesHaveNoRuns() {
        var pacer = pacer(minimumInterval: 1_000)
        pacer.noteUpdate(.whole, at: 100 * millisecond)
        pacer.notePublished(at: 100 * millisecond)
        XCTAssertFalse(pacer.beginsNewRun(
            .whole, firstTop: 500, lastTop: 500, at: 101 * millisecond))
        pacer.noteUpdate(.whole, at: 101 * millisecond)
        // An ordinary server's next update may start anywhere.
        XCTAssertFalse(pacer.beginsNewRun(
            .whole, firstTop: 0, lastTop: 0, at: 102 * millisecond))
        // And a whole update that waits out its frame is not taken early by
        // the pieces that follow it.
        XCTAssertFalse(pacer.beginsNewRun(
            .partial, firstTop: 500, lastTop: 500, at: 102 * millisecond))
        pacer.noteUpdate(.partial, at: 102 * millisecond)
        XCTAssertTrue(pacer.pendingIsWhole)
        XCTAssertFalse(pacer.beginsNewRun(
            .partial, firstTop: 0, lastTop: 0, at: 103 * millisecond))
    }

    // MARK: How long a pause is an end

    /// One piece at `top`, applied at `time` milliseconds.
    private func piece(
        _ pacer: inout FramebufferPublishPacer, top: Int, at time: UInt64
    ) -> Bool {
        let begins = pacer.beginsNewRun(
            .partial, firstTop: top, lastTop: top, at: time * millisecond)
        if begins { pacer.noteTaken() }
        pacer.noteUpdate(.partial, at: time * millisecond)
        return begins
    }

    func testAPauseARunWentOnAfterIsNotAnEndTheNextTime() {
        var pacer = pacer(quietGap: 3, longestQuietGap: 8, maximumWait: 100)
        // A small piece, and five milliseconds later a large one below it,
        // which is how long the Mac took to make it. The pause looked like
        // the end, and the small piece was shown alone.
        _ = piece(&pacer, top: 100, at: 1_000)
        XCTAssertEqual(pacer.deadline, 1_003 * millisecond)
        pacer.notePublished(at: 1_003 * millisecond)
        _ = piece(&pacer, top: 300, at: 1_005)
        // Not twice: the next pause has to be longer than that one was.
        XCTAssertEqual(pacer.quietGap(at: 1_005 * millisecond), 7_250_000)
        XCTAssertEqual(pacer.deadline, 1_005 * millisecond + 7_250_000)

        // The next frame begins, which shows the frame before it whole...
        XCTAssertTrue(piece(&pacer, top: 100, at: 1_017))
        // ...and its own pause is waited out.
        XCTAssertEqual(pacer.deadline, 1_017 * millisecond + 7_250_000)
        _ = piece(&pacer, top: 300, at: 1_022)
        XCTAssertEqual(pacer.deadline, 1_022 * millisecond + 7_250_000)
    }

    func testThePauseWaitedOutHasALimit() {
        var pacer = pacer(quietGap: 3, longestQuietGap: 8, maximumWait: 100)
        _ = piece(&pacer, top: 100, at: 1_000)
        _ = piece(&pacer, top: 300, at: 1_012)
        // Twelve milliseconds were seen. Eight are waited, so that a screen
        // refreshed 120 times a second is not run together.
        XCTAssertEqual(pacer.quietGap(at: 1_012 * millisecond), 8_000_000)
    }

    func testWhatTeachesNothing() {
        var pacer = pacer(quietGap: 3, longestQuietGap: 8, maximumWait: 100)
        // A pause shorter than the one already waited for.
        _ = piece(&pacer, top: 100, at: 1_000)
        _ = piece(&pacer, top: 300, at: 1_002)
        XCTAssertEqual(pacer.quietGap(at: 1_002 * millisecond), 3 * millisecond)
        // A piece in the same place again: the next frame of the same
        // area, after the time between two frames.
        _ = piece(&pacer, top: 300, at: 1_010)
        XCTAssertEqual(pacer.quietGap(at: 1_010 * millisecond), 3 * millisecond)
        // A piece above: the next frame.
        _ = piece(&pacer, top: 100, at: 1_018)
        XCTAssertEqual(pacer.quietGap(at: 1_018 * millisecond), 3 * millisecond)
        // A piece further down long after: something else changed.
        _ = piece(&pacer, top: 500, at: 1_040)
        XCTAssertEqual(pacer.quietGap(at: 1_040 * millisecond), 3 * millisecond)
        // Whole updates have no runs to pause.
        var whole = self.pacer(minimumInterval: 0, quietGap: 3, longestQuietGap: 8)
        _ = whole.beginsNewRun(.whole, firstTop: 100, lastTop: 100, at: 1_000 * millisecond)
        whole.noteUpdate(.whole, at: 1_000 * millisecond)
        _ = whole.beginsNewRun(.whole, firstTop: 300, lastTop: 300, at: 1_005 * millisecond)
        XCTAssertEqual(whole.quietGap(at: 1_005 * millisecond), 3 * millisecond)
    }

    func testALongerPauseIsForgottenWhenRunsStopPausing() {
        var pacer = pacer(quietGap: 3, longestQuietGap: 8, maximumWait: 100)
        _ = piece(&pacer, top: 100, at: 1_000)
        _ = piece(&pacer, top: 300, at: 1_005)
        XCTAssertEqual(pacer.quietGap(at: 1_005 * millisecond), 7_250_000)
        // Still remembered a moment later, so that one frame without the
        // large piece does not undo it...
        XCTAssertEqual(pacer.quietGap(at: 1_400 * millisecond), 7_250_000)
        // ...and gone after half a second, so that a letter typed then
        // waits three milliseconds and not seven.
        XCTAssertEqual(pacer.quietGap(at: 1_505 * millisecond), 3 * millisecond)
        pacer.notePublished(at: 1_600 * millisecond)
        _ = piece(&pacer, top: 100, at: 2_000)
        XCTAssertEqual(pacer.deadline, 2_003 * millisecond)

        // While runs keep pausing, the longest lately is what counts, and a
        // shorter one takes its place only when the longer is old.
        _ = piece(&pacer, top: 300, at: 2_006)
        XCTAssertEqual(pacer.quietGap(at: 2_006 * millisecond), 8_000_000)
        _ = piece(&pacer, top: 100, at: 2_020)
        _ = piece(&pacer, top: 300, at: 2_024)
        XCTAssertEqual(pacer.quietGap(at: 2_024 * millisecond), 8_000_000)
        for frame in 1...30 {
            let start = 2_024 + UInt64(frame) * 20
            _ = piece(&pacer, top: 100, at: start)
            _ = piece(&pacer, top: 300, at: start + 4)
        }
        XCTAssertEqual(pacer.quietGap(at: 2_628 * millisecond), 6 * millisecond)
    }

    // MARK: Keeping pictures apart

    func testAPictureOfARunTakenTooSoonAfterTheLastIsHeld() {
        var pacer = pacer(minimumRunInterval: 8, quietGap: 3, maximumWait: 16)
        XCTAssertTrue(pacer.mayShowRun(at: 0), "nothing has been shown yet")
        pacer.noteUpdate(.partial, at: 100 * millisecond)
        pacer.notePublished(at: 103 * millisecond)
        XCTAssertEqual(pacer.earliestRunShow, 111 * millisecond)

        pacer.noteUpdate(.partial, at: 104 * millisecond)
        XCTAssertEqual(pacer.deadline, 107 * millisecond)
        XCTAssertFalse(pacer.mayShowRun(at: 107 * millisecond))
        // Taken when it is whole, to be shown when it may be.
        pacer.noteTaken()
        XCTAssertNil(pacer.deadline)
        XCTAssertFalse(pacer.hasPendingChange)
        XCTAssertEqual(pacer.earliestRunShow, 111 * millisecond)
        XCTAssertFalse(pacer.mayShowRun(at: 111 * millisecond - 1))
        XCTAssertTrue(pacer.mayShowRun(at: 111 * millisecond))
        pacer.noteShown(at: 111 * millisecond)
        XCTAssertEqual(pacer.earliestRunShow, 119 * millisecond)
    }

    func testResetForgetsWhatWaitsWhatWasShownAndWhereTheRunWas() {
        var pacer = pacer(minimumInterval: 1_000, minimumRunInterval: 1_000)
        pacer.noteUpdate(.whole, at: 100 * millisecond)
        pacer.notePublished(at: 100 * millisecond)
        pacer.noteUpdate(.whole, at: 200 * millisecond)
        _ = pacer.beginsNewRun(
            .partial, firstTop: 700, lastTop: 700, at: 200 * millisecond)
        pacer.reset()
        XCTAssertNil(pacer.deadline)
        // A new connection's first picture does not wait out the old one's
        // frame.
        pacer.noteUpdate(.whole, at: 300 * millisecond)
        XCTAssertEqual(pacer.deadline, 300 * millisecond)
        XCTAssertTrue(pacer.mayShowRun(at: 300 * millisecond))
        // Nor is its first piece measured against the old one's last.
        pacer.reset()
        pacer.noteUpdate(.partial, at: 400 * millisecond)
        XCTAssertFalse(pacer.beginsNewRun(
            .partial, firstTop: 0, lastTop: 0, at: 401 * millisecond))
    }

    func testResetForgetsHowLongRunsPaused() {
        var pacer = pacer(quietGap: 3, longestQuietGap: 8, maximumWait: 100)
        _ = piece(&pacer, top: 100, at: 1_000)
        _ = piece(&pacer, top: 300, at: 1_005)
        XCTAssertEqual(pacer.quietGap(at: 1_005 * millisecond), 7_250_000)
        pacer.reset()
        // Another Mac, or another network, has pauses of its own.
        XCTAssertEqual(pacer.quietGap(at: 1_006 * millisecond), 3 * millisecond)
    }

    func testTimingForAFrameRate() {
        let sixty = FramebufferPublishPacer.Timing.forFrameRate(60)
        XCTAssertEqual(sixty.minimumInterval, 16_666_666)
        XCTAssertEqual(sixty.quietGap, 3_000_000)
        XCTAssertEqual(sixty.longestQuietGap, 8_000_000)
        // Two frames: the whole of one from a Mac that needs all the time
        // between two to send it.
        XCTAssertEqual(sixty.maximumWait, 33_333_332)
        // Two pictures of one frame are both shown.
        XCTAssertEqual(sixty.minimumRunInterval, 8_333_333)
        // A rate chosen to do less is kept to.
        let thirty = FramebufferPublishPacer.Timing.forFrameRate(30)
        XCTAssertEqual(thirty.minimumRunInterval, 33_333_333)
        XCTAssertEqual(thirty.maximumWait, 66_666_666)
        // A timing made by hand has one pause unless it is given two.
        XCTAssertEqual(
            FramebufferPublishPacer.Timing(
                minimumInterval: 1, quietGap: 5, maximumWait: 9).longestQuietGap, 5)
        XCTAssertEqual(
            FramebufferPublishPacer.Timing(
                minimumInterval: 1, quietGap: 5, longestQuietGap: 2,
                maximumWait: 9).longestQuietGap, 5)
        // A slow rate does not stretch the wait for a pause.
        XCTAssertEqual(FramebufferPublishPacer.Timing.forFrameRate(1).quietGap, 3_000_000)
        XCTAssertEqual(FramebufferPublishPacer.Timing.forFrameRate(0).minimumInterval, 1_000_000_000)
    }
}

/// The pacer on a real queue and a real timer.
final class FramebufferPublishSchedulerTests: XCTestCase {
    /// Stands in for the framebuffer: says when a picture of it was taken
    /// and when one was shown, and which.
    private final class Pictures: @unchecked Sendable {
        private let lock = NSLock()
        private var takenNames: [String] = []
        private var shownNames: [String] = []
        private var shownTimes: [UInt64] = []

        func take(_ name: String = "picture") -> FramebufferPublishScheduler.TakePicture {
            { [self] in
                lock.lock(); takenNames.append(name); lock.unlock()
                return { [self] in
                    lock.lock()
                    shownNames.append(name)
                    shownTimes.append(DispatchTime.now().uptimeNanoseconds)
                    lock.unlock()
                }
            }
        }

        var taken: [String] { lock.lock(); defer { lock.unlock() }; return takenNames }
        var shown: [String] { lock.lock(); defer { lock.unlock() }; return shownNames }
        var times: [UInt64] { lock.lock(); defer { lock.unlock() }; return shownTimes }
    }

    private func makeScheduler(
        minimumInterval: UInt64 = 16_000_000,
        minimumRunInterval: UInt64 = 0,
        quietGap: UInt64 = 20_000_000,
        maximumWait: UInt64 = 60_000_000
    ) -> (FramebufferPublishScheduler, DispatchQueue) {
        let queue = DispatchQueue(label: "test.framebuffer", qos: .userInitiated)
        return (FramebufferPublishScheduler(
            queue: queue,
            timing: .init(
                minimumInterval: minimumInterval,
                minimumRunInterval: minimumRunInterval,
                quietGap: quietGap,
                maximumWait: maximumWait)), queue)
    }

    private func wait(_ seconds: TimeInterval, on queue: DispatchQueue) {
        let waited = expectation(description: "waited")
        queue.asyncAfter(deadline: .now() + seconds) { waited.fulfill() }
        wait(for: [waited], timeout: seconds + 5)
    }

    func testAWholeUpdateIsShownBeforeTheCallReturns() {
        let (scheduler, queue) = makeScheduler()
        let pictures = Pictures()
        queue.sync {
            scheduler.noteUpdate(.whole, takePicture: pictures.take())
            XCTAssertEqual(pictures.shown.count, 1)
        }
    }

    func testARunOfPartialUpdatesIsShownOnceAfterItPauses() throws {
        let (scheduler, queue) = makeScheduler(quietGap: 20_000_000, maximumWait: 200_000_000)
        let pictures = Pictures()
        var lastPiece: UInt64 = 0
        for _ in 0..<10 {
            queue.sync {
                scheduler.noteUpdate(.partial, takePicture: pictures.take())
                lastPiece = DispatchTime.now().uptimeNanoseconds
            }
            XCTAssertEqual(pictures.taken.count, 0, "taken while pieces were still arriving")
            Thread.sleep(forTimeInterval: 0.002)
        }
        wait(0.15, on: queue)
        XCTAssertEqual(pictures.shown.count, 1)
        let waited = try XCTUnwrap(pictures.times.first) - lastPiece
        XCTAssertGreaterThanOrEqual(waited, 19_000_000)
        XCTAssertLessThan(waited, 60_000_000)
    }

    func testTheLatestWayToTakeAPictureIsTheOneUsed() {
        let (scheduler, queue) = makeScheduler(quietGap: 10_000_000)
        let pictures = Pictures()
        queue.sync {
            scheduler.noteUpdate(.partial, takePicture: pictures.take("first"))
            scheduler.noteUpdate(.partial, takePicture: pictures.take("second"))
        }
        wait(0.1, on: queue)
        XCTAssertEqual(pictures.shown, ["second"])
    }

    func testResetDropsWhatWaits() {
        let (scheduler, queue) = makeScheduler(quietGap: 10_000_000)
        let pictures = Pictures()
        queue.sync {
            scheduler.noteUpdate(.partial, takePicture: pictures.take())
            scheduler.reset()
        }
        wait(0.1, on: queue)
        XCTAssertEqual(pictures.taken.count, 0)
    }

    func testPublishNowShowsWithoutAChangeAndCancelsTheWait() {
        let (scheduler, queue) = makeScheduler(quietGap: 10_000_000)
        let pictures = Pictures()
        queue.sync {
            scheduler.noteUpdate(.partial, takePicture: pictures.take("waiting"))
            scheduler.publishNow(pictures.take("now"))
            XCTAssertEqual(pictures.shown, ["now"])
        }
        wait(0.1, on: queue)
        // What was waiting was shown by the picture just taken.
        XCTAssertEqual(pictures.shown, ["now"])
    }

    func testWholeUpdatesInsideOneFrameAreShownTwiceNotThreeTimes() {
        let (scheduler, queue) = makeScheduler(minimumInterval: 50_000_000)
        let pictures = Pictures()
        queue.sync {
            scheduler.noteUpdate(.whole, takePicture: pictures.take())
            scheduler.noteUpdate(.whole, takePicture: pictures.take())
            scheduler.noteUpdate(.whole, takePicture: pictures.take())
            XCTAssertEqual(pictures.shown.count, 1)
        }
        wait(0.2, on: queue)
        XCTAssertEqual(pictures.shown.count, 2)
        let times = pictures.times
        XCTAssertGreaterThanOrEqual(times[1] - times[0], 49_000_000)
    }

    /// Applies one frame as a Mac sends it: pieces from the top down.
    private func applyRun(
        _ name: String,
        to scheduler: FramebufferPublishScheduler,
        pictures: Pictures
    ) {
        for top in [0, 80, 160] {
            scheduler.willApply(.partial, firstTop: top, lastTop: top)
            scheduler.noteUpdate(.partial, takePicture: pictures.take(name))
        }
    }

    func testTheNextRunBeginningShowsTheOneBeforeItWithoutAPause() {
        // No pause is ever long enough here: only the order can show a run.
        let (scheduler, queue) = makeScheduler(
            quietGap: 10_000_000_000, maximumWait: 10_000_000_000)
        let pictures = Pictures()
        queue.sync {
            applyRun("one", to: scheduler, pictures: pictures)
            XCTAssertEqual(pictures.taken, [], "a run is not shown while it arrives")
            // The first piece of the next run: the picture is taken as this
            // call is made, before the caller applies the piece.
            scheduler.willApply(.partial, firstTop: 0, lastTop: 0)
            XCTAssertEqual(pictures.shown, ["one"])
            scheduler.noteUpdate(.partial, takePicture: pictures.take("two"))
            for top in [80, 160] {
                scheduler.willApply(.partial, firstTop: top, lastTop: top)
                scheduler.noteUpdate(.partial, takePicture: pictures.take("two"))
            }
            XCTAssertEqual(pictures.shown, ["one"])
            scheduler.willApply(.partial, firstTop: 40, lastTop: 40)
            XCTAssertEqual(pictures.shown, ["one", "two"])
        }
    }

    func testAPictureTakenTooSoonAfterTheLastIsHeldAndThenShown() {
        let (scheduler, queue) = makeScheduler(
            minimumRunInterval: 120_000_000,
            quietGap: 10_000_000_000, maximumWait: 10_000_000_000)
        let pictures = Pictures()
        queue.sync {
            applyRun("one", to: scheduler, pictures: pictures)
            applyRun("two", to: scheduler, pictures: pictures)
            XCTAssertEqual(pictures.shown, ["one"])
            // The second run is whole now, a moment after the first was
            // shown. The picture is taken while it is whole...
            scheduler.willApply(.partial, firstTop: 0, lastTop: 0)
            scheduler.noteUpdate(.partial, takePicture: pictures.take("three"))
            XCTAssertEqual(pictures.taken, ["one", "two"])
            // ...and shown when it may be.
            XCTAssertEqual(pictures.shown, ["one"])
        }
        wait(0.3, on: queue)
        XCTAssertEqual(pictures.shown, ["one", "two"])
        let times = pictures.times
        XCTAssertGreaterThanOrEqual(times[1] - times[0], 119_000_000)
        XCTAssertLessThan(times[1] - times[0], 250_000_000)
    }

    func testANewerPictureTakesThePlaceOfOneThatIsHeld() {
        let (scheduler, queue) = makeScheduler(
            minimumRunInterval: 120_000_000,
            quietGap: 10_000_000_000, maximumWait: 10_000_000_000)
        let pictures = Pictures()
        queue.sync {
            applyRun("one", to: scheduler, pictures: pictures)
            applyRun("two", to: scheduler, pictures: pictures)
            applyRun("three", to: scheduler, pictures: pictures)
            applyRun("four", to: scheduler, pictures: pictures)
            XCTAssertEqual(pictures.taken, ["one", "two", "three"])
            XCTAssertEqual(pictures.shown, ["one"])
        }
        wait(0.3, on: queue)
        // Three has everything two had, and two was never on screen.
        XCTAssertEqual(pictures.shown, ["one", "three"])
    }

    func testAHeldPictureIsDroppedByResetAndByAPictureShownNow() {
        let (scheduler, queue) = makeScheduler(
            minimumRunInterval: 100_000_000,
            quietGap: 10_000_000_000, maximumWait: 10_000_000_000)
        let pictures = Pictures()
        queue.sync {
            applyRun("one", to: scheduler, pictures: pictures)
            applyRun("two", to: scheduler, pictures: pictures)
            applyRun("three", to: scheduler, pictures: pictures)
            XCTAssertEqual(pictures.taken, ["one", "two"])
            scheduler.publishNow(pictures.take("now"))
            XCTAssertEqual(pictures.shown, ["one", "now"])
        }
        wait(0.25, on: queue)
        XCTAssertEqual(pictures.shown, ["one", "now"])

        queue.sync {
            applyRun("four", to: scheduler, pictures: pictures)
            applyRun("five", to: scheduler, pictures: pictures)
            applyRun("six", to: scheduler, pictures: pictures)
            XCTAssertEqual(pictures.shown, ["one", "now", "four"])
            XCTAssertEqual(pictures.taken.last, "five")
            scheduler.reset()
        }
        wait(0.25, on: queue)
        XCTAssertEqual(pictures.shown, ["one", "now", "four"])
    }

    func testAPictureThatCannotBeTakenShowsNothingAndIsNotAskedForAgain() {
        let (scheduler, queue) = makeScheduler(quietGap: 10_000_000)
        final class Attempts: @unchecked Sendable { var count = 0 }
        let attempts = Attempts()
        queue.sync {
            scheduler.noteUpdate(.partial) {
                attempts.count += 1
                return nil
            }
        }
        wait(0.1, on: queue)
        queue.sync { XCTAssertEqual(attempts.count, 1) }
    }
}

/// Which pieces of an update have a place in the order a Mac sends them in.
final class FramebufferRunOrderTests: XCTestCase {
    private func rect(_ y: UInt16, _ encoding: Encoding) -> FramebufferRect {
        FramebufferRect(x: 0, y: y, width: 16, height: 8, encoding: encoding)
    }

    /// An adaptive-codec record of the given kind: 0 draws an area afresh,
    /// 1 refines one drawn before, 2 carries tables.
    private func record(_ kind: UInt8) -> Data {
        Data([0, 0, 0, 1, kind])
    }

    func testAnUpdateIsPlacedByThePiecesThatDrawAfresh() throws {
        let tops = try XCTUnwrap(StandardFramebufferPresentationPolicy.runOrderTops([
            (rect(40, .appleMultiVariantScreenshare), record(0)),
            (rect(96, .raw), Data()),
            (rect(200, .appleMultiVariantScreenshare), record(0)),
        ]))
        XCTAssertEqual(tops.first, 40)
        XCTAssertEqual(tops.last, 200)
    }

    func testARefinementHasNoPlaceOfItsOwn() throws {
        // A large piece is refined in bands, the last of them lower on the
        // screen than the next piece of the same frame.
        XCTAssertNil(StandardFramebufferPresentationPolicy.runOrderTops([
            (rect(784, .appleMultiVariantScreenshare), record(1)),
        ]))
        let tops = try XCTUnwrap(StandardFramebufferPresentationPolicy.runOrderTops([
            (rect(256, .appleMultiVariantScreenshare), record(0)),
            (rect(784, .appleMultiVariantScreenshare), record(1)),
        ]))
        XCTAssertEqual(tops.first, 256)
        XCTAssertEqual(tops.last, 256)
    }

    func testWhatDrawsNothingHasNoPlace() {
        XCTAssertNil(StandardFramebufferPresentationPolicy.runOrderTops([
            (rect(0, .appleMultiVariantScreenshare), record(2)),
            (rect(0, .appleMultiVariantScreenshare), Data([0, 0])),
            (rect(300, .cursor), Data()),
            (rect(0, .desktopSize), Data()),
        ]))
        XCTAssertNil(StandardFramebufferPresentationPolicy.runOrderTops([]))
    }
}
