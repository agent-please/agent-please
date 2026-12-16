import StoreKitTest
import XCTest

@MainActor
final class BillingStoreKitUITests: XCTestCase {
    func testLocalStoreKitPurchaseUpdatesBillingUI() async throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("StoreKit UI tests run on the simulator")
        #else
        let session = try SKTestSession(
            configurationFileNamed: "AgentPlease"
        )
        session.disableDialogs = true
        session.clearTransactions()

        let app = XCUIApplication()
        app.launchEnvironment["AGENT_PLEASE_BILLING_TEST"] = "1"
        app.launch()

        let openBilling = app.buttons["Open billing UI"]
        XCTAssertTrue(
            openBilling.waitForExistence(timeout: 10),
            "The billing test page did not load"
        )
        openBilling.tap()

        let product = app.buttons["100 credits for $0.99"]
        XCTAssertTrue(
            product.waitForExistence(timeout: 10),
            "The local StoreKit products did not load"
        )
        product.tap()

        let updatedBalance = app.staticTexts["200"]
        XCTAssertTrue(
            updatedBalance.waitForExistence(timeout: 10),
            "The local StoreKit purchase did not update the wallet"
        )
        XCTAssertTrue(
            app.staticTexts["credits available"].exists,
            "The wallet label was not rendered"
        )
        #endif
    }
}