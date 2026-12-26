import StoreKit
import StoreKitTest
import XCTest

/// Buying OpenScreens Pro through StoreKit itself, with the App Store Xcode
/// has for tests: prices from a file and purchases without money.
///
/// ``ProUITests`` goes through what the page makes of a store's answers.
/// This is about the answers. The purchases are written down in books that
/// never answer, as a network that blocks them would have it, and nobody may
/// notice.
@MainActor
final class StoreUITests: XCTestCase {
    private nonisolated static let product = "com.burakgon.openscreens.pro.lifetime"
    private var app: XCUIApplication!
    private var store: SKTestSession!

    override func setUp() async throws {
        continueAfterFailure = false
        store = try SKTestSession(configurationFileNamed: "OpenScreensPro")
        store.resetToDefaultState()
        store.disableDialogs = true
        app = XCUIApplication()
        // Of a run that was stopped halfway.
        try await giveBackWhatWasBought()
    }

    override func tearDown() async throws {
        try await store.setSimulatedError(nil, forAPI: .loadProducts)
        try await store.setSimulatedError(nil, forAPI: .purchase)
        try await giveBackWhatWasBought()
        app.terminate()
        store.clearTransactions()
    }

    /// Given back and not only cleared: what the device has on record of a
    /// purchase outlives the store that forgets it, and the next test would
    /// begin with Pro.
    private func giveBackWhatWasBought() async throws {
        let bought = store.allTransactions().filter { !$0.pendingAskToBuyConfirmation }
        guard !bought.isEmpty else { return }
        for purchase in bought { try? store.refundTransaction(identifier: purchase.identifier) }
        try await Task.sleep(for: .seconds(1))
    }

    /// Opens the app with nothing on record from before, so that whatever it
    /// knows of a purchase it has from the App Store.
    private func launchAnew() {
        app.terminate()
        let data = FileManager.default.temporaryDirectory
            .appending(path: "OpenScreensUITests-\(UUID().uuidString)")
        app.launchEnvironment["OPENSCREENS_DATA_DIR"] = data.path
        app.launchEnvironment["OPENSCREENS_SAMPLE_DATA"] = "1"
        app.launchEnvironment["OPENSCREENS_PRO"] = "appstore"
        app.launch()
    }

    private func openProPage() {
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 20), "no way to Settings")
        settings.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "OpenScreens Pro")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Settings does not lead to Pro")
        row.tap()
        XCTAssertTrue(app.navigationBars["OpenScreens Pro"].waitForExistence(timeout: 5))
    }

    private func element(containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private var buyButton: XCUIElement { app.buttons["Buy Once for $14.99"] }
    private var thanks: XCUIElement { element(containing: "You have OpenScreens Pro") }

    func testAPurchaseIsHadAtOnceAndFromThenOn() throws {
        launchAnew()
        openProPage()
        XCTAssertTrue(buyButton.waitForExistence(timeout: 10), "the App Store's price is not shown")
        buyButton.tap()
        XCTAssertTrue(thanks.waitForExistence(timeout: 10), "paid for, and not had")
        XCTAssertEqual(store.allTransactions().map(\.productIdentifier), [Self.product])

        // Deleted and installed again, or on another of the person's
        // devices: nobody has to ask for it back.
        launchAnew()
        openProPage()
        XCTAssertTrue(thanks.waitForExistence(timeout: 10), "a purchase made before is not found")
        XCTAssertFalse(buyButton.exists, "it can be bought twice")
    }

    func testAPurchaseAParentApprovesComesByItself() throws {
        store.askToBuyEnabled = true
        launchAnew()
        openProPage()
        XCTAssertTrue(buyButton.waitForExistence(timeout: 10))
        buyButton.tap()
        XCTAssertTrue(element(containing: "Waiting for approval").waitForExistence(timeout: 10))
        XCTAssertFalse(thanks.exists, "had before it was approved")

        try store.approveAskToBuyTransaction(identifier: try purchaseThatWaits())
        XCTAssertTrue(thanks.waitForExistence(timeout: 15), "approved, and not had")
    }

    /// Nobody tells the app that a purchase was turned down. As far as it
    /// knows it waits on, so while it waits it can be asked for again.
    ///
    /// None is turned down here: the store that Xcode has for tests then
    /// hands the app a signed purchase, which the App Store does not.
    func testAPurchaseThatWaitsCanBeAskedForAgain() throws {
        store.askToBuyEnabled = true
        launchAnew()
        openProPage()
        XCTAssertTrue(buyButton.waitForExistence(timeout: 10))
        buyButton.tap()
        XCTAssertTrue(element(containing: "Waiting for approval").waitForExistence(timeout: 10))
        _ = try purchaseThatWaits()

        XCTAssertTrue(buyButton.isEnabled, "it cannot be asked for again")
        buyButton.tap()
        XCTAssertTrue(element(containing: "Waiting for approval").waitForExistence(timeout: 10))
        try store.approveAskToBuyTransaction(identifier: try purchaseThatWaits())
        XCTAssertTrue(thanks.waitForExistence(timeout: 15), "approved, and not had")
    }

    /// The purchase a parent is asked about, once the store has it.
    private func purchaseThatWaits() throws -> UInt {
        for _ in 0..<40 {
            if let found = store.allTransactions().first(where: \.pendingAskToBuyConfirmation) { return found.identifier }
            Thread.sleep(forTimeInterval: 0.25)
        }
        return try XCTUnwrap(nil, "nobody was asked")
    }

    func testWhatIsGivenBackIsNotHadAnyMore() async throws {
        try await store.buyProduct(identifier: Self.product)
        launchAnew()
        openProPage()
        XCTAssertTrue(thanks.waitForExistence(timeout: 10), "a purchase made elsewhere is not found")

        let bought = try XCTUnwrap(store.allTransactions().first)
        try store.refundTransaction(identifier: bought.identifier)
        XCTAssertTrue(buyButton.waitForExistence(timeout: 15), "given back, and still had")

        // And whoever has thought better of that has it again at once.
        buyButton.tap()
        XCTAssertTrue(thanks.waitForExistence(timeout: 10), "bought again, and not had")
    }

    func testChangingOnesMindSaysNothing() async throws {
        try await store.setSimulatedError(.generic(.userCancelled), forAPI: .purchase)
        launchAnew()
        openProPage()
        XCTAssertTrue(buyButton.waitForExistence(timeout: 10))
        buyButton.tap()
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(buyButton.isEnabled, "it cannot be tried again")
        XCTAssertFalse(thanks.exists)
    }

    func testAStoreThatCannotBeReachedCanBeAskedAgain() async throws {
        try await store.setSimulatedError(
            .generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .loadProducts)
        launchAnew()
        openProPage()
        let again = app.buttons["Try Again"]
        XCTAssertTrue(again.waitForExistence(timeout: 10), "nothing says that the price is not to be had")
        try await store.setSimulatedError(nil, forAPI: .loadProducts)
        again.tap()
        XCTAssertTrue(buyButton.waitForExistence(timeout: 10))
    }

    func testRestoringAsksTheAppStore() throws {
        launchAnew()
        openProPage()
        let restore = app.buttons["Restore Purchases"]
        XCTAssertTrue(restore.waitForExistence(timeout: 10))
        restore.tap()
        XCTAssertTrue(
            element(containing: "The App Store has no purchase of OpenScreens Pro").waitForExistence(timeout: 15))
    }
}
