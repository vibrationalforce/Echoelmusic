import CoreAudioKit
import EchoelCore
import SwiftUI
import Synchronization
#if os(macOS)
import AppKit
private typealias PluginHostingController = NSHostingController<PluginControlsView>
#else
import UIKit
private typealias PluginHostingController = UIHostingController<PluginControlsView>
#endif

/// A unit the Echoel extension makes, and its lock. One purchase unlocks the instruments; the
/// effects are free (`needsPurchase` false) and never play as a demo. Until that purchase is on
/// sale (`PluginUnlock.isOnSale`) the instruments are not locked either.
protocol EchoelPluginUnit: AUAudioUnit {
    var title: String { get }
    var isUnlocked: Bool { get set }
    var needsPurchase: Bool { get }
    /// One line under the controls, for what the parameters cannot say (a note map).
    var help: String? { get }
}

extension EchoelPluginUnit {
    var help: String? { nil }
    var needsPurchase: Bool { PluginUnlock.isOnSale }
}

/// What the Echoel extension's principal class does: make the unit the host asks for, lock it
/// to the demo until the purchase is found, and show its controls. The subclass says only how
/// to make each unit.
class PluginViewController: AUViewController, AUAudioUnitFactory {
    // A host can request another unit before the first MainActor task runs.
    nonisolated private let creation = Atomic<UInt64>(0)
    private var audioUnit: (any EchoelPluginUnit)?
    private var hosting: PluginHostingController?
    /// The controls on screen, so a license found after they appeared can lift their demo text.
    private var model: PluginControlsModel?

    /// Carries the new unit across threads: from the host's to the license check and the view.
    private final class UnitBox: @unchecked Sendable {
        let unit: any EchoelPluginUnit
        init(_ unit: any EchoelPluginUnit) { self.unit = unit }
    }

    /// Overridden by each extension. Called on the host's thread.
    nonisolated class func makeUnit(_ componentDescription: AudioComponentDescription) throws -> any EchoelPluginUnit {
        throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_InvalidProperty))
    }

    /// Synchronous and nonisolated, as the protocol requires; the host calls it on any thread.
    /// The unit starts locked and is unlocked as soon as the purchase is found, well before the
    /// demo's first silence at 28 seconds. The controls appear at once, locked, and unlock with the
    /// unit: a window that waited for the license check showed the host nothing for as long as
    /// StoreKit took to answer (store review 2026-10-24).
    nonisolated func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        let unit = try Self.makeUnit(componentDescription)
        let box = UnitBox(unit)
        let sequence = creation.wrappingAdd(1, ordering: .acquiringAndReleasing).newValue
        guard unit.needsPurchase else {
            unit.isUnlocked = true
            Task {
                await MainActor.run {
                    #if DEBUG && ST133_DEVICE && os(iOS) && !targetEnvironment(simulator)
                    PluginUnlock.traceHostRead()
                    #endif
                    self.adopt(box.unit, sequence: sequence)
                }
            }
            return unit
        }
        unit.isUnlocked = false
        Task {
            await MainActor.run { self.adopt(box.unit, sequence: sequence) }
            guard await PluginLicense.isUnlocked() else { return }
            box.unit.isUnlocked = true
            await MainActor.run {
                if self.creation.load(ordering: .acquiring) == sequence, self.audioUnit === box.unit { self.unlock() }
            }
        }
        return unit
    }

    #if os(macOS)
    // AppKit otherwise tries to load a nib named after the principal class.
    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 480))
    }
    #endif

    override func viewDidLoad() {
        super.viewDidLoad()
        // The Studio's ground (`EchoelBrand`), so the host frames the same black the controls sit on.
        #if os(macOS)
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(EchoelBrand.Color.background).cgColor
        #else
        view.backgroundColor = UIColor(EchoelBrand.Color.background)
        #endif
        preferredContentSize = CGSize(width: 420, height: 480)
        if let audioUnit { show(audioUnit) }
    }

    private func adopt(_ unit: any EchoelPluginUnit, sequence: UInt64) {
        guard creation.load(ordering: .acquiring) == sequence else { return }
        audioUnit = unit
        if isViewLoaded { show(unit) }
    }

    /// The purchase was found after the controls appeared: the unit is already unlocked, and the
    /// controls built later (`show`) read it; the ones showing now are told.
    private func unlock() {
        model?.unlock()
    }

    private func show(_ unit: any EchoelPluginUnit) {
        if let hosting {
            #if !os(macOS)
            hosting.willMove(toParent: nil)
            #endif
            hosting.view.removeFromSuperview()
            hosting.removeFromParent()
            self.hosting = nil
            self.model = nil
        }
        guard let tree = unit.parameterTree else { return }
        let model: PluginControlsModel
        if let instrument = unit as? InstrumentAudioUnit, instrument.acceptsSamples {
            let slot = instrument.sampleSlot
            let sampler = PluginControlsModel(tree: tree, title: unit.title, isUnlocked: unit.isUnlocked, help: unit.help,
                                              sampleSlot: slot, installSample: { buffer, name, request in
                instrument.installSample(buffer, name: name, request: request)
            })
            // Subscribe before the first read. A delayed notification must display the latest
            // sample even if the host restored two different sessions before this task ran.
            instrument.observeSample { @Sendable [weak sampler] in
                Task { @MainActor in
                    let current = slot.display
                    sampler?.showSample(current.name, notLoaded: current.unloaded)
                }
            }
            let initial = slot.display
            sampler.showSample(initial.name, notLoaded: initial.unloaded)
            model = sampler
        } else {
            model = PluginControlsModel(tree: tree, title: unit.title, isUnlocked: unit.isUnlocked, help: unit.help)
        }
        let controller = PluginHostingController(rootView: PluginControlsView(
            model: model, maximumSampleSeconds: InstrumentAudioUnit.maximumSampleSeconds,
            maximumSampleFrames: InstrumentAudioUnit.maximumSampleFrames))
        #if !os(macOS)
        controller.view.backgroundColor = .clear
        #endif
        addChild(controller)
        controller.view.frame = view.bounds
        #if os(macOS)
        controller.view.autoresizingMask = [.width, .height]
        #else
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        #endif
        view.addSubview(controller.view)
        #if !os(macOS)
        controller.didMove(toParent: self)
        #endif
        hosting = controller
        self.model = model
    }
}
