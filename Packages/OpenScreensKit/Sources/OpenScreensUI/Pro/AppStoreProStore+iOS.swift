#if os(iOS)
import OpenScreensCore
import StoreKit
import SwiftUI

/// The App Store, where OpenScreens Pro is bought once and kept, on every
/// device of the person who bought it.
///
/// What counts is what the App Store has on this device, which works with
/// and without a network. Nobody else is asked, and somebody who buys
/// nothing is not known to anybody by this app's doing: the App Store knows
/// who buys what, and only a purchase that was made is written down with
/// RevenueCat, where the people who make the app keep their books.
final class AppStoreProStore: ProStore {
    /// The one thing this app sells: OpenScreens Pro, for good. App Store
    /// Connect and RevenueCat both know it by this name.
    nonisolated static let productID = "com.burakgon.openscreens.pro.lifetime"

    /// Where purchases are written down, if anywhere.
    private let books: (any PurchaseBooks)?
    private var product: Product?
    /// The purchase made in this run, until the App Store's own list has it.
    private var justBought: StoreKit.Transaction?

    init(books: (any PurchaseBooks)?) {
        self.books = books
    }

    /// A build sells Pro when it was made with the key to the books, which
    /// is what a release for the App Store is made with. Any other build,
    /// such as one from the source, has everything and no store.
    static func forThisBuild() -> (any ProStore)? {
        guard let key = RevenueCatBooks.keyOfThisBuild else { return nil }
        return AppStoreProStore(books: RevenueCatBooks(key: key))
    }

    // MARK: - Having it

    func ownership() async -> ProOwnership? {
        for await result in StoreKit.Transaction.currentEntitlements(for: Self.productID) {
            let transaction = result.unsafePayloadValue
            if transaction.revocationDate == nil {
                writeDown(result)
                return Self.ownership(by: transaction)
            }
        }
        // The list of what the person has comes up empty now and then for
        // somebody who has bought it, so the purchase itself is looked at
        // before anything is taken away.
        if let latest = await StoreKit.Transaction.latest(for: Self.productID) {
            let transaction = latest.unsafePayloadValue
            if transaction.revocationDate == nil {
                writeDown(latest)
                return Self.ownership(by: transaction)
            }
            // Given back, or no longer shared with the family. Whoever has
            // bought it again since is not asked to wait until this says so.
            guard let justBought, justBought.id != transaction.id else { return ProOwnership.none }
        }
        return justBought.map(Self.ownership(by:))
    }

    private static func ownership(by transaction: StoreKit.Transaction) -> ProOwnership {
        transaction.environment == .production ? .bought : .boughtInTesting
    }

    func changes() -> AsyncStream<Void> {
        AsyncStream { continuation in
            // From the start: a purchase that somebody else has to agree
            // to, one made on another device, and one given back all come
            // this way, and the App Store sends what it could not deliver
            // before as well.
            let task = Task { [weak self] in
                for await result in StoreKit.Transaction.updates {
                    guard let self else { break }
                    if await self.settle(result) { continuation.yield() }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Takes in a purchase that came by itself.
    ///
    /// - Returns: Whether it was about Pro.
    private func settle(_ result: VerificationResult<StoreKit.Transaction>) async -> Bool {
        let transaction = result.unsafePayloadValue
        guard transaction.productID == Self.productID else { return false }
        if transaction.revocationDate == nil {
            justBought = transaction
            writeDown(result)
        } else if justBought?.originalID == transaction.originalID {
            justBought = nil
        }
        // Told that it is taken care of, or it comes again at every launch.
        await transaction.finish()
        return true
    }

    // MARK: - Buying it

    func price() async throws -> String {
        // Asked each time: the price may have changed, or the person may be
        // in another country's App Store by now.
        try await askForProduct().displayPrice
    }

    private func askForProduct() async throws -> Product {
        let found: [Product]
        do {
            found = try await Product.products(for: [Self.productID])
        } catch {
            throw ProStoreError.notReached
        }
        guard let product = found.first else { throw ProStoreError.notOffered }
        self.product = product
        return product
    }

    func buy(in window: ProStoreWindow) async throws -> ProPurchase {
        let product: Product
        if let known = self.product {
            product = known
        } else {
            product = try await askForProduct()
        }
        let result: Product.PurchaseResult
        do {
            if let purchase = window.purchase {
                result = try await purchase(product)
            } else {
                result = try await product.purchase()
            }
        } catch StoreKitError.userCancelled {
            return .cancelled
        }
        switch result {
        case .success(let verification):
            // Paid for, and so had, even if this device could not check the
            // App Store's signature.
            let transaction = verification.unsafePayloadValue
            justBought = transaction
            await transaction.finish()
            writeDown(verification, price: product.price, currency: product.priceFormatStyle.currencyCode)
            return .bought
        case .pending:
            return .waitingForApproval
        case .userCancelled:
            return .cancelled
        @unknown default:
            return .cancelled
        }
    }

    func restore() async throws {
        do {
            // Shows the App Store's sign-in where it is needed.
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            throw CancellationError()
        }
    }

    // MARK: - The books

    /// Writes a purchase down, once, and only one the person paid for.
    ///
    /// Nobody waits for it. A network that keeps the books out, as one that
    /// blocks trackers may, is not to keep a person from what they have paid
    /// for. What cannot be written now is written at a later launch.
    private func writeDown(
        _ result: VerificationResult<StoreKit.Transaction>, price: Decimal? = nil, currency: String? = nil
    ) {
        guard let books, case .verified(let transaction) = result,
              transaction.ownershipType == .purchased, transaction.revocationDate == nil else { return }
        let purchase = PurchaseRecord(
            signedTransaction: result.jwsRepresentation,
            originalTransactionID: String(transaction.originalID),
            productID: transaction.productID,
            price: price ?? transaction.price,
            currency: currency ?? transaction.currency?.identifier)
        Task { await books.record(purchase) }
    }
}
#endif
