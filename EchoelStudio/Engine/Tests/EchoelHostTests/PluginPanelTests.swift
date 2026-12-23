import AudioToolbox
import AVFoundation
import Foundation
import XCTest
@testable import EchoelHost

/// The plugin page around a hosted unit: how large its own interface is drawn, and the rows it
/// shows for a unit that brings no interface.
final class PluginPanelTests: XCTestCase {
    /// A unit of another maker that brings no interface of its own (it does not override
    /// `requestViewController`): three parameters the musician can move, one only to read, one
    /// without a range.
    private final class PlainUnit: AUAudioUnit {
        private var tree: AUParameterTree?

        override init(componentDescription: AudioComponentDescription, options: AudioComponentInstantiationOptions = []) throws {
            try super.init(componentDescription: componentDescription, options: options)
            let writable: AudioUnitParameterOptions = [.flag_IsReadable, .flag_IsWritable]
            let cutoff = AUParameterTree.createParameter(withIdentifier: "cutoff", name: "Cutoff", address: 10,
                                                         min: 20, max: 20_000, unit: .hertz, unitName: nil,
                                                         flags: writable, valueStrings: nil, dependentParameters: nil)
            let drive = AUParameterTree.createParameter(withIdentifier: "drive", name: "Drive", address: 11,
                                                        min: -12, max: 24, unit: .decibels, unitName: nil,
                                                        flags: writable, valueStrings: nil, dependentParameters: nil)
            let mode = AUParameterTree.createParameter(withIdentifier: "mode", name: "Mode", address: 12, min: 0, max: 2,
                                                       unit: .indexed, unitName: nil, flags: writable,
                                                       valueStrings: ["Low", "Band", "High"], dependentParameters: nil)
            let meter = AUParameterTree.createParameter(withIdentifier: "meter", name: "Meter", address: 13, min: 0, max: 1,
                                                        unit: .generic, unitName: nil, flags: [.flag_IsReadable],
                                                        valueStrings: nil, dependentParameters: nil)
            let flat = AUParameterTree.createParameter(withIdentifier: "flat", name: "Flat", address: 14, min: 1, max: 1,
                                                       unit: .generic, unitName: nil, flags: writable,
                                                       valueStrings: nil, dependentParameters: nil)
            let made = AUParameterTree.createTree(withChildren: [cutoff, drive, mode, meter, flat])
            let values = Values()
            made.implementorValueObserver = { parameter, value in values.set(parameter.address, value) }
            made.implementorValueProvider = { parameter in values.get(parameter.address) }
            tree = made
        }

        override var parameterTree: AUParameterTree? {
            get { tree }
            set { tree = newValue }
        }
    }

    /// What the fake unit's render would play, per address.
    private final class Values: @unchecked Sendable {
        private var stored: [UInt64: AUValue] = [:]
        func set(_ address: UInt64, _ value: AUValue) { stored[address] = value }
        func get(_ address: UInt64) -> AUValue { stored[address] ?? 0 }
    }

