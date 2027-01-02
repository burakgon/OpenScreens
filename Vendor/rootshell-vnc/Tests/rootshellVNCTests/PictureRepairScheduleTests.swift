import RFBRendering
import XCTest
@testable import rootshellVNC

final class PictureRepairScheduleTests: XCTestCase {
    private let ms: UInt64 = 1_000_000

    private func health(
        since: UInt64?, lastLoss: UInt64 = 0, repairs: Int = 0
    ) -> VideoStreamManager.PictureHealth {
        var health = VideoStreamManager.PictureHealth()
        health.damagedSinceNanos = since
        health.lastLossNanos = lastLoss
        health.repairs = repairs
        return health
    }

    /// What is done, and when, looked at every 250 ms.
    private func run(
        _ schedule: inout PictureRepairSchedule, from: UInt64 = 1_000, for length: UInt64,
        health: (UInt64) -> VideoStreamManager.PictureHealth
    ) -> [(UInt64, PictureRepairSchedule.Action)] {
        stride(from: from, through: from + length, by: 250).compactMap { now in
            let action = schedule.next(health(now), nowNanos: now * ms)
            return action == .none ? nil : (now - from, action)
        }
    }

    func testNothingIsAskedForWhileThePictureIsWhole() {
        var schedule = PictureRepairSchedule()
        XCTAssertTrue(run(&schedule, for: 10_000) { _ in health(since: nil) }.isEmpty)
    }

    func testAKeyFrameIsAskedForAtOnceAndThenLessAndLessOften() {
        var schedule = PictureRepairSchedule()
        // Packets keep getting lost.
        let asked = run(&schedule, for: 8_000) {
            health(since: 1_000 * ms, lastLoss: $0 * ms, repairs: 1)
        }
        XCTAssertEqual(asked.map(\.0), [0, 1_000, 2_000, 3_000, 5_000, 7_000])
        XCTAssertEqual(asked.map(\.1), [
            .ask, .ask, .ask, .askForLessThenAsk, .askForLessThenAsk,
            .askForLessThenAsk])
    }

    func testANewDamageIsAskedForAtOnce() {
        var schedule = PictureRepairSchedule()
        XCTAssertEqual(schedule.next(health(since: 1_000 * ms), nowNanos: 1_000 * ms), .ask)
        // Repaired and damaged again between two looks.
        XCTAssertEqual(
            schedule.next(health(since: 1_100 * ms, repairs: 1), nowNanos: 1_100 * ms), .ask)
        XCTAssertEqual(schedule.attempts, 1)
    }

    /// A Mac that has never answered heals the picture by itself. It is not
    /// asked without end, for less, or for a new stream.
    func testAMacThatAnswersNothingIsLeftAlone() {
        var schedule = PictureRepairSchedule()
        let asked = run(&schedule, for: 60_000) { _ in
            health(since: 1_000 * ms, lastLoss: 1_000 * ms)
        }
        XCTAssertEqual(asked.map(\.0), [0, 1_000, 2_000, 3_000, 4_000])
        XCTAssertTrue(asked.allSatisfy { $0.1 == .ask })
        XCTAssertTrue(schedule.isIgnored)

        // Each later damage is asked for once: the answer may have been lost.
        _ = schedule.next(health(since: nil), nowNanos: 70_000 * ms)
        let later = run(&schedule, from: 80_000, for: 20_000) { _ in
            health(since: 80_000 * ms, lastLoss: 80_000 * ms)
        }
        XCTAssertEqual(later.map(\.0), [0])
    }

    func testAMacThatStopsAnsweringIsAskedForANewStreamOnce() {
        var schedule = PictureRepairSchedule()
        let asked = run(&schedule, for: 30_000) { _ in
            health(since: 1_000 * ms, lastLoss: 1_000 * ms, repairs: 2)
        }
        let streams = asked.filter { $0.1 == .askForNewStream }.map(\.0)
        XCTAssertEqual(streams, [5_000], "once loss has been over for five seconds")
    }
}
