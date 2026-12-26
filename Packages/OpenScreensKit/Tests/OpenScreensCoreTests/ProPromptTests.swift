import Foundation
import OpenScreensCore
import Testing

/// When the page that sells OpenScreens Pro opens by itself.
@Suite struct ProPromptTests {
    private typealias Rule = ProPrompt.Rule
    private let day: TimeInterval = 24 * 60 * 60
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func itOpensOnceMoreAWeekLaterAndThenNeverAgain() {
        var prompt = ProPrompt()
        #expect(prompt.isDue(at: start))
        prompt.wasSeen(at: start)
        #expect(!prompt.isDue(at: start))
        #expect(!prompt.isDue(at: start + 7 * day - 1))
        #expect(prompt.isDue(at: start + 7 * day))

        prompt.wasSeen(at: start + 7 * day)
        #expect(!prompt.isDue(at: start + 1000 * day))
    }

    /// Whoever went to look for themselves is not shown it again an hour
    /// later, and whoever did so twice never is.
    @Test func whoeverHasBeenToThePageHasSeenIt() {
        var prompt = ProPrompt()
        for look in 0..<3 { prompt.wasSeen(at: start + Double(look) * 60) }
        #expect(!prompt.isDue(at: start + 100 * day))
        #expect(prompt.timesSeen == Rule.times)
    }

    /// Whoever puts the notice away each time the day's is used up has said
    /// no each time, and no page asks them once more.
    @Test func aNoCountsForAWeek() {
        var prompt = ProPrompt()
        prompt.wasDeclined(at: start)
        #expect(!prompt.isDue(at: start + 60 * 60))
        prompt.wasDeclined(at: start + 6 * day)
        #expect(!prompt.isDue(at: start + 12 * day))
        // They have not seen the page yet.
        #expect(prompt.timesSeen == 0)
        #expect(prompt.isDue(at: start + 13 * day))
    }

    @Test func itOutlastsTheAppBeingClosed() throws {
        var prompt = ProPrompt()
        prompt.wasSeen(at: start)
        let saved = try JSONEncoder().encode(prompt)
        #expect(try JSONDecoder().decode(ProPrompt.self, from: saved) == prompt)
        #expect(try JSONDecoder().decode(ProPrompt.self, from: Data("{}".utf8)) == ProPrompt())
    }
}
