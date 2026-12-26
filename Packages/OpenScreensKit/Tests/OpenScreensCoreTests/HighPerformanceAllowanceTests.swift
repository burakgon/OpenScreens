import Foundation
import Testing
@testable import OpenScreensCore

/// What there is of High Performance in a day without OpenScreens Pro.
@Suite struct HighPerformanceAllowanceTests {
    private typealias Rule = HighPerformanceAllowance.Rule

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Istanbul")!
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0) throws -> Date {
        try #require(calendar.date(from: DateComponents(
            year: 2027, month: 1, day: day, hour: hour, minute: minute)))
    }

    @Test func aDayStartsWithAllOfIt() throws {
        let allowance = HighPerformanceAllowance()
        #expect(allowance.left(at: try date(5, 9), calendar: calendar) == Rule.perDay)
        #expect(allowance.mayStart(at: try date(5, 9), calendar: calendar))
    }

    @Test func whatIsUsedIsGoneForTheDay() throws {
        var allowance = HighPerformanceAllowance()
        allowance.use(10 * 60, at: try date(5, 9), calendar: calendar)
        allowance.use(5 * 60, at: try date(5, 14), calendar: calendar)
        #expect(allowance.left(at: try date(5, 23, 59), calendar: calendar) == Rule.perDay - 15 * 60)
    }

    @Test func midnightBringsAllOfItBack() throws {
        var allowance = HighPerformanceAllowance()
        allowance.use(Rule.perDay, at: try date(5, 23, 50), calendar: calendar)
        #expect(allowance.left(at: try date(5, 23, 59), calendar: calendar) == 0)
        #expect(!allowance.mayStart(at: try date(5, 23, 59), calendar: calendar))

        #expect(allowance.left(at: try date(6, 0), calendar: calendar) == Rule.perDay)
        #expect(allowance.mayStart(at: try date(6, 0), calendar: calendar))
        // And what is used then is the new day's.
        allowance.use(60, at: try date(6, 0, 1), calendar: calendar)
        #expect(allowance.left(at: try date(6, 0, 1), calendar: calendar) == Rule.perDay - 60)
    }

    /// A clock that was put right, or a flight across the date line, must
    /// not leave someone without for longer than a day.
    @Test func aDayInThePastIsAnotherDayToo() throws {
        var allowance = HighPerformanceAllowance()
        allowance.use(Rule.perDay, at: try date(6, 12), calendar: calendar)
        #expect(allowance.left(at: try date(5, 12), calendar: calendar) == Rule.perDay)
    }

    @Test func thereIsNeverLessThanNothingLeft() throws {
        var allowance = HighPerformanceAllowance()
        allowance.use(Rule.perDay * 3, at: try date(5, 9), calendar: calendar)
        #expect(allowance.left(at: try date(5, 9), calendar: calendar) == 0)
        // Nor does a clock that ran backwards give any back.
        allowance.use(-600, at: try date(5, 10), calendar: calendar)
        #expect(allowance.left(at: try date(5, 10), calendar: calendar) == 0)
    }

    @Test func aSessionDoesNotStartInWhatIsAsGoodAsNothing() throws {
        var allowance = HighPerformanceAllowance()
        allowance.use(Rule.perDay - Rule.leastToStart, at: try date(5, 9), calendar: calendar)
        #expect(allowance.mayStart(at: try date(5, 9), calendar: calendar))
        allowance.use(1, at: try date(5, 9), calendar: calendar)
        #expect(!allowance.mayStart(at: try date(5, 9), calendar: calendar))
        #expect(allowance.left(at: try date(5, 9), calendar: calendar) > 0)
    }

    @Test func itIsRunningOutWithLittleLeft() throws {
        var allowance = HighPerformanceAllowance()
        #expect(!allowance.isRunningLow(at: try date(5, 9), calendar: calendar))
        allowance.use(Rule.perDay - Rule.runningLow - 1, at: try date(5, 9), calendar: calendar)
        #expect(!allowance.isRunningLow(at: try date(5, 9), calendar: calendar))
        allowance.use(1, at: try date(5, 9), calendar: calendar)
        #expect(allowance.isRunningLow(at: try date(5, 9), calendar: calendar))
        #expect(!allowance.isRunningLow(at: try date(6, 9), calendar: calendar), "the next day has its own")
    }

    @Test func halfOfADayIsNotALook() throws {
        var allowance = HighPerformanceAllowance()
        #expect(!allowance.isHalfUsed(at: try date(5, 9), calendar: calendar))
        allowance.use(Rule.perDay / 2 - 1, at: try date(5, 9), calendar: calendar)
        #expect(!allowance.isHalfUsed(at: try date(5, 9), calendar: calendar))
        allowance.use(1, at: try date(5, 9), calendar: calendar)
        #expect(allowance.isHalfUsed(at: try date(5, 9), calendar: calendar))
        #expect(!allowance.isHalfUsed(at: try date(6, 9), calendar: calendar), "the next day has its own")
    }

    /// With nothing left there is something else to say.
    @Test func whatIsUsedUpIsNotRunningOut() throws {
        var allowance = HighPerformanceAllowance()
        allowance.use(Rule.perDay, at: try date(5, 9), calendar: calendar)
        #expect(!allowance.isRunningLow(at: try date(5, 9), calendar: calendar))
    }

    @Test func thatItIsUsedUpIsSaidOnceADay() throws {
        var allowance = HighPerformanceAllowance()
        allowance.use(Rule.perDay, at: try date(5, 9), calendar: calendar)
        #expect(allowance.isToSayUsedUp(at: try date(5, 9), calendar: calendar))
        allowance.usedUpWasSaid(at: try date(5, 9, 1), calendar: calendar)
        #expect(!allowance.isToSayUsedUp(at: try date(5, 20), calendar: calendar))
        // Nor by the app as it starts the next time.
        let saved = try JSONEncoder().encode(allowance)
        let read = try JSONDecoder().decode(HighPerformanceAllowance.self, from: saved)
        #expect(!read.isToSayUsedUp(at: try date(5, 20), calendar: calendar))

        #expect(allowance.isToSayUsedUp(at: try date(6, 9), calendar: calendar))
        allowance.use(Rule.perDay, at: try date(6, 9), calendar: calendar)
        #expect(allowance.isToSayUsedUp(at: try date(6, 9), calendar: calendar))
    }

    @Test func itOutlastsTheApp() throws {
        var allowance = HighPerformanceAllowance()
        allowance.use(12 * 60, at: try date(5, 9), calendar: calendar)
        let saved = try JSONEncoder().encode(allowance)
        let read = try JSONDecoder().decode(HighPerformanceAllowance.self, from: saved)
        #expect(read == allowance)
        #expect(read.left(at: try date(5, 10), calendar: calendar) == Rule.perDay - 12 * 60)
        // Saved by a version that knew nothing of it yet.
        let nothing = try JSONDecoder().decode(HighPerformanceAllowance.self, from: Data("{}".utf8))
        #expect(nothing == HighPerformanceAllowance())
    }
}
