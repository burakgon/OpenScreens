import Foundation
import OpenScreensCore

/// A purchase that was made, as the books have it.
nonisolated struct PurchaseRecord: Equatable, Sendable {
    /// The purchase as the App Store signed it: what was bought, when, in
    /// which country's store and for how much. It has numbers of the App
    /// Store's for the purchase and for the person's having the app, and a
    /// value the App Store checks the device with, and no name, no e-mail
    /// address and no Apple Account.
    var signedTransaction: String
    /// The App Store's number for the purchase.
    var originalTransactionID: String
    var productID: String
    var price: Decimal?
    var currency: String?
}

/// Where purchases are written down for the people who make the app.
nonisolated protocol PurchaseBooks: Sendable {
    /// Writes a purchase down, unless it has been already. Never fails the
    /// person: what cannot be written now is written at a later launch.
    func record(_ purchase: PurchaseRecord) async
}

/// RevenueCat, which keeps the books of purchases.
///
/// It hears of a purchase that was made and of nothing else: not of the
/// app being opened, not of the page that sells Pro and not of anybody who
/// buys nothing. What it is sent is the App Store's own signed record of the
/// purchase, under the purchase's own number, once from each device that
/// finds the purchase and again after the app is installed anew there.
/// PRIVACY.md says the same to everybody.
nonisolated final class RevenueCatBooks: PurchaseBooks {
    /// The key a build is made with, in its Info.plist. A release for the
    /// App Store has one, and a build without one sells nothing.
    static let infoKey = "RevenueCatAPIKey"

    /// This build's key, if it was made with one that can be used here.
    static var keyOfThisBuild: String? {
        usableKey(Bundle.main.object(forInfoDictionaryKey: infoKey) as? String)
    }

    /// Only the key meant for the App Store's app, which may be known to
    /// anybody. Never one of the secret ones.
    static func usableKey(_ key: String?) -> String? {
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines),
              key.hasPrefix("appl_"), key.count > 10 else { return nil }
        return key
    }

    private let key: String
    private let session: URLSession
    private let endpoint: URL
    private let written: WrittenPurchases

    init(
        key: String,
        session: URLSession = URLSession(configuration: .ephemeral),
        endpoint: URL = URL(string: "https://api.revenuecat.com/v1/receipts")!,
        written: WrittenPurchases = WrittenPurchases()
    ) {
        self.key = key
        self.session = session
        self.endpoint = endpoint
        self.written = written
    }

    func record(_ purchase: PurchaseRecord) async {
        guard written.begin(purchase.originalTransactionID) else { return }
        let isWritten = await send(purchase)
        written.end(purchase.originalTransactionID, isWritten: isWritten)
    }

    /// - Returns: Whether RevenueCat has it.
    private func send(_ purchase: PurchaseRecord) async -> Bool {
        guard let request = try? request(for: purchase) else { return false }
        guard let (_, response) = try? await session.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return (200..<300).contains(status)
    }

    func request(for purchase: PurchaseRecord) throws -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("ios", forHTTPHeaderField: "X-Platform")
        request.httpBody = try JSONEncoder().encode(Body(purchase))
        return request
    }

    private nonisolated struct Body: Encodable {
        /// The purchase's own number, so that the same purchase on another
        /// of the person's devices is the same customer and not another.
        var app_user_id: String
        var fetch_token: String
        var product_id: String
        var price: Decimal?
        var currency: String?

        init(_ purchase: PurchaseRecord) {
            app_user_id = "app-store-\(purchase.originalTransactionID)"
            fetch_token = purchase.signedTransaction
            product_id = purchase.productID
            price = purchase.price
            currency = purchase.currency
        }
    }
}

/// Which purchases the books have already, kept on this device so that each
/// is written down once.
nonisolated final class WrittenPurchases: @unchecked Sendable {
    private static let key = "purchasesInTheBooks"
    private let defaults: UserDefaults
    private let lock = NSLock()
    private var underway: Set<String> = []

    init(defaults: UserDefaults = StorageLocation.defaults) {
        self.defaults = defaults
    }

    /// - Returns: Whether the purchase is still to be written down, and
    ///   nobody is doing so.
    func begin(_ purchase: String) -> Bool {
        lock.withLock {
            guard !underway.contains(purchase),
                  !(defaults.stringArray(forKey: Self.key) ?? []).contains(purchase) else { return false }
            underway.insert(purchase)
            return true
        }
    }

    func end(_ purchase: String, isWritten: Bool) {
        lock.withLock {
            underway.remove(purchase)
            guard isWritten else { return }
            defaults.set((defaults.stringArray(forKey: Self.key) ?? []) + [purchase], forKey: Self.key)
        }
    }
}
