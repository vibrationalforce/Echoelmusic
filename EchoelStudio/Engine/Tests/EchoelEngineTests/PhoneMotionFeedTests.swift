import EchoelCore
import EchoelEngine
import Foundation
import XCTest

final class PhoneMotionFeedTests: XCTestCase {
    private func reading(_ seconds: Double, _ roll: Double = 0) -> PhoneMotion.Reading {
        .init(seconds: seconds, roll: roll, pitch: 0, yawRate: 0, accelerationX: 0, accelerationY: 0, accelerationZ: 0)
    }

    func testHandModeNeverFeedsTheGeneralOrHostedRoutesAndRecalibratesAfterLoss() throws {
        let inputs = ModulationInputs(), binding = HandFilterBinding(track: TrackID())
        inputs.allowHostedBody(true)
        let feed = PhoneMotionFeed(output: inputs, handFilter: binding, range: .smallMovement)
        feed.take(reading(1, 0.7), at: 1)
        XCTAssertEqual(binding.value, 0.5)
        feed.take(reading(1.1, 0.9), at: 1.1)
        XCTAssertGreaterThan(try XCTUnwrap(binding.value), 0.5)
        XCTAssertTrue(feed.isMeasuring(at: 1.2))
        XCTAssertNil(inputs.value(.motionTiltX))
        XCTAssertNil(inputs.hostedValue(at: try XCTUnwrap(ModulationInputs.index(.motionTiltX))))
        XCTAssertFalse(feed.isMeasuring(at: 1.61))
        XCTAssertNil(binding.value)
        feed.take(reading(1.62, -0.8), at: 1.62)
        XCTAssertEqual(binding.value, 0.5)
        feed.stop()
        feed.take(reading(1.7), at: 1.7)
        binding.update(1)
        XCTAssertNil(binding.value)
    }

    func testHandBindingOnlyCompilesForSelectedInternalCutoff() throws {
        var project = Project()
        let selected = TrackID(), other = TrackID()
        for track in [selected, other] {
            try Command.addTrack(id: track, name: "Synth", kind: .instrument, index: nil).apply(to: &project)
        }
        let cutoff = SynthParameter.cutoff.key
        let own = ParameterAddress(.track(selected), cutoff)
        let binding = HandFilterBinding(track: selected), inputs = ModulationInputs()
        XCTAssertNotNil(MixModulation(own, in: project, inputs: inputs, handFilter: binding))
        XCTAssertNil(MixModulation(.volume(selected), in: project, inputs: inputs, handFilter: binding))
        XCTAssertNil(MixModulation(ParameterAddress(.track(other), cutoff), in: project, inputs: inputs, handFilter: binding))
        XCTAssertNil(MixModulation(own, in: project, inputs: inputs, hosted: true, handFilter: binding))
        try Command.setInstrumentDevice(selected, .drums).apply(to: &project)
        XCTAssertNil(MixModulation(own, in: project, inputs: inputs, handFilter: binding))
    }

    func testWatchdogReleasesAnExpiredControlWithoutUIOrFurtherSensorCallbacks() async throws {
        let inputs = ModulationInputs(), binding = HandFilterBinding(track: TrackID())
        let feed = PhoneMotionFeed(output: inputs, handFilter: binding)
        let now = ProcessInfo.processInfo.systemUptime
        feed.take(reading(now), at: now)
        XCTAssertNotNil(binding.value)
        let watchdog = feed.startWatchdog {}
        defer { watchdog.cancel(); feed.stop() }
        // No calls into isMeasuring, no UI task and no device callbacks after that first sample.
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while binding.value != nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertNil(binding.value)
    }

    func testStoppedGeneralOwnerCannotClearOrRepublishOverANewOwner() throws {
        let inputs = ModulationInputs()
        let old = PhoneMotionFeed(output: inputs)
        old.take(reading(1), at: 1)
        for source in PhoneMotion.sources { XCTAssertNotNil(inputs.value(source)) }
        XCTAssertFalse(old.isMeasuring(at: 2))
        for source in PhoneMotion.sources { XCTAssertNil(inputs.value(source)) }
        old.stop()
        let current = PhoneMotionFeed(output: inputs)
        current.take(reading(3), at: 3)
        old.stop()
        old.take(reading(3.1, 1), at: 3.1)
        XCTAssertFalse(old.isMeasuring(at: 4))
        XCTAssertEqual(inputs.value(.motionTiltX), 0.5)
        current.take(reading(2.9, -1), at: 3.01)
        XCTAssertEqual(inputs.value(.motionTiltX), 0.5)
        current.stop()
        XCTAssertNil(inputs.value(.motionTiltX))
    }
}
