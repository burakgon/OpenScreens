import Foundation
import Testing
@testable import OpenScreensUI

/// What RevenueCat is told, and when.
@Suite(.serialized)
struct PurchaseBooksTests {

    private static let purchase = PurchaseRecord(
        signedTransaction: "eyJ.signed.transaction", originalTransactionID: "2000000123456789",
        productID: "com.burakgon.openscreens.pro.lifetime", price: 14.99, currency: "USD")

    private func makeWritten() throws -> WrittenPurchases {
        let suite = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensTests-\(UUID().uuidString)").path
        return WrittenPurchases(defaults: try #require(UserDefaults(suiteName: suite)))
    }

    private func makeBooks(_ written: WrittenPurchases) -> RevenueCatBooks {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [BooksStandIn.self]
        return RevenueCatBooks(
            key: "appl_test", session: URLSession(configuration: configuration),
            endpoint: URL(string: "https://books.example/v1/receipts")!, written: written)
    }

    @Test func aPurchaseIsSentAsTheAppStoreSignedIt() async throws {
        BooksStandIn.reset(status: 200)
        await makeBooks(try makeWritten()).record(Self.purchase)

        let request = try #require(BooksStandIn.requests.first)
        #expect(request.url?.absoluteString == "https://books.example/v1/receipts")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer appl_test")
        #expect(request.value(forHTTPHeaderField: "X-Platform") == "ios")
        let body = try #require(try JSONSerialization.jsonObject(with: BooksStandIn.bodies[0]) as? [String: Any])
        #expect(body["fetch_token"] as? String == "eyJ.signed.transaction")
        #expect(body["app_user_id"] as? String == "app-store-2000000123456789")
        #expect(body["product_id"] as? String == "com.burakgon.openscreens.pro.lifetime")
        #expect(body["currency"] as? String == "USD")
        // Nothing about the device or the person.
        #expect(Set(body.keys) == ["app_user_id", "fetch_token", "product_id", "price", "currency"])
    }

    @Test func aPurchaseIsWrittenDownOnce() async throws {
        BooksStandIn.reset(status: 201)
        let written = try makeWritten()
        let books = makeBooks(written)
        await books.record(Self.purchase)
        await books.record(Self.purchase)
        // The next launch, with books of its own.
        await makeBooks(written).record(Self.purchase)
        #expect(BooksStandIn.requests.count == 1)
    }

    /// The network may be down, or RevenueCat may be. The next launch tries
    /// again, and the person is never told.
    @Test(arguments: [500, 429, 401])
    func whatCouldNotBeWrittenIsTriedAgain(_ status: Int) async throws {
        let written = try makeWritten()
        BooksStandIn.reset(status: status)
        await makeBooks(written).record(Self.purchase)
        BooksStandIn.reset(status: 200)
        await makeBooks(written).record(Self.purchase)
        #expect(BooksStandIn.requests.count == 1)
        await makeBooks(written).record(Self.purchase)
        #expect(BooksStandIn.requests.count == 1, "it was sent again although it was written")
    }

    @Test func aPurchaseThatIsBeingSentIsNotSentTwice() async throws {
        BooksStandIn.reset(status: 200, delay: 0.2)
        let books = makeBooks(try makeWritten())
        async let first: Void = books.record(Self.purchase)
        async let second: Void = books.record(Self.purchase)
        _ = await (first, second)
        #expect(BooksStandIn.requests.count == 1)
    }

    /// Only the key that may be known to anybody ends up in the app.
    @Test func onlyThePublicKeyIsUsed() {
        #expect(RevenueCatBooks.usableKey("appl_AbCdEfGh") == "appl_AbCdEfGh")
        #expect(RevenueCatBooks.usableKey(" appl_AbCdEfGh\n") == "appl_AbCdEfGh")
        for key in [nil, "", "sk_AbCdEfGh", "goog_AbCdEfGh", "$(REVENUECAT_API_KEY)", "appl_"] {
            #expect(RevenueCatBooks.usableKey(key) == nil)
        }
    }
}

/// Stands in for RevenueCat, and remembers what it was sent.
private nonisolated final class BooksStandIn: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var status = 200
    nonisolated(unsafe) private static var delay: TimeInterval = 0
    nonisolated(unsafe) private static var sent: [(URLRequest, Data)] = []

    static var requests: [URLRequest] { lock.withLock { sent.map(\.0) } }
    static var bodies: [Data] { lock.withLock { sent.map(\.1) } }

    static func reset(status: Int, delay: TimeInterval = 0) {
        lock.withLock {
            self.status = status
            self.delay = delay
            sent = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        let (status, delay) = Self.lock.withLock {
            Self.sent.append((request, body))
            return (Self.status, Self.delay)
        }
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
