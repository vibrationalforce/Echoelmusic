import Foundation
import XCTest
@testable import EchoelCore

final class SceneMIDIButtonsTests: XCTestCase {
    private let first = SceneID(), second = SceneID()
    private func button(_ source: Int32 = -309, channel: UInt8 = 2, cc: UInt8 = 43) -> SceneMIDIButtons.Button {
        .init(source: source, control: MIDIControl(channel: channel, number: cc))
    }

    func testLearnConsumesPressAndLaunchWaitsForTheNextRisingEdge() {
        var buttons = SceneMIDIButtons()
        let pad = button()
        buttons.project(scenes: [first], parameterControls: [])
        buttons.learn(first)
        XCTAssertEqual(buttons.receive(pad, normalized: 63.0 / 127), .pass)
        XCTAssertEqual(buttons.receive(pad, normalized: 64.0 / 127), .bound)
        XCTAssertEqual(buttons.receive(pad, normalized: 1), .consumed)
        XCTAssertEqual(buttons.receive(pad, normalized: Double(0x7fffffff) / Double(UInt32.max)), .consumed)
        XCTAssertEqual(buttons.receive(pad, normalized: Double(0x80000000 as UInt32) / Double(UInt32.max)), .launch(first))
        XCTAssertEqual(buttons.receive(pad, normalized: 1), .consumed)
        XCTAssertEqual(buttons.receive(button(-308), normalized: 1), .pass)
        XCTAssertEqual(buttons.receive(button(channel: 1), normalized: 1), .pass)
        buttons.disconnect(pad.source)
        XCTAssertEqual(buttons.receive(pad, normalized: 1), .launch(first))
    }

    func testReleasingOrHoldingThroughParameterLearnKeepsTheNextSceneEdgeCorrect() {
        let pad = button()
        var buttons = SceneMIDIButtons()
        buttons.project(scenes: [first], parameterControls: [])
        buttons.learn(first)
        XCTAssertEqual(buttons.receive(pad, normalized: 1), .bound)
        buttons.followParameterLearn(pad, normalized: 0)
        XCTAssertEqual(buttons.receive(pad, normalized: 1), .launch(first))
        XCTAssertEqual(buttons.receive(pad, normalized: 0), .consumed)
        buttons.followParameterLearn(pad, normalized: 1)
        XCTAssertEqual(buttons.receive(pad, normalized: 1), .consumed)
        XCTAssertEqual(buttons.receive(pad, normalized: 0), .consumed)
        XCTAssertEqual(buttons.receive(pad, normalized: 1), .launch(first))
    }

    func testSongMappingsPedalsAndChannelModeHavePriority() {
        var buttons = SceneMIDIButtons()
        let pad = button()
        buttons.project(scenes: [first], parameterControls: [pad.control])
        buttons.learn(first)
        let reserved: [UInt8] = [0, 6, 32, 38] + Array(64...69) + Array(96...101) + Array(120...127)
        for input in [pad] + reserved.map({ button(cc: $0) }) {
            XCTAssertEqual(buttons.receive(input, normalized: 1), .pass)
        }
        XCTAssertEqual(buttons.learning, first)
        buttons.project(scenes: [first], parameterControls: [])
        XCTAssertEqual(buttons.receive(pad, normalized: 1), .bound)
        buttons.project(scenes: [first], parameterControls: [pad.control])
        XCTAssertEqual(buttons.receive(pad, normalized: 1), .pass)
        buttons.project(scenes: [first], parameterControls: [])
        XCTAssertEqual(buttons.receive(pad, normalized: 1), .launch(first))
    }

    func testAssignmentsSurviveReopenAndKeepOtherDocumentsBindings() throws {
        var buttons = SceneMIDIButtons()
        let other = SceneID(), pad = button()
        buttons.project(scenes: [first, second], parameterControls: [])
        buttons.learn(first)
        XCTAssertEqual(buttons.receive(pad, normalized: 1), .bound)
        buttons.learn(second)
        XCTAssertEqual(buttons.receive(pad, normalized: 1), .consumed)
        XCTAssertEqual(buttons.receive(pad, normalized: 0), .consumed)
        XCTAssertEqual(buttons.receive(pad, normalized: 1), .bound)
        buttons.project(scenes: [other], parameterControls: [])
        buttons.learn(other)
        XCTAssertEqual(buttons.receive(pad, normalized: 1), .bound)
        let data = try JSONEncoder().encode(buttons.bindings)
        var reopened = SceneMIDIButtons(bindings: try JSONDecoder().decode([SceneMIDIButtons.Binding].self, from: data))
        reopened.project(scenes: [second, first], parameterControls: [])
        XCTAssertEqual(reopened.receive(pad, normalized: 1), .launch(second))
        reopened.forget(second)
        XCTAssertEqual(reopened.receive(pad, normalized: 1), .pass)
        reopened.learn(first)
        reopened.project(scenes: [other], parameterControls: [])
        XCTAssertNil(reopened.learning)
        XCTAssertEqual(reopened.receive(pad, normalized: 1), .launch(other))
        reopened.project(scenes: [], parameterControls: [])
        XCTAssertEqual(reopened.receive(pad, normalized: 1), .pass)
    }
}
