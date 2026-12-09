import XCTest
@testable import EchoelCore

/// The instrument browser lists Echoelmusic's own instruments under "Echoelmusic", and choosing
/// one switches the track to the built-in instrument instead of hosting the unit. Before this, the
/// browser was given no own list, so its Echoelmusic filter was empty on every device (founder
/// report 2026-12-03, build 10098: "Ich finde die eigenen Plugins … nicht bei Instrumenten").
final class TheOwnInstrumentsAreInTheInstrumentBrowserTests: XCTestCase {
    func testEveryOwnInstrumentPlaysAsItsBuiltInDevice() {
        XCTAssertEqual(InstrumentDevice(ownComponent: OwnPlugin.synth.component), .synth)
        XCTAssertEqual(InstrumentDevice(ownComponent: OwnPlugin.drums.component), .drums)
        XCTAssertEqual(InstrumentDevice(ownComponent: OwnPlugin.sampler.component), .sampler)
    }

    func testEveryBuiltInDeviceHasExactlyOneOwnInstrument() {
        let mapped = OwnPlugin.instruments.compactMap { InstrumentDevice(ownComponent: $0.component) }
        XCTAssertEqual(mapped, InstrumentDevice.builtIn)
        XCTAssertEqual(InstrumentDevice.builtIn.map(\.ownComponent), OwnPlugin.instruments.map(\.component))
    }

    func testAnythingElseIsHostedAsAPlugin() {
        let thirdParty = PluginComponent(type: PluginComponent.code("aumu"), subtype: PluginComponent.code("Mini"),
                                         manufacturer: PluginComponent.code("Acme"), name: "Mini",
                                         manufacturerName: "Acme")
        XCTAssertNil(InstrumentDevice(ownComponent: thirdParty))
        XCTAssertNil(InstrumentDevice(ownComponent: OwnPlugin.effects.component))
        XCTAssertNil(InstrumentDevice(ownComponent: StandardEffect.reverb.component))
        XCTAssertNil(InstrumentDevice.plugin.ownComponent)
        XCTAssertNil(InstrumentDevice.unrecognized.ownComponent)
    }

    func testTheEchoelmusicFilterShowsTheThreeInstruments() {
        let own = InstrumentDevice.builtIn.compactMap(\.ownComponent)
        let sections = PluginCatalogFilter.sections(installed: [], own: own, recents: [], query: "",
                                                    source: .echoel)
        XCTAssertEqual(sections.map(\.title), ["Echoelmusic"])
        XCTAssertEqual(sections.first?.components.map(\.displayName), ["Synth", "Drums", "Sampler"])
    }
}
