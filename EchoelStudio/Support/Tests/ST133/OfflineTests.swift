#if DEBUG && ST133_OFFLINE && ST133_SIM && (targetEnvironment(simulator) || os(Linux))
import Foundation
import XCTest

// This bundle alone shadows the three StoreKit entry points at compile time.
// StoreController and PluginUnlock are the very same files the app compiles.
enum Proof: Sendable {
    case verified(Transaction)
    case unverified(Transaction)
}
enum Outcome: Sendable {
    case success(Proof), pending, userCancelled
}
enum StoreKitError: Error { case userCancelled, offline }

@MainActor
private final class Fixture {
    static var current = Fixture()
    let feed = AsyncStream<Proof>.makeStream()
    var entries: [Proof] = []
    var outcome = Outcome.userCancelled
    var syncError: StoreKitError?
    var purchaseError: StoreKitError?
    var nextScan: AsyncStream<Proof>?
    var scans = 0
    var requests = 0
    var purchases = 0
    var finishes = 0
    var syncs = 0
}

struct Transaction: Sendable {
    var productID = PluginUnlock.productID
    var revocationDate: Date?
    @MainActor func finish() async { Fixture.current.finishes += 1 }
    @MainActor static var updates: AsyncStream<Proof> { Fixture.current.feed.stream }
    // Like StoreKit, this sequence is also readable from the plug-in's background task.
    static var currentEntitlements: AsyncStream<Proof> {
        AsyncStream { output in
            let feeder = Task { @MainActor in
                for await proof in Self.snapshot { output.yield(proof) }
                output.finish()
            }
            output.onTermination = { _ in feeder.cancel() }
        }
    }

    @MainActor private static var snapshot: AsyncStream<Proof> {
        let f = Fixture.current
        f.scans += 1
        if let delayed = f.nextScan {
            f.nextScan = nil
            return delayed
        }
        let items = f.entries
        return AsyncStream { stream in
            for item in items { stream.yield(item) }
            stream.finish()
        }
    }
}

struct Product: Sendable {
    var id = PluginUnlock.productID
    @MainActor static func products(for ids: [String]) async throws -> [Product] {
        Fixture.current.requests += 1
        return [Product()]
    }
    @MainActor func purchase() async throws -> Outcome {
        let f = Fixture.current
        f.purchases += 1
        if let error = f.purchaseError { throw error }
        return f.outcome
    }
}
enum AppStore {
    @MainActor static func sync() async throws {
        let f = Fixture.current
        f.syncs += 1
        if let error = f.syncError { throw error }
    }
}

final class ST133OfflineTests: XCTestCase {
    @MainActor private func fresh() -> Fixture {
        Fixture.current = Fixture()
        UserDefaults.standard.removePersistentDomain(forName: PluginUnlock.sharedGroup)
        return Fixture.current
    }

    @MainActor func testPluginReadsAppThenOnlyConsultsFallbackWhenNeeded() async {
        let f = fresh()
        let store = StoreController(fixture: nil)
        f.entries = [.verified(Transaction())]
        await store.scanFixture()
        f.entries = []
        let cached = await PluginLicense.isUnlocked()
        XCTAssertTrue(cached)
        XCTAssertEqual(f.scans, 1)
        await store.scanFixture()
        let revoked = await PluginLicense.isUnlocked()
        XCTAssertFalse(revoked)
        XCTAssertFalse(PluginUnlock.recordedOwned())
        f.entries = [.verified(Transaction())]
        let fallback = await PluginLicense.isUnlocked()
        XCTAssertTrue(fallback)
        XCTAssertFalse(PluginUnlock.recordedOwned(), "Fallback cannot undo the app's refund")
    }