    private func plainUnit() throws -> PlainUnit {
        let description = AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: 0x706C_6E31,
                                                    componentManufacturer: 0x5465_7374, componentFlags: 0,
                                                    componentFlagsMask: 0)
        return try PlainUnit(componentDescription: description, options: [])
    }

    // MARK: - Size

    /// A small size a unit reports stands for the most a unit accepts by default, not for what it
    /// needs: a size is drawn only where it fits the page and is at least as large as the
    /// full-width interface at the unit's preferred height. The full size wins on an expanded
    /// tablet page, whichever order the unit reports it in.
    func testAReportedSizeIsDrawnOnlyWhereItFitsAndBeatsTheFullWidth() {
        let small = CGSize(width: 320, height: 240)
        let reported = [small, PluginViewSize.expanded]
        XCTAssertEqual(PluginViewSize.choose(reported: reported, available: CGSize(width: 1100, height: 760), preferredHeight: 0),
                       .configuration(index: 1, size: CGSize(width: 1024, height: 700)))
        XCTAssertEqual(PluginViewSize.choose(reported: [PluginViewSize.expanded, small], available: CGSize(width: 1024, height: 700),
                                             preferredHeight: 0, ceiling: 700),
                       .configuration(index: 0, size: CGSize(width: 1024, height: 700)), "an exact fit fits")
        for width: CGFloat in [390, 820, 1000] {
            for ceiling: CGFloat in [PluginViewSize.compactCeiling, 760] {
                XCTAssertEqual(PluginViewSize.choose(reported: [PluginViewSize.expanded, small],
                                                     available: CGSize(width: width, height: ceiling),
                                                     preferredHeight: 500, ceiling: ceiling),
                               .height(500), "width \(width), ceiling \(ceiling): a phone or narrow page is never capped at the small size")
            }
        }
        XCTAssertEqual(PluginViewSize.choose(reported: [PluginViewSize.expanded], available: CGSize(width: 1100, height: 760),
                                             preferredHeight: 760, ceiling: 760),
                       .height(760), "a full width taller than the full size draws the full width")
    }

    func testCompactAndExpandedOfferTheActualPhoneWidth() {
        let compact = CGSize(width: 373, height: 360)
        let big = CGSize(width: 373, height: 700)
        XCTAssertEqual(PluginViewSize.offered(width: 373, preferredHeight: 0, isExpanded: false),
                       [PluginViewSize.expanded, compact])
        XCTAssertEqual(PluginViewSize.offered(width: 373, preferredHeight: 0, isExpanded: true),
                       [PluginViewSize.expanded, big])
        XCTAssertEqual(PluginViewSize.choose(reported: [big], available: big, preferredHeight: 360, ceiling: 760),
                       .configuration(index: 0, size: big))
        XCTAssertEqual(PluginViewSize.offered(width: .nan, preferredHeight: 0, isExpanded: false), [PluginViewSize.expanded])
    }

    /// No reported size — or none that fits — keeps the unit's preferred height between 240 and
    /// 560 points, 360 when it states none; a broken area fits nothing.
    func testWithoutAFittingReportedSizeThePreferredHeightIsClamped() {
        let phone = CGSize(width: 390, height: 560)
        XCTAssertEqual(PluginViewSize.choose(reported: [], available: phone, preferredHeight: 900), .height(560))
        XCTAssertEqual(PluginViewSize.choose(reported: [], available: phone, preferredHeight: 100), .height(240))
        XCTAssertEqual(PluginViewSize.choose(reported: [], available: phone, preferredHeight: 400), .height(400))
        XCTAssertEqual(PluginViewSize.choose(reported: [], available: phone, preferredHeight: 0), .height(360))
        XCTAssertEqual(PluginViewSize.choose(reported: [], available: phone, preferredHeight: .nan), .height(360))
        XCTAssertEqual(PluginViewSize.choose(reported: [PluginViewSize.expanded], available: phone, preferredHeight: 300),
                       .height(300))
        XCTAssertEqual(PluginViewSize.choose(reported: [CGSize(width: 320, height: 240)], available: CGSize(width: CGFloat.nan, height: 500),
                                             preferredHeight: 300), .height(300))
        XCTAssertEqual(PluginViewSize.choose(reported: [CGSize(width: 0, height: 0)], available: phone, preferredHeight: 300),
                       .height(300))
        XCTAssertEqual(PluginViewSize.clampedHeight(900, ceiling: 760), 760, "an expanded page raises the ceiling")
    }

    // MARK: - Generic parameters

    /// A unit without an interface of its own and three parameters the musician can move gives
    /// three rows with name, unit and range; the one only to read and the one without a range are
    /// left out.
    func testAUnitWithoutAnInterfaceGivesOneRowPerWritableParameter() throws {
        let unit = try plainUnit()
        let rows = HostedParameters.rows(of: unit)
        XCTAssertEqual(rows.map(\.address), [10, 11, 12])
        XCTAssertEqual(rows.map(\.name), ["Cutoff", "Drive", "Mode"])
        XCTAssertEqual(rows.map(\.unitName), ["Hz", "dB", ""])
        let ranges: [ClosedRange<Float>] = [20...20_000, -12...24, 0...2]
        XCTAssertEqual(rows.map(\.range), ranges)
        let choices: [[String]] = [[], [], ["Low", "Band", "High"]]
        XCTAssertEqual(rows.map(\.choices), choices)
        XCTAssertEqual(rows[2].choice(at: 1), "Band")
        XCTAssertEqual(rows[2].position(ofChoice: 2), 1)
        XCTAssertNil(rows[2].position(ofChoice: 3))
    }

    func testUnnamedIndexedParameterMovesOneIndexPerVoiceOverSwipe() throws {
        let parameter = AUParameterTree.createParameter(withIdentifier: "bank", name: "Bank", address: 17,
                                                        min: 1, max: 4, unit: .indexed, unitName: nil,
                                                        flags: [.flag_IsReadable, .flag_IsWritable],
                                                        valueStrings: nil, dependentParameters: nil)
        let row = try XCTUnwrap(HostedParameters.row(parameter))
        XCTAssertTrue(row.choices.isEmpty)
        let start = try XCTUnwrap(row.position(of: 2))
        let up = try XCTUnwrap(row.adjustedPosition(from: start, increment: true))
        let down = try XCTUnwrap(row.adjustedPosition(from: start, increment: false))
        XCTAssertEqual(row.value(atPosition: up), 3)
        XCTAssertEqual(row.value(atPosition: down), 1)
    }

    func testIndexedSwipesRespectBoundsAndContinuousRowsKeepTheirFineStep() throws {
        let row = HostedParameters.Row(address: 7, name: "Slot", unitName: "", range: 0...127,
                                       choices: [], isIndexed: true)
        XCTAssertEqual(row.adjustedPosition(from: 0, increment: false), 0)
        XCTAssertEqual(row.adjustedPosition(from: 1, increment: true), 1)
        XCTAssertNil(row.adjustedPosition(from: nil, increment: false))
        XCTAssertNil(row.adjustedPosition(from: .nan, increment: true))
        let next = try XCTUnwrap(row.adjustedPosition(from: row.position(of: 64), increment: true))
        XCTAssertEqual(row.value(atPosition: next), 65)
        let drive = HostedParameters.Row(address: 8, name: "Drive", unitName: "dB", range: -12...24, choices: [])
        XCTAssertEqual(drive.adjustedPosition(from: 0.5, increment: true), 0.52)
        XCTAssertEqual(drive.adjustedPosition(from: 0.5, increment: false), 0.48)
    }

    func testIndexedScrubAndEntryLandOnTheSameStepAsVoiceOver() throws {
        let row = HostedParameters.Row(address: 7, name: "Bank", unitName: "", range: -2...2,
                                       choices: [], isIndexed: true)
        XCTAssertEqual(row.editPosition(0.35), row.adjustedPosition(from: 0, increment: true))
        XCTAssertEqual(row.editPosition(0.375), 0.5)
        XCTAssertEqual(row.editPosition(-1), 0)
        XCTAssertEqual(row.editPosition(2), 1)
        XCTAssertNil(row.editPosition(.nan))
        XCTAssertEqual(row.value(atPosition: 0.35), -1)
        XCTAssertEqual(row.value(atPosition: 0.375), 0, "ties advance from the lower bound")
        XCTAssertEqual(row.position(of: -0.6), 0.25)
        XCTAssertEqual(row.position(forEntry: -0.500000001), 0.25)
        XCTAssertEqual(row.position(forEntry: -0.5), 0.5)
        XCTAssertNil(row.position(forEntry: .nan))
        XCTAssertEqual(row.clamped(1.7), 2)
        XCTAssertEqual(row.clamped(-10), -2)
        XCTAssertNil(row.value(atPosition: .infinity))
    }

    func testScrubRoundTripsEachIndexWithoutRoundingContinuousTravel() throws {
        let row = HostedParameters.Row(address: 7, name: "Bank", unitName: "", range: 1...1000,
                                       choices: [], isIndexed: true)
        for step in 0...999 {
            let edit = try XCTUnwrap(row.editPosition((Double(step) + 0.4) / 999))
            XCTAssertEqual(edit, Double(step) / 999)
            XCTAssertEqual(row.value(atPosition: edit), Float(step + 1))
            XCTAssertEqual(row.position(of: Float(step + 1)), edit)
        }
        let drive = HostedParameters.Row(address: 8, name: "Drive", unitName: "dB", range: -12...24, choices: [])
        XCTAssertEqual(drive.editPosition(0.123456789), 0.123456789)
        XCTAssertEqual(drive.position(forEntry: -1.23456789), (12 - 1.23456789) / 36)
        XCTAssertEqual(drive.value(atPosition: 0.125), -7.5)
        XCTAssertEqual(drive.clamped(-1.25), -1.25)
    }

    func testIndexedUnitGetsWholeValuesThroughBothSetters() throws {
        let unit = try plainUnit()
        let mode = try XCTUnwrap(unit.parameterTree?.parameter(withAddress: 12))
        XCTAssertEqual(HostedParameters.set(mode, toPosition: 0.7), 1)
        XCTAssertEqual(mode.value, 1)
        XCTAssertEqual(HostedParameters.set(12, to: 1.6, on: unit), 2)
        XCTAssertEqual(mode.value, 2)
        XCTAssertNil(HostedParameters.set(mode, toPosition: .nan))
        XCTAssertEqual(mode.value, 2)
    }

    /// Moving a row sets the value clamped to its range; a NaN — as a value or as a position —
    /// changes nothing.
    func testMovingARowSetsAClampedNaNSafeValue() throws {
        let unit = try plainUnit()
        let drive = try XCTUnwrap(unit.parameterTree?.parameter(withAddress: 11))

        XCTAssertEqual(HostedParameters.set(11, to: 6, on: unit), 6)
        XCTAssertEqual(drive.value, 6)
        XCTAssertEqual(HostedParameters.set(11, to: 99, on: unit), 24)
        XCTAssertEqual(drive.value, 24)
        XCTAssertEqual(HostedParameters.set(11, to: -99, on: unit), -12)
        XCTAssertNil(HostedParameters.set(11, to: .nan, on: unit))
        XCTAssertEqual(drive.value, -12, "a NaN leaves the unit as it was")

        XCTAssertEqual(HostedParameters.set(drive, toPosition: 0.5), 6)
        XCTAssertEqual(drive.value, 6)
        XCTAssertEqual(HostedParameters.set(drive, toPosition: 3), 24)
        XCTAssertNil(HostedParameters.set(drive, toPosition: .nan))
        XCTAssertEqual(drive.value, 24)

        XCTAssertNil(HostedParameters.set(13, to: 0.5, on: unit), "a parameter only to read is not moved")
        XCTAssertNil(HostedParameters.set(99, to: 0.5, on: unit), "nor one the unit does not have")
    }
}
