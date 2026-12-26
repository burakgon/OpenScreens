import Foundation
import OpenScreensCore
import Testing

/// When the App Store is asked to ask for a rating.
@Suite struct RatingPromptTests {
    private typealias Rule = RatingPrompt.Rule
    private let day: TimeInterval = 24 * 60 * 60
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }

    @Test func itTakesUseOnSeveralDaysAndNotManySessionsOnOne() {
        var prompt = RatingPrompt()
        for minute in 0..<20 {
            let counts = prompt.sessionUsed(
                connectedFor: 600, at: start + Double(minute) * 60, calendar: calendar)
            #expect(counts)
        }
        #expect(prompt.usefulDays == 1)
        #expect(!prompt.isDue(at: start))

        for index in 1..<Rule.usefulDays {
            #expect(!prompt.isDue(at: start + Double(index) * day))
            prompt.sessionUsed(connectedFor: 600, at: start + Double(index) * day, calendar: calendar)
        }
        #expect(prompt.isDue(at: start + Double(Rule.usefulDays) * day))
    }

    @Test func aLookIsNoUse() {
        var prompt = RatingPrompt()
        let look = prompt.sessionUsed(
            connectedFor: Rule.usefulSessionLength - 1, at: start, calendar: calendar)
        #expect(!look)
        #expect(prompt.usefulDays == 0)
        let use = prompt.sessionUsed(connectedFor: Rule.usefulSessionLength, at: start, calendar: calendar)
        #expect(use)
        #expect(prompt.usefulDays == 1)
    }

    @Test func afterItWasAskedItStaysQuietForAGoodWhile() {
        var prompt = RatingPrompt()
        func useDaily(from first: Date) {
            for index in 0..<Rule.usefulDays {
                prompt.sessionUsed(connectedFor: 600, at: first + Double(index) * day, calendar: calendar)
            }
        }
        useDaily(from: start)
        prompt.wasAsked(at: start)
        #expect(!prompt.isDue(at: start + 1000 * day))
        useDaily(from: start + 10 * day)
        #expect(!prompt.isDue(at: start + 119 * day))
        #expect(prompt.isDue(at: start + 120 * day))
    }

    @Test func itOutlastsTheAppBeingClosed() throws {
        var prompt = RatingPrompt()
        prompt.sessionUsed(connectedFor: 600, at: start, calendar: calendar)
        prompt.wasAsked(at: start)
        prompt.sessionUsed(connectedFor: 600, at: start + day, calendar: calendar)
        let saved = try JSONEncoder().encode(prompt)
        #expect(try JSONDecoder().decode(RatingPrompt.self, from: saved) == prompt)
        #expect(try JSONDecoder().decode(RatingPrompt.self, from: Data("{}".utf8)) == RatingPrompt())
    }
}
