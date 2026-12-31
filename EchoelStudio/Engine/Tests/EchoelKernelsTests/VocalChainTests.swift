import EchoelCore
import Foundation
import XCTest
@testable import EchoelKernels

final class VocalChainTests: XCTestCase {
    func testEverySettingNamesAParameterOfItsEffectWithinItsRange() {
        for chain in VocalChain.allCases {
            for stage in chain.stages {
                let parameters = EffectKernel.parameters(for: stage.effect)
                for setting in stage.settings {
                    let parameter = parameters.first { $0.identifier == setting.identifier }
                    XCTAssertNotNil(parameter, "\(chain.title): \(stage.effect.title) has no \(setting.identifier)")
                    if let parameter {
                        XCTAssertTrue(parameter.range.contains(setting.value),
                                      "\(chain.title): \(setting.identifier) \(setting.value) outside \(parameter.range)")
                    }
                }
                XCTAssertEqual(Set(stage.settings.map(\.identifier)).count, stage.settings.count,
                               "\(chain.title): no identifier twice in one stage")
            }
        }
    }

    func testTheStoredStateCarriesEverySettingUnclamped() throws {
        for chain in VocalChain.allCases {
            for stage in chain.stages {
                let data = try XCTUnwrap(stage.state)
                let stored = StandardEffectSettings.values(in: data, for: stage.effect)
                XCTAssertEqual(stored.count, stage.settings.count, "\(chain.title): nothing dropped")
                let parameters = EffectKernel.parameters(for: stage.effect)
                for setting in stage.settings {
                    let address = parameters.first { $0.identifier == setting.identifier }?.address
                    XCTAssertEqual(stored.first { $0.address == address }?.value, setting.value)
                }
            }
        }
    }

    func testEveryChainFitsATrackAndUsesOnlyStandardEffects() {
        XCTAssertGreaterThanOrEqual(VocalChain.allCases.count, 3)
        for chain in VocalChain.allCases {
            XCTAssertFalse(chain.stages.isEmpty)
            XCTAssertLessThanOrEqual(chain.stages.count, Insert.maximumPerTrack)
            XCTAssertTrue(chain.stages.contains { $0.effect == .deEsser }, "\(chain.title) tames sibilance")
            XCTAssertEqual(chain.stages.first?.effect, .equalizer, "\(chain.title) cuts the lows first")
            XCTAssertTrue(chain.stages.first?.settings.contains { $0.identifier == "highpass" } ?? false)
            XCTAssertFalse(chain.title.isEmpty)
            XCTAssertFalse(chain.summary.isEmpty)
        }
        XCTAssertEqual(Set(VocalChain.allCases.map(\.title)).count, VocalChain.allCases.count, "no two names alike")
    }

    /// Touching the displayed position must not jump the other parameter of a linked fader.
    func testStudioChainsOpenAtTheSettingsTheirFadersWrite() throws {
        for chain in [VocalChain.closeSilk, .streetSlap, .wideHook, .dubThrow, .pocketRadio, .midnightHall] {
            let stages = chain.stages
            let inserts = stages.map { Insert(plugin: $0.effect.component, state: $0.state) }
            let strip = try XCTUnwrap(VocalStrip(inserts: inserts))
            for fader in strip.faders {
                let index = try XCTUnwrap(inserts.firstIndex { $0.id == fader.insert })
                let position = try XCTUnwrap(fader.control.position(in: inserts[index]))
                let settings = stages[index].settings
                for setting in fader.control.settings(at: position) {
                    let found = try XCTUnwrap(settings.first { $0.identifier == setting.identifier })
                    XCTAssertEqual(found.value, setting.value, accuracy: 1e-4, "\(chain.title) \(setting.identifier)")
                }
            }
        }
    }

    /// Check the audio that the stored insert settings actually produce. An isolated word
    /// leaves an echo on the left at 300 ms and on the right at 600 ms.
    func testDubDelayRepeatsAcrossTheStereoFieldAt150() throws {
        let delay = try XCTUnwrap(VocalChain.dubThrow.stages.first { $0.effect == .delay })
        for rate in [44_100, 48_000] {
            var impulse = [Float](repeating: 0, count: rate)
            impulse[0] = 0.4
            let (left, right) = try render([delay], input: impulse, rate: rate)
            let first = rate * 3 / 10
            XCTAssertGreaterThan(left[first], 0.07)
            XCTAssertEqual(right[first], 0, accuracy: 1e-6)
            XCTAssertGreaterThan(right[2 * first], 0.004)
            XCTAssertEqual(left[2 * first], 0, accuracy: 1e-6)
        }
    }

