import Foundation
import Observation
import OpenScreensCore

/// OpenScreens Pro: whether this build sells it, whether the person has it,
/// and buying it.
///
/// Only the app from the App Store sells anything. Every other build has all
/// of OpenScreens and no store, and then nothing here ever asks for anything
/// or says a word: that goes for the Mac app and for an app somebody builds
/// from the source.
@Observable
public final class ProModel {
    /// What each way to the page is called over a session: by what is there,
    /// and that it is Pro's, so that nobody takes it for something they have.
    static let wayThere = String(localized: "No Limit with Pro…")

    public enum Standing: Equatable, Sendable {
        /// This build sells nothing, and nothing in it is held back.
        case everythingIncluded
        /// The app from the App Store, without Pro.
        case free
        case pro
    }

    /// What there is to buy, as the page that sells it shows it.
    public enum Offer: Equatable, Sendable {
        case loading
        case available(price: String)
        /// The store did not say, and why.
        case unavailable(String)
    }

    public private(set) var offer = Offer.loading
    /// Whether the store is at work on something the person asked for.
    public private(set) var isBusy = false
    /// Whether somebody else still has to agree to the purchase. Kept, for
    /// they may take longer than the app stays open. A request nobody answers
    /// is gone after a day, as the App Store has it.
    public private(set) var isWaitingForApproval: Bool {
        get {
            guard let asked = settings.askedForProApproval else { return false }
            return abs(asked.timeIntervalSinceNow) < 24 * 60 * 60
        }
        set {
            guard newValue || settings.askedForProApproval != nil else { return }
            settings.askedForProApproval = newValue ? .now : nil
        }
    }
    /// What to tell the person about what they last asked for, when it did
    /// not end the way they meant it to.
    public var message: String?

    private var isOwned: Bool
    @ObservationIgnored private let store: (any ProStore)?
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var changesTask: Task<Void, Never>?

    /// - Parameter store: Nil in a build that sells nothing.
    init(settings: AppSettings, store: (any ProStore)?) {
        self.settings = settings
        self.store = store
        // The store takes a moment to answer, and a session may be opened
        // before it has. Until then what it said last time goes.
        isOwned = store != nil && settings.hadProWhenLastAsked
        guard let store else { return }
        // Listened to before the first question, which may take its time.
        let changes = store.changes()
        changesTask = Task { [weak self] in
            await self?.refresh()
            for await _ in changes {
                guard let self else { return }
                await self.refresh()
            }
        }
    }

    isolated deinit {
        changesTask?.cancel()
    }

    public var standing: Standing {
        guard store != nil else { return .everythingIncluded }
        return isOwned ? .pro : .free
    }

    /// Whether this build sells anything, bought by now or not.
    public var isForSale: Bool { store != nil }

    /// Asks the store whether the person has Pro. Costs little, and is done
    /// whenever the answer is about to matter.
    public func refresh() async {
        guard let store, let ownership = await store.ownership() else { return }
        let hasPro = ownership != .none
        if isOwned != hasPro { isOwned = hasPro }
        let isKept = ownership == .bought
        if settings.hadProWhenLastAsked != isKept { settings.hadProWhenLastAsked = isKept }
        if hasPro { isWaitingForApproval = false }
    }

    // MARK: - The page

    /// What Pro costs, once the store has said.
    var price: String? {
        if case .available(let price) = offer { price } else { nil }
    }

    /// Finds out what Pro costs ahead of the page, for one that opens by
    /// itself or on the way from a session, where nobody is to look at a page
    /// that is still waiting for the store.
    func prepareOffer() async {
        guard standing == .free, price == nil else { return }
        await loadOffer()
    }

    /// Whether the page may open by itself, as far as Pro has a say in it:
    /// see ``ProPrompt``. Not without a price. A page that nobody asked for
    /// and that says it knows none is worse than no page.
    func mayOpenByItself(at now: Date = .now) -> Bool {
        standing == .free && price != nil && !isBusy && !isWaitingForApproval
            && settings.proPrompt.isDue(at: now)
    }

    /// The page is on screen, however it came to be.
    func pageWasSeen(at now: Date = .now) {
        guard standing == .free else { return }
        settings.proPrompt.wasSeen(at: now)
    }

    /// The person was offered Pro over a session, and put that away.
    func offerWasDeclined(at now: Date = .now) {
        guard standing == .free else { return }
        settings.proPrompt.wasDeclined(at: now)
    }

    /// Finds out what Pro costs, for the page that sells it.
    public func loadOffer() async {
        guard let store else { return }
        // A price that is known stays on show while it is asked for again.
        if case .available = offer {} else { offer = .loading }
        do {
            offer = .available(price: try await store.price())
        } catch {
            if case .available = offer { return }
            offer = .unavailable(error.localizedDescription)
        }
    }

    /// Whoever opens the page anew has not asked for anything yet.
    public func forgetMessage() {
        guard !isBusy else { return }
        message = nil
    }

    /// - Parameter window: Where the store asks for confirmation.
    func buy(in window: ProStoreWindow) async {
        guard let store, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        message = nil
        do {
            let purchase = try await store.buy(in: window)
            // Before anything else is asked: it is paid for.
            if purchase == .bought { isOwned = true }
            await refresh()
            // What was called off changes nothing about an earlier try that
            // somebody still has to agree to.
            if purchase == .waitingForApproval { isWaitingForApproval = true }
            if isOwned { isWaitingForApproval = false }
        } catch {
            // What has gone wrong may have gone wrong after the purchase
            // was made. The person has then paid, and that is what counts.
            await refresh()
            if !isOwned { message = error.localizedDescription }
        }
    }

    /// Finds a purchase made before: on another device, or on this one
    /// before the app was deleted.
    public func restore() async {
        guard let store, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        message = nil
        do {
            try await store.restore()
            await refresh()
            if !isOwned {
                message = String(localized: "The App Store has no purchase of OpenScreens Pro for this Apple Account.")
            }
        } catch is CancellationError {
            // The person did not want to sign in after all.
        } catch {
            await refresh()
            if !isOwned { message = error.localizedDescription }
        }
    }
}
