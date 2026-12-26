import Foundation
import OpenScreensCore
#if os(iOS)
import StoreKit
import SwiftUI
#endif

/// Where OpenScreens Pro is sold, as far as ``ProModel`` has to know it: the
/// App Store, or a stand-in in tests.
protocol ProStore: AnyObject {
    /// Whether the person has Pro. Answered from what the device knows, with
    /// or without a network, and without asking the person anything.
    ///
    /// - Returns: Nil when the store has nothing to say either way. What it
    ///   said last then stands: somebody who has paid is not locked out by a
    ///   store that has lost track for a moment.
    func ownership() async -> ProOwnership?

    /// Says each time ``ownership()`` may have another answer for a reason that
    /// is not in this app's hands: bought on another device, approved by a
    /// parent, given back for a refund.
    func changes() -> AsyncStream<Void>

    /// What Pro costs, written the way the person's store writes it.
    func price() async throws -> String

    /// Has the store ask the person whether to buy it.
    func buy(in window: ProStoreWindow) async throws -> ProPurchase

    /// Asks the store again what the person has bought, which may have them
    /// sign in. Whether Pro was among it is ``ownership()``'s to say.
    ///
    /// - Throws: `CancellationError` when the person would rather not.
    func restore() async throws
}

/// What a store has on record of the person and Pro.
enum ProOwnership: Equatable, Sendable {
    case none
    case bought
    /// Bought where nobody pays: in a beta from TestFlight, or in a test. It
    /// is good there and nowhere else, so it is not kept for later. The app
    /// from the App Store may be installed over the beta, finds what the beta
    /// kept, and its App Store knows nothing of the purchase.
    case boughtInTesting
}

/// How an attempt to buy ended, when nothing went wrong.
enum ProPurchase: Equatable, Sendable {
    case bought
    /// Someone else has to agree first, as with Ask to Buy.
    case waitingForApproval
    /// The person changed their mind.
    case cancelled
}

/// What a store has not said, in the app's own words. The system's are about
/// requests and responses.
enum ProStoreError: LocalizedError {
    case notReached
    case notOffered

    var errorDescription: String? {
        switch self {
        case .notReached:
            String(localized: "The App Store cannot be reached right now.")
        case .notOffered:
            String(localized: "The App Store did not say what OpenScreens Pro costs here. Try again in a moment.")
        }
    }
}

/// The window a purchase is confirmed in. An iPad can show the app in two
/// at once, and the App Store's sheet belongs in the one that was touched.
struct ProStoreWindow {
    #if os(iOS)
    /// StoreKit's own way of buying from a view, which knows its window.
    /// Nil in tests.
    var purchase: PurchaseAction?
    #endif
}

/// Where this build sells OpenScreens Pro, if it does.
enum ProStores {
    /// Whether it does.
    static var sellsPro: Bool { forThisBuild() != nil }

    static func forThisBuild() -> (any ProStore)? {
        #if DEBUG
        if let standIn = StandInProStore.requested { return standIn }
        #if os(iOS)
        // StoreKit itself, for tests that give it its prices and purchases.
        // Nothing of theirs belongs in the real books.
        if ProcessInfo.processInfo.environment["OPENSCREENS_PRO"] == "appstore" {
            return AppStoreProStore(books: BooksThatNeverAnswer())
        }
        #endif
        #endif
        #if os(iOS)
        // A run with a data folder of its own is a test or a trial, and has
        // no business in the App Store.
        return StorageLocation.isIsolated ? nil : AppStoreProStore.forThisBuild()
        #else
        return nil
        #endif
    }

    #if DEBUG
    /// A launch that names a store for tests begins with nothing on record
    /// of a purchase. The settings outlive a launch, whatever folder it is
    /// given for the rest, and what another one bought is not this one's.
    static func forgetOtherLaunches(in settings: AppSettings) {
        guard ProcessInfo.processInfo.environment["OPENSCREENS_PRO"] != nil else { return }
        settings.hadProWhenLastAsked = false
        settings.askedForProApproval = nil
    }
    #endif
}

