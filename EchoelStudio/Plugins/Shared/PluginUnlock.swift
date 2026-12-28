import Foundation
#if canImport(os)
import os
#endif

/// The one purchase that unlocks Echoel's instruments in other hosts; the effects are free there
/// too (founder decision 2026-10-18). It lives in the app's existing App Store record
/// (`com.echoelmusic.app`), so selling the plugins needs no new app, no new bundle id and exactly
/// one in-app purchase. Inside Echoel the same instruments and effects are free.
///
/// It lives HERE, not in `EchoelCore`, on purpose (2026-10-19): the open packages (Core · DSP ·
/// Engine) describe the plugins (`OwnPlugin`) but do not know that anything is sold. The product
/// id and the purchase name belong to the two layers that read them — the store (`App/Store`) and
/// the licence check (`PluginLicense`) — so this one file is compiled into both targets
/// (`project.yml`: the app lists it by path, the extension takes all of `Plugins/Shared`).
/// The id keeps the app's prefix (`com.echoelmusic.app.`): one App Store record, one purchase.
enum PluginUnlock {
    static let productID = "com.echoelmusic.app.pro"
    static let name = "Echoelmusic Plugins"

    /// Whether the purchase is on sale. While it is not, nothing can unlock the instruments, so
    /// they are not locked either: a demo pause no purchase removes reads as a broken plug-in,
    /// and its text sent the musician to a purchase that did not exist (host recording of build
    /// 10068, 2026-11-10). The lock (`EchoelPluginUnit.needsPurchase`) and the store page read
    /// this one value. Set it to `true` in the build that goes to review together with the
    /// product — not before, and never without it.
    static let isOnSale = false

    /// The container app and extension share (requested by both since factory job 002). Both
    /// profiles grant it: build 10008 signed with it, and the signing probe of 2026-10-21 printed it
    /// in each development and App Store profile. Whether the extension then launches in a host is
    /// a device question (FOUNDER_INBOX §2, SP2). The extension only
    /// READS the purchase from here: App Review guideline 4.4 keeps purchases out of extensions,
    /// and Apple does not support StoreKit inside them, so the StoreKit read in `PluginLicense`
    /// is a fallback, not the path.
    #if DEBUG && ST133_SIM && (targetEnvironment(simulator) || os(Linux))
    // Unique process-local suite. This cannot attest an App Group entitlement.
    static let sharedGroup = "ST133." + UUID().uuidString
    #else
    static let sharedGroup = "group.com.echoelmusic.shared"
    #endif
    #if DEBUG && ST133_DEVICE && os(iOS) && !targetEnvironment(simulator)
    // Keep sandbox results out of the regular app's purchase cache, including on reinstall.
    static let unlockedKey = "plugins.unlocked.v1.st133.sandbox"
    #else
    static let unlockedKey = "plugins.unlocked.v1"
    #endif

    /// The app writes this after every verified pass over its entitlements; nothing else does.
    /// Without the entitlement `UserDefaults(suiteName:)` does not fail: it quietly writes into the
    /// app's own sandbox, where the extension never looks. That case is logged, so a device test can
    /// tell "not entitled" apart from "not bought".
    static func recordOwned(_ owned: Bool) {
        #if !ST133_SIM
        if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: sharedGroup) == nil {
            Logger(subsystem: "com.echoelmusic.studio", category: "store")
                .warning("no App Group container \(sharedGroup, privacy: .public) — the plugins cannot read the purchase")
        }
        #endif
        UserDefaults(suiteName: sharedGroup)?.set(owned, forKey: unlockedKey)
    }

    /// What the app last recorded on THIS device; `false` when it never ran or the container is
    /// unavailable. A recorded `true` outlives a refund or a change of Apple account until the app
    /// next runs its launch pass, because the extension returns before its own StoreKit check —
    /// a refund path belongs in the app's pass, not in `PluginLicense`.
    static func recordedOwned() -> Bool {
        UserDefaults(suiteName: sharedGroup)?.bool(forKey: unlockedKey) ?? false
    }
}

#if DEBUG && ST133_DEVICE && os(iOS) && !targetEnvironment(simulator)
extension PluginUnlock {
    static func probeRecord() -> String {
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: sharedGroup) != nil,
              let suite = UserDefaults(suiteName: sharedGroup) else { return "group unavailable" }
        guard let bit = suite.object(forKey: unlockedKey) as? Bool else { return "key absent" }
        return bit ? "group 1" : "group 0"
    }

    static func traceHostRead() {
        let detail = probeRecord()
        Logger(subsystem: "com.echoelmusic.app.auv3", category: "ST133")
            .notice("AUv3 read: \(detail, privacy: .public)")
    }
}
#endif