    func testStudioChainsRenderDistinctAudioWithHeadroomOnTheSamePhrase() throws {
        let rate = 48_000
        let phrase = (0..<24_000).map { (n: Int) -> Float in
            guard n < 8_000 else { return 0 }
            let t = Double(n) / Double(rate)
            let vowel = 0.18 * sin(2 * Double.pi * 185 * t) + 0.05 * sin(2 * Double.pi * 740 * t)
            let hiss = n < 1_800 ? 0.07 * sin(2 * Double.pi * 7_200 * t) : 0
            return Float(vowel + hiss)
        }
        var previous: [[Float]] = []
        for chain in [VocalChain.closeSilk, .streetSlap, .wideHook, .dubThrow, .pocketRadio, .midnightHall] {
            let (left, right) = try render(chain.stages, input: phrase, rate: rate)
            for channel in [left, right] {
                XCTAssertTrue(channel.allSatisfy { $0.isFinite && abs($0) < 1 }, chain.title)
                XCTAssertGreaterThan(channel.map { abs($0) }.max() ?? 0, 0.02, chain.title)
            }
            for other in previous {
                let difference = zip(left, other).reduce(Float(0)) { $0 + abs($1.0 - $1.1) }
                XCTAssertGreaterThan(difference / Float(left.count), 0.001, chain.title)
            }
            previous.append(left)
        }
    }

    private func render(_ stages: [VocalChain.Stage], input: [Float], rate: Int) throws -> ([Float], [Float]) {
        var left = input, right = input
        for stage in stages {
            let state = try XCTUnwrap(stage.state)
            let kernel = EffectKernel(effect: stage.effect, sampleRate: Double(rate))
            for setting in StandardEffectSettings.values(in: state, for: stage.effect) {
                kernel.setParameter(setting.address, setting.value)
            }
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let a = l.baseAddress, let b = r.baseAddress else { return }
                    for offset in stride(from: 0, to: l.count, by: 256) {
                        kernel.process(left: a + offset, right: b + offset, frames: min(256, l.count - offset))
                    }
                }
            }
        }
        return (left, right)
    }

    func testApplyingIsOneUndoStepThatReplacesTheTracksEffects() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let track = TrackID()
            try store.perform(.addTrack(id: track, name: "Vocal", kind: .audio, index: nil))
            try store.perform(.addInsert(track: track, id: InsertID(), plugin: StandardEffect.chorus.component, index: nil))
            try store.perform(.addInsert(track: track, id: InsertID(), plugin: StandardEffect.delay.component, index: nil))
            for chain in VocalChain.allCases {
                let before = store.project
                let steps = store.undoStack.count
                let current = try XCTUnwrap(store.project.track(track))
                try store.perform(chain.commands(for: current), title: VocalChain.actionTitle)
                XCTAssertEqual(store.undoStack.count, steps + 1)
                XCTAssertEqual(store.undoTitle, VocalChain.actionTitle)
                let inserts = try XCTUnwrap(store.project.track(track)).inserts
                XCTAssertEqual(inserts.map(\.plugin), chain.stages.map(\.effect.component))
                for (insert, stage) in zip(inserts, chain.stages) {
                    XCTAssertEqual(insert.state, stage.state)
                    XCTAssertFalse(insert.isBypassed)
                }
                XCTAssertNoThrow(try store.project.validate())
                store.undo()
                XCTAssertEqual(store.project, before)
            }
        }
    }

    func testAVideoTrackRefusesTheChainAndNothingChanges() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let track = TrackID()
            try store.perform(.addTrack(id: track, name: "Picture", kind: .video, index: nil))
            let before = store.project
            let steps = store.undoStack.count
            let current = try XCTUnwrap(store.project.track(track))
            XCTAssertThrowsError(try store.perform(VocalChain.clean.commands(for: current), title: VocalChain.actionTitle))
            XCTAssertEqual(store.project, before)
            XCTAssertEqual(store.undoStack.count, steps)
        }
    }
}
