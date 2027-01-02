import EchoelCore
import EchoelDSP
import EchoelKernels
import Foundation
import XCTest
@testable import EchoelEngine

final class MembraneStageTests: XCTestCase {
    private let rate = 48_000.0
    private let block = 480

    private func core(_ inputs: ModulationInputs? = nil) -> EngineCore {
        EngineCore(sampleRate: rate, slotCapacity: 2, body: inputs)
    }

    @discardableResult
    private func render(_ core: EngineCore, blocks: Int, hostTime: UInt64 = 0, each: () -> Void = {}) -> [Float] {
        var left = [Float](repeating: 0, count: block * blocks), right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                for index in 0..<blocks {
                    each()
                    core.render(frameCount: block, left: lp + index * block, right: rp + index * block,
                                hostTime: hostTime == 0 ? 0 : hostTime + UInt64(index))
                }
            }
        }
        return left
    }

    private func playing(_ choice: MembraneChoice, inputs: ModulationInputs? = nil, owner: UInt64 = 9) throws -> EngineCore {
        let engine = core(inputs)
        var project = Project(name: "Membrane")
        let track = TrackID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        let plan = PlaybackPlan(compiling: project)
        engine.publish(EngineSnapshot(plan: plan, project: project, slots: [track: 0], sampleRate: rate, generation: 1))
        engine.membrane.set(choice)
        engine.membrane.setSlot(0)
        render(engine, blocks: 1)
        engine.playLive(slot: 0, status: 0x90, 57, 100, noteOwner: owner)
        return engine
    }

    private func angle(_ engine: EngineCore) throws -> Double {
        try XCTUnwrap(engine.membrane.read()?.voices.first).angle
    }

    private let base = 45.0 * Double.pi / 180
    private var choice: MembraneChoice {
        var made = MembraneChoice()
        made.isOn = true
        made.angleDegrees = 45
        return made
    }

    func testOffIsTheEngineAsItWasAndShowsNothing() throws {
        XCTAssertFalse(MembraneChoice().isOn, "off until the musician switches it on")
        XCTAssertFalse(MembraneChoice().breathTurnsSound)
        XCTAssertFalse(MembraneChoice().breathTurnsPicture)
        let untouched = try playing(MembraneChoice())
        untouched.membrane.setSlot(nil)
        let off = try playing(MembraneChoice())
        XCTAssertEqual(render(untouched, blocks: 40), render(off, blocks: 40))
        XCTAssertNil(off.membrane.read())
    }

    func testSoundAndPictureComeFromOneStampedState() throws {
        let engine = try playing(choice)
        let sound = render(engine, blocks: 20, hostTime: 1_000)
        XCTAssertGreaterThan(sound.map(Swift.abs).max() ?? 0, 0)
        let first = try XCTUnwrap(engine.membrane.read())
        XCTAssertEqual(first.hostTime, 1_019)
        XCTAssertEqual(first.sampleRate, rate)
        XCTAssertEqual(first.voices.count, 1)
        XCTAssertEqual(first.voices[0].hertz, 220, accuracy: 0.05)
        XCTAssertGreaterThan(first.figure.level, 0)
        render(engine, blocks: 1, hostTime: 2_000)
        let second = try XCTUnwrap(engine.membrane.read())
        XCTAssertEqual(second.sample - first.sample, Int64(block))
    }

    func testAnotherSlotIsLeftAlone() throws {
        let engine = try playing(choice)
        engine.membrane.setSlot(1)
        render(engine, blocks: 20)
        XCTAssertEqual(engine.membrane.read()?.voices.count, 0)
    }

    func testTheBreathTurnsOnlyWhatItIsAllowedTo() throws {
        let inputs = ModulationInputs()
        let breathe: () -> Void = { inputs.set(.breath, 1) }

        let none = try playing(choice, inputs: inputs)
        render(none, blocks: 30, each: breathe)
        XCTAssertEqual(try angle(none), base, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(none.membrane.read()).figure.angle, base, accuracy: 1e-6)

        var sound = choice
        sound.breathTurnsSound = true
        let heard = try playing(sound, inputs: inputs)
        render(heard, blocks: 30, each: breathe)
        XCTAssertEqual(try angle(heard), base + Membrane.breathTurn, accuracy: 0.01)
        let heardFrame = try XCTUnwrap(heard.membrane.read())
        XCTAssertEqual(heardFrame.figure.angle, base, accuracy: 1e-6, "the picture stays at the musician's angle")

        var picture = choice
        picture.breathTurnsPicture = true
        let seen = try playing(picture, inputs: inputs)
        render(seen, blocks: 30, each: breathe)
        XCTAssertEqual(try angle(seen), base, accuracy: 0.01)
        let seenFrame = try XCTUnwrap(seen.membrane.read())
        XCTAssertEqual(seenFrame.figure.angle, base + Membrane.breathTurn, accuracy: 1e-6)
    }

    func testRevokedMissingOldOrInvalidBreathIsNeutral() throws {
        let inputs = ModulationInputs()
        var allowed = choice
        allowed.breathTurnsSound = true
        allowed.breathTurnsPicture = true
        let breathe: () -> Void = { inputs.set(.breath, 1) }
        let engine = try playing(allowed, inputs: inputs)
        render(engine, blocks: 30, each: breathe)
        XCTAssertEqual(try angle(engine), base + Membrane.breathTurn, accuracy: 0.01)

        engine.membrane.set(allowed, restarting: true)
        XCTAssertNil(engine.membrane.read())
        render(engine, blocks: 30)
        XCTAssertEqual(try angle(engine), base, accuracy: 0.01, "no stale breath on resume")
        render(engine, blocks: 30, each: breathe)
        XCTAssertEqual(try angle(engine), base + Membrane.breathTurn, accuracy: 0.01)

        engine.membrane.set(choice)
        render(engine, blocks: 30, each: breathe)
        XCTAssertEqual(try angle(engine), base, accuracy: 0.01, "revoked")

        engine.membrane.set(allowed)
        render(engine, blocks: 30, each: breathe)
        inputs.set(.breath, nil)
        render(engine, blocks: 30)
        XCTAssertEqual(try angle(engine), base, accuracy: 0.01, "missing")

        render(engine, blocks: 30, each: breathe)
        XCTAssertEqual(try angle(engine), base + Membrane.breathTurn, accuracy: 0.01)
        render(engine, blocks: 100)
        XCTAssertEqual(try angle(engine), base, accuracy: 0.01, "a value nobody renews is old")

        render(engine, blocks: 30, each: { inputs.set(.breath, .nan) })
        XCTAssertEqual(try angle(engine), base, accuracy: 0.01, "not a number")
        render(engine, blocks: 30, each: { inputs.set(.breath, 7) })
        XCTAssertEqual(try angle(engine), base, accuracy: 0.01, "out of range")
    }

    func testAValueFromBeforeThePermissionWaitsForANewOne() throws {
        let inputs = ModulationInputs()
        inputs.set(.breath, 1)
        var allowed = choice
        allowed.breathTurnsSound = true
        let engine = try playing(allowed, inputs: inputs)
        render(engine, blocks: 30)
        XCTAssertEqual(try angle(engine), base, accuracy: 0.01)
    }

    func testPictureNeverInheritsSoundOnlyBreathWhileSlidingOrClipping() throws {
        let inputs = ModulationInputs()
        var enabled = choice
        enabled.breathTurnsSound = true
        let engine = try playing(enabled, inputs: inputs)
        engine.applyLiveNoteExpression(.brightness(.max), slot: 0, pitch: 57, owner: 9)
        for step in 0..<60 {
            inputs.set(.breath, step < 30 ? 1 : 0)
            render(engine, blocks: 1)
            let frame = try XCTUnwrap(engine.membrane.read())
            XCTAssertEqual(frame.figure.angle, Membrane.maximumAngle, accuracy: 1e-5)
        }

        enabled.breathTurnsPicture = true
        engine.membrane.set(enabled)
        XCTAssertNil(engine.membrane.read())
        render(engine, blocks: 5)
        XCTAssertEqual(try XCTUnwrap(engine.membrane.read()).figure.angle, Membrane.maximumAngle, accuracy: 1e-5)
        render(engine, blocks: 5, each: { inputs.set(.breath, 0, mayLeaveDevice: false) })
        XCTAssertEqual(try XCTUnwrap(engine.membrane.read()).figure.angle, Membrane.maximumAngle, accuracy: 1e-5)
        render(engine, blocks: 5, each: { inputs.set(.breath, 0) })
        XCTAssertEqual(try XCTUnwrap(engine.membrane.read()).figure.angle,
                       Membrane.maximumAngle - Membrane.breathTurn, accuracy: 1e-5)
    }

    func testAnnouncedMPEZoneRoutesSlideBendAndResetToOneMember() throws {
        var ports = MPEPorts()
        for (number, value) in [(101, 0), (100, 6), (6, 2), (101, 127), (100, 127)] as [(UInt8, UInt8)] {
            _ = ports.receive(source: 1, status: 0xB0, number, value)
        }
        let first = ports.owner(source: 1, channel: 1)
        let second = ports.owner(source: 1, channel: 2)
        XCTAssertNotEqual(first, second)
        let engine = try playing(choice, owner: first)
        engine.playLive(slot: 0, status: 0x92, 64, 100, noteOwner: second)
        render(engine, blocks: 2)
        let original = try XCTUnwrap(engine.membrane.read()?.voices.last)
        func route(_ status: UInt8, _ a: UInt8, _ b: UInt8) {
            guard case .finger(let change) = ports.receive(source: 1, status: status, a, b) else {
                return XCTFail("member expression lost")
            }
            let owner = ports.owner(source: 1, channel: status & 15)
            engine.applyLiveNoteExpression(change.voice, slot: 0, pitch: 57, owner: owner)
        }
        route(0xB1, 74, 0)
        route(0xE1, 0, 72)
        route(0xD1, 127, 0)
        render(engine, blocks: 30)
        let voices = try XCTUnwrap(engine.membrane.read()?.voices)
        guard voices.count == 2 else { return XCTFail("lost member") }
        XCTAssertEqual(voices[0].angle, 0, accuracy: 0.01)
        XCTAssertEqual(voices[0].hertz, 220 * Double(2).squareRoot(), accuracy: 0.2)
        XCTAssertEqual(voices[1].angle, base, accuracy: 0.01)
        XCTAssertEqual(voices[1].hertz, original.hertz, accuracy: 0.05)
        route(0xB1, 121, 0)
        render(engine, blocks: 30)
        XCTAssertEqual(try angle(engine), base, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(engine.membrane.read()?.voices.first).hertz, 220, accuracy: 0.1)
    }

    func testTheEnginePlaysPerNoteExpressionIntoTheSharedState() throws {
        let engine = try playing(choice)
        engine.playLive(slot: 0, status: 0x90, 64, 100, noteOwner: 10)
        render(engine, blocks: 1)
        engine.applyLiveNoteExpression(.pitchBend(.max), slot: 0, pitch: 57, owner: 9)
        render(engine, blocks: 20)
        let voices = try XCTUnwrap(engine.membrane.read()?.voices)
        XCTAssertEqual(voices.count, 2)
        XCTAssertEqual(voices[0].hertz, 220 * pow(2, 2.0 / 12), accuracy: 0.2)
        XCTAssertEqual(voices[1].hertz, 440 * pow(2, -5.0 / 12), accuracy: 0.05)
    }
}
