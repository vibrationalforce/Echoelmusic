import XCTest
@testable import EchoelCore

final class PluginTests: XCTestCase {
    private let synth = PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("Mini"),
                                        manufacturer: PluginComponent.code("Acme"), name: "Mini", manufacturerName: "Acme")

    private func project() throws -> (Project, TrackID) {
        var project = Project()
        let track = TrackID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        return (project, track)
    }

    func testComponentCodesAndRoles() {
        XCTAssertEqual(PluginComponent.code("aumu"), 0x6175_6D75)
        XCTAssertEqual(PluginComponent.code("toolong"), 0)
        XCTAssertEqual(synth.role, .instrument)
        var effect = synth
        effect.type = PluginComponent.code("aufx")
        XCTAssertEqual(effect.role, .effect)
        effect.type = PluginComponent.code("xxxx")
        XCTAssertNil(effect.role)
    }

    func testChoosingAPluginPlaysItAndClearingReturnsToTheSynth() throws {
        var (p, track) = try project()
        try Command.setInstrumentPlugin(track, synth).apply(to: &p)
        XCTAssertEqual(p.track(track)?.instrument.device, .plugin)
        XCTAssertEqual(p.track(track)?.instrument.plugin, synth)

        // Switching to a built-in instrument keeps the plugin for switching back.
        try Command.setInstrumentDevice(track, .drums).apply(to: &p)
        XCTAssertEqual(p.track(track)?.instrument.plugin, synth)
        try Command.setInstrumentDevice(track, .plugin).apply(to: &p)
        XCTAssertEqual(p.track(track)?.instrument.device, .plugin)

        try Command.setInstrumentPlugin(track, nil).apply(to: &p)
        XCTAssertEqual(p.track(track)?.instrument.device, .synth)
        XCTAssertNil(p.track(track)?.instrument.plugin)
    }

    func testStateBelongsToItsPluginAndHasACeiling() throws {
        var (p, track) = try project()
        XCTAssertThrowsError(try Command.setPluginState(track, Data([1])).apply(to: &p), "no plugin yet")
        try Command.setInstrumentPlugin(track, synth).apply(to: &p)
        try Command.setPluginState(track, Data([1, 2, 3])).apply(to: &p)
        XCTAssertEqual(p.track(track)?.instrument.pluginState, Data([1, 2, 3]))

        // The same plugin chosen again keeps its settings; another one starts fresh.
        try Command.setInstrumentPlugin(track, synth).apply(to: &p)
        XCTAssertEqual(p.track(track)?.instrument.pluginState, Data([1, 2, 3]))
        var other = synth
        other.subtype = PluginComponent.code("Maxi")
        try Command.setInstrumentPlugin(track, other).apply(to: &p)
        XCTAssertNil(p.track(track)?.instrument.pluginState)

        let before = p
        XCTAssertThrowsError(try Command.setPluginState(track, Data(count: PluginComponent.maximumStateBytes + 1)).apply(to: &p))
        XCTAssertEqual(p, before)
    }

    func testOnlyAnInstrumentPluginPlaysAnInstrumentTrack() throws {
        var (p, track) = try project()
        let before = p
        var effect = synth
        effect.type = PluginComponent.code("aufx")
        XCTAssertThrowsError(try Command.setInstrumentPlugin(track, effect).apply(to: &p))
        XCTAssertThrowsError(try Command.setInstrumentDevice(track, .plugin).apply(to: &p), "no plugin chosen")
        XCTAssertEqual(p, before)
    }

    func testAPluginTrackSurvivesTheCodec() throws {
        var (p, track) = try project()
        try Command.setInstrumentPlugin(track, synth).apply(to: &p)
        try Command.setPluginState(track, Data([9, 8, 7])).apply(to: &p)
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(p)), p)
    }

    /// A unit renamed since the song was saved is the same unit: "Echoel Synth" (stored) and
    /// "Synth" (what the system reports since 2026-10-31) share type, subtype and maker, so
    /// choosing it again keeps the saved state. Another subtype under the old name does not.
    func testARenamedUnitChosenAgainKeepsItsState() throws {
        var (p, track) = try project()
        let stored = PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("eSyn"),
                                     manufacturer: PluginComponent.code("Echo"), name: "Echoel Synth",
                                     manufacturerName: "Echoel")
        try Command.setInstrumentPlugin(track, stored).apply(to: &p)
        try Command.setPluginState(track, Data([4, 5, 6])).apply(to: &p)

        var renamed = stored
        renamed.name = "Synth"
        XCTAssertEqual(renamed, stored)
        XCTAssertEqual(Set([stored, renamed]).count, 1)
        try Command.setInstrumentPlugin(track, renamed).apply(to: &p)
        XCTAssertEqual(p.track(track)?.instrument.pluginState, Data([4, 5, 6]))

        var another = stored
        another.subtype = PluginComponent.code("eDrm")
        XCTAssertNotEqual(another, stored)
        try Command.setInstrumentPlugin(track, another).apply(to: &p)
        XCTAssertNil(p.track(track)?.instrument.pluginState)
    }

    func testTheShownNameDropsTheMakerItRepeats() {
        func named(_ name: String, by maker: String) -> PluginComponent {
            PluginComponent(type: PluginComponent.code("aufx"), subtype: PluginComponent.code("eEQ5"),
                            manufacturer: PluginComponent.code("Echo"), name: name, manufacturerName: maker)
        }
        XCTAssertEqual(named("Echoel EQ", by: "Echoel").displayName, "EQ")
        XCTAssertEqual(named("Echoel: Synth", by: "Echoel").displayName, "Synth")
        XCTAssertEqual(named("EQ", by: "Echoel").displayName, "EQ")
        XCTAssertEqual(named("Echoel", by: "Echoel").displayName, "Echoel", "a name that is only the maker stays")
        XCTAssertEqual(named("Echoelix Pad", by: "Echoel").displayName, "Echoelix Pad", "a word boundary, not a prefix")
        XCTAssertEqual(named("Mini", by: "").displayName, "Mini")
        // Shown only: the stored name is untouched.
        XCTAssertEqual(named("Echoel EQ", by: "Echoel").name, "Echoel EQ")
    }
}

