import AudioToolbox
import AVFoundation
import EchoelCore
import EchoelHost
import EchoelKernels
import XCTest

final class StudioVocoderUnitTests: XCTestCase {
    func testAStoredArticulationReleaseRestoresInAnIndependentOfflineUnit() throws {
        let description = StandardEffectUnit.audioComponent(StudioVocoder.component)
        let live = try StudioVocoderUnit(componentDescription: description)
        _ = try UnitPreparation.prepare(live, isEffect: true, sampleRate: 44_100, maximumFrames: 4096, state: nil, clock: nil)
        let control = try XCTUnwrap(live.parameterTree?.parameter(withAddress: StudioVocoder.releaseAddress))
        XCTAssertEqual(control.valueStrings, StudioVocoder.Release.allCases.map(\.title))
        control.value = 2
        let document = try XCTUnwrap(live.fullStateForDocument)
        XCTAssertEqual(StudioVocoder.Release(state: document), .sustained)
        let blob = try PropertyListSerialization.data(fromPropertyList: document, format: .binary, options: 0)
        let saved = try StudioVocoderUnit(componentDescription: description)
        _ = try UnitPreparation.prepare(saved, isEffect: true, sampleRate: 48_000, maximumFrames: 4096,
                                        state: blob, clock: nil, offline: true)
        XCTAssertEqual(saved.parameterTree?.parameter(withAddress: StudioVocoder.releaseAddress)?.value, 2)
        let host = HostedEffect(render: saved.renderBlock, sampleRate: 48_000, maximumFrames: 4096, owner: saved)
        let reference = StudioVocoder(sampleRate: 48_000)
        reference.setRelease(.sustained)
        let carrier = (0..<4096).map { Float(0.4 * sin(Double($0) * 0.08)) }
        let silent = [Float](repeating: 0, count: 4096)
        for voice in [carrier, silent, silent] {
            var actualL = voice, actualR = voice
            var expectedL = voice, expectedR = voice
            carrier.withUnsafeBufferPointer { key in
                host.hear(keyLeft: key.baseAddress, keyRight: key.baseAddress)
                host.process(frames: 4096, left: &actualL, right: &actualR)
                host.hear(keyLeft: nil, keyRight: nil)
            }
            reference.process(left: &expectedL, right: &expectedR, carrierLeft: carrier, carrierRight: carrier, frames: 4096)
            XCTAssertEqual(actualL, expectedL)
            XCTAssertEqual(actualR, expectedR)
        }
        XCTAssertEqual(host.renderFailures, 0)
    }

    func testRegisteredUnitTakesStereoCarrierThroughHostedEffectInBothRenderModes() throws {
        StudioVocoderUnit.register()
        let description = StandardEffectUnit.audioComponent(StudioVocoder.component)
        for offline in [false, true] {
            let loaded = expectation(description: "instantiated Studio vocoder")
            nonisolated(unsafe) var found: AUAudioUnit?
            AUAudioUnit.instantiate(with: description, options: []) { unit, _ in
                found = unit
                loaded.fulfill()
            }
            wait(for: [loaded], timeout: 10)
            let unit = try XCTUnwrap(found)
            XCTAssertTrue(unit is StudioVocoderUnit)
            _ = try UnitPreparation.prepare(unit, isEffect: true, sampleRate: 48_000, maximumFrames: 1024,
                                            state: nil, clock: nil, offline: offline)
            defer { unit.deallocateRenderResources() }
            let hosted = HostedEffect(render: unit.renderBlock, sampleRate: 48_000, maximumFrames: 1024, owner: unit)
            let reference = StudioVocoder(sampleRate: 48_000)
            let count = 1024
            let voice = (0..<count).map { Float(0.3 * sin(Double($0) * 0.04)) }
            let carrier = (0..<count).map { Float(0.4 * sin(Double($0) * 0.06)) }
            let silent = [Float](repeating: 0, count: count)
            func run(withKey: Bool) -> ([Float], [Float]) {
                var left = voice, right = voice
                carrier.withUnsafeBufferPointer { l in silent.withUnsafeBufferPointer { r in
                    hosted.hear(keyLeft: withKey ? l.baseAddress : nil, keyRight: withKey ? r.baseAddress : nil)
                    hosted.process(frames: count, left: &left, right: &right)
                    hosted.hear(keyLeft: nil, keyRight: nil)
                } }
                return (left, right)
            }
            var referenceL = voice, referenceR = voice
            reference.process(left: &referenceL, right: &referenceR, carrierLeft: carrier, carrierRight: silent, frames: count)
            let wet = run(withKey: true)
            XCTAssertEqual(wet.0, referenceL)
            XCTAssertEqual(wet.1, silent)
            XCTAssertNotEqual(wet.0, voice)
            XCTAssertEqual(run(withKey: false).0, voice)
            XCTAssertEqual(run(withKey: true).0, referenceL, "source loss clears the previous carrier history")
            unit.shouldBypassEffect = true
            XCTAssertEqual(run(withKey: true).0, voice)
            XCTAssertNotNil(unit.fullStateForDocument)
            XCTAssertEqual(hosted.renderFailures, 0)
        }
    }
}
