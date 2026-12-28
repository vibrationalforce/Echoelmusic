#if DEBUG && ST133_SIM && targetEnvironment(simulator)
import Foundation
import StoreKit
@preconcurrency import StoreKitTest
import XCTest

final class ST133StoreKitTests: XCTestCase {
    @MainActor private func waitFor(_ value: Bool, _ store: StoreController) async throws {
        for _ in 0..<200 {
            if store.isOwned == value && PluginUnlock.recordedOwned() == value { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw ProbeError.timeout
    }
    private enum ProbeError: Error { case timeout, wrongEnvironment }

    // One session and one listener. Use only local StoreKit, including simulated sync errors.
    @MainActor func testExternalPurchaseColdReadAndRefund() async throws {
        XCTAssertFalse(PluginUnlock.isOnSale)
        let config = try XCTUnwrap(Bundle(for: ST133StoreKitTests.self)
            .url(forResource: "ST133", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: config)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: PluginUnlock.sharedGroup))
        defaults.removeObject(forKey: PluginUnlock.unlockedKey)
        defer {
            session.clearTransactions()
            session.resetToDefaultState()
            defaults.removeObject(forKey: PluginUnlock.unlockedKey)
        }

        let store = StoreController()
        defer { store.stopFixture() }
        // Wait for the launch pass to write a real false, not the nil default.
        for _ in 0..<200 {
            if defaults.object(forKey: PluginUnlock.unlockedKey) != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(defaults.object(forKey: PluginUnlock.unlockedKey) as? Bool, false)
        XCTAssertFalse(store.isOwned)
        let id = PluginUnlock.productID
        let purchase = try await session.buyProduct(identifier: id)
        guard purchase.environment == .xcode else { throw ProbeError.wrongEnvironment }
        XCTAssertEqual(purchase.productID, id)
        XCTAssertEqual(purchase.productType, .nonConsumable)
        try await waitFor(true, store)
        let viaPlugin = await PluginLicense.isUnlocked()
        XCTAssertTrue(viaPlugin)

        // Recover without the previous controller's in-memory state or the handoff bit.
        defaults.removeObject(forKey: PluginUnlock.unlockedKey)
        let fallback = await PluginLicense.isUnlocked()
        XCTAssertTrue(fallback)
        XCTAssertNil(defaults.object(forKey: PluginUnlock.unlockedKey),
                     "The plug-in must not recreate the app's record")
        let cold = StoreController(fixture: nil)
        await cold.scanFixture()
        XCTAssertTrue(cold.isOwned)
        XCTAssertEqual(defaults.object(forKey: PluginUnlock.unlockedKey) as? Bool, true)

        // Only exercise sync after verifying the transaction belongs to the Xcode store.
        try await session.setSimulatedError(.generic(.userCancelled), forAPI: .appStoreSync)
        await cold.restore()
        XCTAssertTrue(cold.isOwned && PluginUnlock.recordedOwned())
        XCTAssertFalse(cold.isBusy)
        XCTAssertNil(cold.message)
        try await session.setSimulatedError(
            .generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .appStoreSync)
        await cold.restore()
        XCTAssertTrue(cold.isOwned && PluginUnlock.recordedOwned())
        XCTAssertTrue(cold.message?.contains("device's purchase record") == true)
        try await session.setSimulatedError(nil, forAPI: .appStoreSync)
        await cold.restore()
        XCTAssertEqual(cold.message, PluginUnlock.name + " are restored.")
        XCTAssertTrue(cold.isOwned && PluginUnlock.recordedOwned())

        let matching = session.allTransactions().filter { $0.productIdentifier == id }
        XCTAssertEqual(matching.count, 1)
        let receipt = try XCTUnwrap(matching.first)
        try session.refundTransaction(identifier: receipt.identifier)
        try await waitFor(false, store)
        XCTAssertEqual(defaults.object(forKey: PluginUnlock.unlockedKey) as? Bool, false)
        guard case .verified(let revoked)? = await Transaction.latest(for: id) else {
            return XCTFail("No verified refund")
        }
        XCTAssertEqual(revoked.id, purchase.id)
        XCTAssertNotNil(revoked.revocationDate)
        await cold.scanFixture()
        XCTAssertFalse(cold.isOwned)
        XCTAssertNil(cold.message)
        await cold.restore()
        XCTAssertTrue(cold.message?.contains("No purchase") == true)
        XCTAssertFalse(cold.isOwned)
        let afterRefund = await PluginLicense.isUnlocked()
        XCTAssertFalse(afterRefund)
        XCTAssertFalse(PluginUnlock.recordedOwned())
    }
}
#endif