final class OwnPluginTests: XCTestCase {
    func testOwnPluginsAreInstrumentsOrEffectsUnderOurManufacturer() {
        XCTAssertFalse(OwnPlugin.all.isEmpty)
        let every = OwnPlugin.all + [OwnPlugin.legacyBodyVibe]
        XCTAssertEqual(Set(every.map(\.component.subtype)).count, every.count)
        for plugin in every {
            XCTAssertEqual(plugin.component.manufacturer, PluginComponent.code("Echo"))
            XCTAssertNotNil(plugin.component.role)
        }
        XCTAssertFalse(OwnPlugin.all.contains(OwnPlugin.legacyBodyVibe), "a door for old sessions, not a product")
        XCTAssertEqual(OwnPlugin.legacyBodyVibe.component.subtype, PluginComponent.code("echl"),
                       "host sessions saved with the earlier app name this id")
    }

    func testThePurchaseIsForTheInstrumentsAndTheEffectsAreFree() {
        XCTAssertEqual(OwnPlugin.all, OwnPlugin.instruments + OwnPlugin.free)
        XCTAssertTrue(OwnPlugin.instruments.allSatisfy { $0.component.role == .instrument })
        XCTAssertTrue(OwnPlugin.free.allSatisfy { $0.component.role == .effect })
        XCTAssertTrue(OwnPlugin.free.contains(OwnPlugin.effects))
    }

    /// The line that describes the free effects counts every standard effect and names the first
    /// ones, so it can never say fewer than the extension carries (it said four of 25).
    func testTheFreeEffectsLineCountsEveryExtensionEffect() {
        let line = OwnPlugin.effects.summary
        XCTAssertEqual(line, StandardEffect.freeSummary)
        XCTAssertTrue(line.hasPrefix("\(StandardEffect.extensionEffects.count) effects, free in every host: "), line)
        for effect in StandardEffect.extensionEffects.prefix(4) {
            XCTAssertTrue(line.contains(effect.title), effect.title)
        }
        XCTAssertTrue(line.contains("and \(StandardEffect.extensionEffects.count - 4) more"), line)
        XCTAssertTrue(line.hasSuffix("."))
    }

    func testTheStandardEffectsAreDistinctEffectsThatKnowThemselvesAgain() {
        let components = StandardEffect.allCases.map(\.component)
        XCTAssertEqual(Set(components).count, StandardEffect.allCases.count)
        let sold = Set(OwnPlugin.all.map(\.component.subtype))
        for effect in StandardEffect.allCases {
            XCTAssertEqual(effect.component.role, .effect)
            XCTAssertEqual(effect.component.manufacturer, PluginComponent.code("Echo"))
            XCTAssertFalse(sold.contains(effect.component.subtype), "a free effect is never a product")
            XCTAssertEqual(StandardEffect(component: effect.component), effect)
        }
        XCTAssertNil(StandardEffect(component: OwnPlugin.synth.component))
    }

    func testTheExtensionCopiesNeverShareAnIdWithTheFreeOnes() {
        let free = Set(StandardEffect.allCases.map(\.component))
        let sold = StandardEffect.extensionEffects.map(\.extensionComponent)
        XCTAssertEqual(Set(sold).count, StandardEffect.extensionEffects.count)
        for (effect, component) in zip(StandardEffect.extensionEffects, sold) {
            XCTAssertFalse(free.contains(component), "one id, two registrations: which loads is chance")
            XCTAssertEqual(component.role, .effect)
            XCTAssertEqual(StandardEffect(extensionComponent: component), effect)
            XCTAssertNil(StandardEffect(component: component), "the app's own chain never takes the paid copy")
            XCTAssertNil(StandardEffect(extensionComponent: effect.component))
        }
        XCTAssertNil(StandardEffect(extensionComponent: StandardEffect.granularFreeze.extensionComponent))
        XCTAssertTrue(OwnPlugin.all.contains(OwnPlugin.effects))
    }

    /// A host lists a unit as "manufacturer: name", so the name never repeats the maker
    /// ("Echoel: Synth", never "Echoel: Echoel Synth"), and an effect is named by its title.
    func testAHostShowsTheMakerOnceAndTheUnitByItsOwnName() {
        let registered = OwnPlugin.all.map(\.component) + [OwnPlugin.legacyBodyVibe.component]
            + StandardEffect.extensionEffects.map(\.extensionComponent)
        for component in registered {
            XCTAssertEqual(component.manufacturerName, "Echoelmusic")
            XCTAssertFalse(component.name.hasPrefix("Echoel"), "\(component.name) repeats the maker")
            XCTAssertFalse(component.name.isEmpty)
        }
        XCTAssertEqual(OwnPlugin.synth.component.name, "Synth")
        XCTAssertEqual(OwnPlugin.legacyBodyVibe.component.name, OwnPlugin.synth.component.name)
        for effect in StandardEffect.allCases {
            XCTAssertEqual(effect.extensionComponent.name, effect.title)
        }
    }
}
