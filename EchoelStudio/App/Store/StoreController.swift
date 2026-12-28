import Foundation
import Observation
#if !(DEBUG && ST133_OFFLINE && ST133_SIM && (targetEnvironment(simulator) || os(Linux)))
import StoreKit
#endif
#if canImport(os)
import os
#endif

/// Sells Echoel's own Audio Units as ONE purchase (`PluginUnlock`). It lifts the demo pause of
/// Echoel's instruments (the effects are free) in every host on a device of the same Apple account,
/// once the app has run on that device: after every check of the transactions the app records the
/// result in the shared container, where the plugins read it. Until the purchase is on sale
/// (`PluginUnlock.isOnSale`) nothing is locked, and this page offers nothing to buy.
@MainActor
@Observable
final class StoreController {
    private(set) var product: Product?
    private(set) var isOwned = false
    private(set) var isLoading = false
    /// A purchase or a restore is under way: the buttons wait for it, so a second tap cannot
    /// start a second purchase whose message overwrites the first (store review 2026-10-24).
    private(set) var isBusy = false
    private(set) var message: String?

    @ObservationIgnored private var updates: Task<Void, Never>?
    /// Raised at the start of every entitlement pass. Passes overlap on the main actor (the launch
    /// pass, the update listener, a store visit) and interleave at each `await`; only the newest may
    /// write, or an older pass that finishes last would put back an answer a refund already replaced.
    @ObservationIgnored private var pass = 0
    #if canImport(os)
    @ObservationIgnored private let log = Logger(subsystem: "com.echoelmusic.studio", category: "store")
    #endif

    #if DEBUG && ST133_SIM && (targetEnvironment(simulator) || os(Linux))
    // Only the isolated XCTest bundles compile this initializer. No automatic launch pass.
    init(fixture: Product?) { product = fixture }

    func scanFixture() async { _ = await refreshOwned() }

    func stopFixture() { updates?.cancel() }
    #endif

    init() {
        // The listener starts first, as Apple asks; the launch pass that records the purchase for
        // the plugins runs beside it, so a purchase from another device arrives without a store visit.
        updates = Task { [weak self] in
            for await result in Transaction.updates {
                if case .verified(let transaction) = result {
                    guard transaction.productID == PluginUnlock.productID else { continue }
                    await transaction.finish()
                }
                _ = await self?.refreshOwned()
            }
        }
        Task { [weak self] in _ = await self?.refreshOwned() }
    }

    /// Runs under the store sheet's `.task`, which SwiftUI cancels when the sheet closes. A
    /// cancelled visit must neither report a store error nor record anything: the pass it would
    /// run can end early and empty, and it would be the newest pass, so it would write `false`
    /// for a buyer (store review 2026-10-24).
    func load() async {
        // Not on sale: the App Store is not asked, so no price appears for a purchase that would
        // unlock nothing — the instruments play in full until the sale starts.
        guard PluginUnlock.isOnSale else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            product = try await Product.products(for: [PluginUnlock.productID]).first
            message = product == nil ? "The instruments are not on sale yet." : nil
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            #if canImport(os)
            log.error("products failed — \(error.localizedDescription, privacy: .public)")
            #endif
            message = "The App Store is not available right now. Check the connection and open this page again."
        }
        guard !Task.isCancelled else { return }
        await refreshOwned()
    }

    func buy() async {
        guard let product, product.id == PluginUnlock.productID, !isBusy, !Task.isCancelled else { return }
        message = nil
        isBusy = true
        defer { isBusy = false }
        var unlocked = false
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                guard transaction.productID == PluginUnlock.productID else { break }
                await transaction.finish()
                unlocked = transaction.revocationDate == nil
            case .success(.unverified):
                message = "The purchase could not be verified. Tap Restore Purchases; if that finds nothing, try buying again."
            case .pending:
                message = "The purchase is waiting for approval."
            case .userCancelled:
                return
            @unknown default:
                break
            }
        } catch StoreKitError.userCancelled {
            return
        } catch is CancellationError {
            return
        } catch {
            #if canImport(os)
            log.error("purchase failed — \(error.localizedDescription, privacy: .public)")
            #endif
            message = "The purchase could not be confirmed. Check your App Store purchase history before trying again."
        }
        guard await refreshOwned() else { return }
        if unlocked && isOwned {
            message = "\(PluginUnlock.name) are unlocked. Reload them in your host to remove the demo."
        }
    }

    /// Asks the App Store for this account's purchases again, and says what it found: a restore
    /// that finds nothing used to end without a word, so the button looked dead. Offline the sync
    /// fails, but the device still holds its own record of the account's purchases
    /// (`Transaction.currentEntitlements` reads it without the network), so a buyer on a plane is
    /// still unlocked; only "nothing on this device" waits for the connection, because then the
    /// store was never asked.
    func restore() async {
        guard !isBusy, !Task.isCancelled else { return }
        message = nil
        isBusy = true
        defer { isBusy = false }
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return
        } catch is CancellationError {
            return
        } catch {
            #if canImport(os)
            log.error("restore failed — \(error.localizedDescription, privacy: .public)")
            #endif
            guard await refreshOwned() else { return }
            message = isOwned
                ? "\(PluginUnlock.name) are restored from this device's purchase record. The App Store could not be reached."
                : "Could not reach the App Store. Check the connection and try again."
            return
        }
        guard await refreshOwned() else { return }
        message = isOwned
            ? "\(PluginUnlock.name) are restored."
            : "No purchase of \(PluginUnlock.name) was found for this Apple Account."
    }

    @discardableResult
    private func refreshOwned() async -> Bool {
        guard !Task.isCancelled else { return false }
        pass &+= 1
        let mine = pass
        var found = false
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result, transaction.revocationDate == nil,
               transaction.productID == PluginUnlock.productID {
                found = true
            }
        }
        // A pass that was cancelled mid-way may have ended early and empty: it says nothing.
        guard mine == pass, !Task.isCancelled else { return false }
        // A refund also invalidates a previous purchase or restore confirmation.
        if found || isOwned != found { message = nil }
        isOwned = found
        PluginUnlock.recordOwned(found)
        return true
    }
}

#if DEBUG && ST133_DEVICE && os(iOS) && !targetEnvironment(simulator)
// Optional local probe. Never compiled by the regular Studio project.
// Only the explicit device-test action below can supply this product.
extension StoreController {
    func sandboxBuy() async -> Bool {
        guard !isBusy, !isOwned, !PluginUnlock.isOnSale, await Self.isSandbox(),
              let products = try? await Product.products(for: [PluginUnlock.productID]),
              let candidate = products.first(where: { $0.id == PluginUnlock.productID }),
              candidate.type == .nonConsumable,
              await Self.isSandbox(), !Task.isCancelled, !isBusy, !isOwned else { return false }
        product = candidate
        defer { product = nil }
        await buy()
        return true
    }

    static func isSandbox() async -> Bool {
        do {
            guard case .verified(let app) = try await AppTransaction.shared,
                  app.bundleID == "com.echoelmusic.app", app.environment == .sandbox,
                  FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: PluginUnlock.sharedGroup) != nil,
                  Bundle.main.bundleIdentifier == app.bundleID,
                  Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") != nil
            else { return false }
            return true
        } catch { return false }
    }
}
#endif