    @MainActor func testUpdatesDeliverExternalPurchaseAndRefund() async throws {
        let f = fresh()
        let store = StoreController()
        defer {
            f.feed.continuation.finish()
            store.stopFixture()
        }
        for _ in 0..<200 where f.scans < 1 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(f.scans, 1)
        f.feed.continuation.yield(.verified(Transaction(productID: "other")))
        f.entries = [.verified(Transaction())]
        f.feed.continuation.yield(.verified(Transaction()))
        for _ in 0..<200 where !store.isOwned { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(store.isOwned && PluginUnlock.recordedOwned())
        XCTAssertEqual(f.finishes, 1, "Do not finish a transaction for another product")
        f.entries = []
        f.feed.continuation.yield(.verified(Transaction(revocationDate: Date())))
        for _ in 0..<200 where store.isOwned { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(f.finishes, 2)
        XCTAssertFalse(store.isOwned)
        XCTAssertFalse(PluginUnlock.recordedOwned())
    }

    @MainActor func testOffSaleNeverRequestsPriceOrPurchase() async {
        let f = fresh()
        let store = StoreController(fixture: nil)
        XCTAssertFalse(PluginUnlock.isOnSale)
        await store.load()
        await store.buy()
        XCTAssertNil(store.product)
        XCTAssertFalse(store.isLoading)
        XCTAssertEqual(f.requests + f.purchases + f.syncs, 0)
    }

    @MainActor func testPurchaseThenRefundClearsBothReadersAndMessage() async {
        let f = fresh()
        let store = StoreController(fixture: Product())
        f.entries = [.verified(Transaction())]
        f.outcome = .success(f.entries[0])
        await store.buy()
        XCTAssertEqual(f.finishes, 1)
        XCTAssertTrue(store.isOwned && PluginUnlock.recordedOwned())
        XCTAssertTrue(store.message?.contains("unlocked") == true)
        f.entries = []
        await store.scanFixture()
        XCTAssertFalse(store.isOwned)
        XCTAssertFalse(PluginUnlock.recordedOwned())
        XCTAssertNil(store.message)
        XCTAssertFalse(store.isBusy)
    }

    @MainActor func testPurchaseResultAloneCannotPromiseUnlock() async {
        let f = fresh()
        let store = StoreController(fixture: Product())
        f.outcome = .success(.verified(Transaction()))
        await store.buy()
        XCTAssertFalse(store.isOwned)
        XCTAssertFalse(PluginUnlock.recordedOwned())
        XCTAssertFalse(store.message?.contains("unlocked") == true)
    }

    @MainActor func testInvalidProofWrongProductAndRevocation() async {
        let f = fresh()
        let store = StoreController(fixture: Product())
        f.entries = [.unverified(Transaction()), .verified(Transaction(productID: "other")),
                     .verified(Transaction(revocationDate: Date()))]
        for (index, item) in f.entries.enumerated() {
            f.outcome = .success(item)
            await store.buy()
            XCTAssertFalse(store.isOwned)
            XCTAssertFalse(PluginUnlock.recordedOwned())
            XCTAssertFalse(store.message?.contains("unlocked") == true)
            XCTAssertEqual(f.finishes, index == 2 ? 1 : 0)
        }
    }

    @MainActor func testPendingThenApproved() async {
        let f = fresh()
        let store = StoreController(fixture: Product())
        f.outcome = .pending
        await store.buy()
        XCTAssertEqual(f.finishes, 0)
        XCTAssertFalse(PluginUnlock.recordedOwned())
        XCTAssertTrue(store.message?.contains("approval") == true)
        f.entries = [.verified(Transaction())]
        await store.scanFixture()
        XCTAssertTrue(store.isOwned && PluginUnlock.recordedOwned())
        XCTAssertNil(store.message)
    }

    @MainActor func testCancelPurchaseAndRestoreDoNotOverwriteLastPass() async {
        let f = fresh()
        let store = StoreController(fixture: Product())
        f.entries = [.verified(Transaction())]
        await store.scanFixture()
        f.entries = []
        await store.buy()
        f.purchaseError = .userCancelled
        await store.buy()
        f.syncError = .userCancelled
        await store.restore()
        XCTAssertEqual(f.purchases, 2)
        XCTAssertEqual(f.syncs, 1)
        XCTAssertEqual(f.scans, 1)
        XCTAssertTrue(store.isOwned && PluginUnlock.recordedOwned())
        XCTAssertNil(store.message)
        XCTAssertFalse(store.isBusy)
    }

    @MainActor func testOfflinePurchaseDoesNotClaimChargeOrUnlock() async {
        let f = fresh()
        f.purchaseError = .offline
        let store = StoreController(fixture: Product())
        await store.buy()
        XCTAssertTrue(store.message?.contains("purchase history") == true)
        XCTAssertFalse(store.isBusy)
        XCTAssertFalse(store.isOwned)
        XCTAssertFalse(PluginUnlock.recordedOwned())
        XCTAssertEqual(f.finishes, 0)
    }

    @MainActor func testOfflineRestoreReadsDeviceProofNotStaleSharedBit() async {
        let f = fresh()
        let store = StoreController(fixture: nil)
        f.syncError = .offline
        f.entries = [.verified(Transaction())]
        await store.restore()
        XCTAssertTrue(store.isOwned && PluginUnlock.recordedOwned())
        XCTAssertTrue(store.message?.contains("device's purchase record") == true)
        f.entries = []
        await store.restore()
        XCTAssertFalse(store.isOwned)
        XCTAssertFalse(PluginUnlock.recordedOwned())
        XCTAssertTrue(store.message?.contains("Could not reach") == true)
        XCTAssertFalse(store.isBusy)
    }

    @MainActor func testOnlineRestoreWithAndWithoutEntitlement() async {
        let f = fresh()
        let store = StoreController(fixture: nil)
        await store.restore()
        XCTAssertTrue(store.message?.contains("No purchase") == true)
        f.entries = [.verified(Transaction())]
        await store.restore()
        XCTAssertTrue(store.message?.contains("are restored") == true)
        XCTAssertTrue(store.isOwned && PluginUnlock.recordedOwned())
        XCTAssertEqual(f.syncs, 2)
        XCTAssertEqual(f.purchases, 0)
    }

    @MainActor func testCancelledPassCannotEraseBuyer() async throws {
        let f = fresh()
        let store = StoreController(fixture: nil)
        f.entries = [.verified(Transaction())]
        await store.scanFixture()
        let (stream, continuation) = AsyncStream<Proof>.makeStream()
        f.nextScan = stream
        defer { continuation.finish() }
        let job = Task { await store.scanFixture() }
        for _ in 0..<200 where f.scans < 2 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(f.scans, 2)
        job.cancel()
        continuation.finish()
        await job.value
        XCTAssertTrue(store.isOwned && PluginUnlock.recordedOwned())
    }

    @MainActor func testOldRestoreCannotUndoRefundOrBypassBusy() async throws {
        let f = fresh()
        let store = StoreController(fixture: Product())
        f.entries = [.verified(Transaction())]
        await store.scanFixture()
        let (stream, continuation) = AsyncStream<Proof>.makeStream()
        f.nextScan = stream
        defer { continuation.finish() }
        let job = Task { await store.restore() }
        for _ in 0..<200 where f.scans < 2 { try await Task.sleep(for: .milliseconds(5)) }
        guard f.scans == 2, store.isBusy else {
            job.cancel()
            return XCTFail("Restore did not enter the delayed pass")
        }
        await store.restore()
        await store.buy()
        XCTAssertEqual(f.syncs, 1)
        XCTAssertEqual(f.purchases, 0)
        f.entries = []
        await store.scanFixture()
        continuation.yield(.verified(Transaction()))
        continuation.finish()
        await job.value
        XCTAssertFalse(store.isBusy)
        XCTAssertFalse(store.isOwned)
        XCTAssertFalse(PluginUnlock.recordedOwned())
        XCTAssertNil(store.message)
    }
}
#endif
