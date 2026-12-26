import Foundation
import Observation
import OpenScreensCore

/// The app's asking for a star: where the question stands and whether it is
/// on show. That is the Mac's to ask. On iPhone and iPad the app does not:
/// what it may ask there is that the App Store asks for a rating.
///
/// ``SupportPrompt`` and ``RatingPrompt`` hold the rules. This keeps what
/// they decide in the settings, follows the links, and leaves tests and
/// demonstrations out of it. Nothing here is sent anywhere: whether a star
/// was given is not known to the app, only that its link was followed, and
/// of a rating it does not hear at all.
@Observable
public final class SupportModel {
    @ObservationIgnored private let settings: AppSettings
    /// A test or a demonstration, where nothing is counted and nothing asked.
    /// A test of the question itself turns this off.
    @ObservationIgnored var isQuiet: Bool
    /// Whether the asking is the App Store's, as on iPhone and iPad.
    @ObservationIgnored let isTheAppStores: Bool

    /// Thanks are on show: the link was followed from the question, and
    /// what is left to say is who to follow.
    public private(set) var isThanking = false
    /// The app has asked in another place since it was opened, which is
    /// enough for one run of it.
    var hasAskedThisRun = false

    #if os(iOS)
    static let isTheAppStoresHere = true
    #else
    static let isTheAppStoresHere = false
    #endif

    init(settings: AppSettings, isQuiet: Bool, isTheAppStores: Bool = SupportModel.isTheAppStoresHere) {
        self.settings = settings
        self.isQuiet = isQuiet
        self.isTheAppStores = isTheAppStores
        #if DEBUG && os(macOS)
        // Lets a scripted launch show the question, or its thanks, for a
        // picture of it and to try its buttons. The question is made due in
        // the settings, so that what is tried is what people get.
        switch ProcessInfo.processInfo.environment["OPENSCREENS_SUPPORT"] {
        case "ask":
            self.isQuiet = false
            var prompt = SupportPrompt()
            let wait = SupportPrompt.Rule.timeBeforeAsking
            let sessions = SupportPrompt.Rule.sessionsBeforeAsking
            for index in 0..<sessions {
                prompt.sessionUsed(
                    connectedFor: SupportPrompt.Rule.usefulSessionLength,
                    at: .now - Double(sessions - index) * wait)
            }
            settings.supportPrompt = prompt
        case "thanks":
            self.isQuiet = false
            isThanking = true
        case "count":
            // Counts the sessions of a scripted launch as it would anyone's.
            self.isQuiet = false
        default:
            break
        }
        #endif
    }

    /// What the library shows of the question, if anything.
    public enum Showing: Equatable, Sendable {
        case question
        case thanks
    }

    public var showing: Showing? {
        guard !isQuiet, !isTheAppStores, !hasAskedThisRun else { return nil }
        if isThanking { return .thanks }
        return settings.supportPrompt.isAsking ? .question : nil
    }

    /// Whether the link to the project's page has been followed from the
    /// app before. Where it has, the app points to it without asking.
    public var hasFollowedStarLink: Bool {
        settings.supportPrompt.starLinkFollowed != nil
    }

    /// A session was closed by its user while it was connected, or the app
    /// was left with it open.
    ///
    /// - Returns: Whether it was counted, which a session is once.
    @discardableResult
    func sessionUsed(connectedFor duration: TimeInterval) -> Bool {
        guard !isQuiet else { return false }
        return isTheAppStores
            ? settings.ratingPrompt.sessionUsed(connectedFor: duration)
            : settings.supportPrompt.sessionUsed(connectedFor: duration)
    }

    /// Whether to have the App Store ask for a rating now, with the person
    /// back among their computers after a session. Not on a day on which they
    /// were asked to buy something: one question is enough.
    func asksForRating(at now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard !isQuiet, isTheAppStores, settings.ratingPrompt.isDue(at: now) else { return false }
        if let lastAsked = settings.proPrompt.lastAsked, calendar.isDate(lastAsked, inSameDayAs: now) { return false }
        return settings.highPerformanceAllowance.isToSayUsedUp(at: now, calendar: calendar)
    }

    /// The App Store was asked to.
    func askedForRating(at now: Date = .now) {
        settings.ratingPrompt.wasAsked(at: now)
    }

    /// The link to the project's page was followed.
    ///
    /// - Parameter fromQuestion: From the question in the library, which
    ///   then says thanks in the same place.
    public func followedStarLink(fromQuestion: Bool = false) {
        guard !isQuiet, !isTheAppStores else { return }
        if fromQuestion { isThanking = true }
        settings.supportPrompt.followStarLink()
    }

    /// The answer to the question was "not now".
    public func notNow() {
        guard !isQuiet, !isTheAppStores else { return }
        settings.supportPrompt.decline()
    }

    /// The thanks have been read.
    public func done() {
        isThanking = false
    }
}
