import Foundation

/// When the iPhone and iPad app has the App Store ask for a rating.
///
/// The question is the App Store's own, in its own words, and it decides
/// whether to show it at all. What is decided here is when it may be asked:
/// after the app has been of use on several days, and then not again for a
/// good while. What is counted here is counted on this device and stays on
/// it.
public struct RatingPrompt: Codable, Equatable, Sendable {
    /// The numbers the rule goes by.
    public enum Rule {
        /// A session shorter than this was a look rather than a use.
        public static let usefulSessionLength: TimeInterval = 120
        /// The days on which there was a useful session, before it is asked.
        public static let usefulDays = 4
        /// How long it stays quiet after it was asked. The App Store asks
        /// three times in a year at most, whatever an app wants.
        public static let timeBeforeAgain: TimeInterval = 120 * 24 * 60 * 60
    }

    /// Days with a useful session since it was last asked.
    public private(set) var usefulDays = 0
    /// The last of them.
    public private(set) var lastUsefulDay: Date?
    /// When the App Store was last asked to ask.
    public private(set) var lastAsked: Date?

    public init() {}

    /// A session was used: the person closed it while it was connected, or
    /// left the app with it open.
    ///
    /// - Returns: Whether it was a use. A session is counted once.
    @discardableResult
    public mutating func sessionUsed(
        connectedFor duration: TimeInterval, at now: Date = .now, calendar: Calendar = .current
    ) -> Bool {
        guard duration >= Rule.usefulSessionLength else { return false }
        if let lastUsefulDay, calendar.isDate(lastUsefulDay, inSameDayAs: now) { return true }
        usefulDays += 1
        lastUsefulDay = now
        return true
    }

    /// Whether the App Store may be asked to ask now.
    public func isDue(at now: Date = .now) -> Bool {
        guard usefulDays >= Rule.usefulDays else { return false }
        guard let lastAsked else { return true }
        return now.timeIntervalSince(lastAsked) >= Rule.timeBeforeAgain
    }

    /// It was asked.
    public mutating func wasAsked(at now: Date = .now) {
        usefulDays = 0
        lastAsked = now
    }

    // What was saved by a version that knew less is read as far as it goes.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        usefulDays = try values.decodeIfPresent(Int.self, forKey: .usefulDays) ?? 0
        lastUsefulDay = try values.decodeIfPresent(Date.self, forKey: .lastUsefulDay)
        lastAsked = try values.decodeIfPresent(Date.self, forKey: .lastAsked)
    }
}
