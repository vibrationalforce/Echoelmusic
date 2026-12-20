import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelKernels

final class LiveMasterProfileTests: XCTestCase {
    func testModeSwitchPreservesOtherEffectsAndIsOneUndoStep() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let old = try MasteringStyle.warm.apply(in: store)
            let live = try LiveMasterProfile.clean.apply(in: store)
            let delay = InsertID()
            try store.perform(.addMasterInsert(id: delay, plugin: StandardEffect.delay.component, index: nil))
            let before = store.project
            let count = store.undoStack.count
            let reused = try LiveMasterProfile.glue.apply(in: store)
            XCTAssertEqual(reused, live)
            let chain = store.project.masterInserts
            XCTAssertEqual(chain.map(\.id), [old, delay, live])
            XCTAssertEqual(chain.map(\.isBypassed), [true, false, false])
            XCTAssertEqual(chain.first?.state, MasteringStyle.warm.state)
            XCTAssertEqual(chain.last?.state, LiveMasterProfile.glue.state)
            XCTAssertEqual(store.undoStack.count, count + 1)
            store.undo()
            XCTAssertEqual(store.project, before)
            store.redo()
            let reusedTP = try LiveMasterProfile.truePeak.apply(in: store)
            XCTAssertEqual(reusedTP, old)
            XCTAssertEqual(store.project.masterInserts.map(\.id), [delay, live, old])
            XCTAssertEqual(store.project.masterInserts.map(\.isBypassed), [false, true, false])
            XCTAssertEqual(store.project.masterInserts.last?.state, LiveMasterProfile.truePeak.state)
        }
    }

    func testFullChainRejectsNewKernelWithoutBypassingTheCurrentOne() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            _ = try LiveMasterProfile.truePeak.apply(in: store)
            for _ in 1..<Insert.maximumPerTrack {
                try store.perform(.addMasterInsert(id: InsertID(), plugin: StandardEffect.delay.component, index: nil))
            }
            let before = store.project
            let count = store.undoStack.count
            XCTAssertThrowsError(try LiveMasterProfile.clean.apply(in: store))
            XCTAssertEqual(store.project, before)
            XCTAssertEqual(store.undoStack.count, count)
        }
    }

    private func configured(_ profile: LiveMasterProfile, rate: Double) throws -> EffectKernel {
        let kernel = EffectKernel(effect: profile.effect, sampleRate: rate)
        let state = try XCTUnwrap(profile.state)
        let values = StandardEffectSettings.values(in: state, for: profile.effect)
        XCTAssertEqual(values.count, kernel.parameters.count)
        for setting in values { kernel.setParameter(setting.address, setting.value) }
        for (key, value) in profile.adjustments {
            let row = try XCTUnwrap(kernel.parameters.first { $0.identifier == key })
            XCTAssertEqual(kernel.parameter(row.address), value)
        }
        for key in ["push", "glueMakeup", "linkedMode", "vinyl", "output"] {
            let row = try XCTUnwrap(kernel.parameters.first { $0.identifier == key })
            XCTAssertEqual(kernel.parameter(row.address), 0)
        }
        // Let the same ceiling glide that operates on the device settle before a signal.
        var left = [Float](repeating: 0, count: Int(rate / 5)), right = left
        let frames = left.count
        kernel.process(left: &left, right: &right, frames: frames)
        return kernel
    }

    func testStereoSampleCeilingAndNoLookaheadAtInterfaceRates() throws {
        for rate in [44_100.0, 48_000, 96_000] {
            for profile in [LiveMasterProfile.clean, .glue] {
                let kernel = try configured(profile, rate: rate)
                XCTAssertEqual(kernel.latencySeconds, 0)
                for frames in [1, 127, 256, 511] {
                    var left = [Float](repeating: 1.8, count: frames)
                    var right = [Float](repeating: -0.9, count: frames)
                    kernel.process(left: &left, right: &right, frames: frames)
                    XCTAssertGreaterThan(left[0], 0.1)
                    XCTAssertTrue(left.allSatisfy { abs($0) <= 0.79434 })
                    for index in left.indices {
                        XCTAssertEqual(right[index], -0.5 * left[index], accuracy: 1e-5)
                    }
                }
            }
        }
    }

    func testLookaheadPathCatchesIntersamplePeaksAcrossOddBlocks() throws {
        let rate = 48_000.0
        let kernel = try configured(.truePeak, rate: rate)
        XCTAssertGreaterThan(kernel.latencySeconds, 0)
        var meter = LoudnessMeter(sampleRate: rate)
        // A quarter-rate sine offset by 45 degrees. The samples just miss full scale,
        // while the reconstructed peaks are higher.
        var phase = 0
        for _ in 0..<120 {
            let frames = 127
            var left = (0..<frames).map { (index: Int) -> Float in
                (phase + index) % 4 < 2 ? 0.99 : -0.99
            }
            phase += frames
            var right = left
            kernel.process(left: &left, right: &right, frames: frames)
            meter.process(left: left, right: right, count: frames)
        }
        XCTAssertGreaterThan(meter.truePeak, -6)
        XCTAssertLessThanOrEqual(meter.truePeak, -0.99)
    }
}