#if DEBUG
/// Books behind a network that lets nothing through.
nonisolated struct BooksThatNeverAnswer: PurchaseBooks {
    func record(_ purchase: PurchaseRecord) async {
        try? await Task.sleep(for: .seconds(3600))
    }
}

/// A store that sells nothing for real, for scripted launches: the page that
/// sells Pro, its buttons and what comes of them, without the App Store.
///
///     OPENSCREENS_PRO=free       not bought, and buying it works
///     OPENSCREENS_PRO=pro        bought
///     OPENSCREENS_PRO=declining  the person thinks better of it when asked
///     OPENSCREENS_PRO=waiting    buying it needs somebody else's approval
///     OPENSCREENS_PRO=failing    buying it goes wrong
///     OPENSCREENS_PRO=offline    the store cannot be asked for the price
///     OPENSCREENS_PRO=lost       not bought here, and found by restoring
///     OPENSCREENS_PRO_LEFT=240   seconds of High Performance left today
///     OPENSCREENS_PRO_PRETENDS=1 a session set to High Performance counts as
///                                being in it, whatever the computer sends: no
///                                test server has it
///
/// With `OPENSCREENS_PRO=appstore` it is not this one but StoreKit's own,
/// which `StoreUITests` gives a price and purchases.
final class StandInProStore: ProStore {
    enum Behaviour: String {
        case free, pro, declining, waiting, failing, offline, lost
    }

    struct Failure: LocalizedError {
        // Never shown to anyone but whoever scripts the launch.
        var errorDescription: String? { "The stand-in store was told to fail." }
    }

    /// Leaves as much of today's High Performance as the launch asks for, to
    /// somebody who has not seen yet what Pro is.
    static func applyRequestedAllowance(to settings: AppSettings) {
        guard let left = ProcessInfo.processInfo.environment["OPENSCREENS_PRO_LEFT"].flatMap(TimeInterval.init)
        else { return }
        var allowance = HighPerformanceAllowance()
        allowance.use(max(HighPerformanceAllowance.Rule.perDay - left, 0))
        settings.highPerformanceAllowance = allowance
        settings.proPrompt = ProPrompt()
    }

    static let pretendsHighPerformance = ProcessInfo.processInfo.environment["OPENSCREENS_PRO_PRETENDS"] == "1"

    /// The one the launch asks for, if it asks for one.
    static var requested: StandInProStore? {
        ProcessInfo.processInfo.environment["OPENSCREENS_PRO"]
            .flatMap(Behaviour.init(rawValue:))
            .map(StandInProStore.init)
    }

    var behaviour: Behaviour
    var isOwned: Bool
    /// Whether what is bought here is as good as bought in TestFlight.
    var isForTesting = false
    var priceText = "$14.99"
    /// How long its sheet is up: a glance, for a picture of the page while
    /// it waits.
    var timeToBuy = Duration.milliseconds(300)
    private(set) var purchaseCount = 0
    private var listeners: [AsyncStream<Void>.Continuation] = []

    init(_ behaviour: Behaviour) {
        self.behaviour = behaviour
        isOwned = behaviour == .pro
    }

    /// The purchase came about, or went, without this app doing anything.
    func changeOwnership(to isOwned: Bool) {
        self.isOwned = isOwned
        for listener in listeners { listener.yield() }
    }

    func ownership() async -> ProOwnership? {
        isOwned ? (isForTesting ? .boughtInTesting : .bought) : ProOwnership.none
    }

    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        listeners.append(continuation)
        return stream
    }

    func price() async throws -> String {
        if behaviour == .offline { throw ProStoreError.notReached }
        return priceText
    }

    func buy(in window: ProStoreWindow) async throws -> ProPurchase {
        purchaseCount += 1
        try await Task.sleep(for: timeToBuy)
        switch behaviour {
        case .declining: return .cancelled
        case .waiting: return .waitingForApproval
        case .failing, .offline: throw Failure()
        case .free, .pro, .lost:
            isOwned = true
            return .bought
        }
    }

    func restore() async throws {
        try await Task.sleep(for: .milliseconds(300))
        if behaviour == .lost { isOwned = true }
    }
}
#endif
