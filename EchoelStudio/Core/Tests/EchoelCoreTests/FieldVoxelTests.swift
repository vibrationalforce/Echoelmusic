import Foundation
import XCTest
@testable import EchoelCore

final class FieldVoxelTests: XCTestCase {
    private func tone(_ hz: Double, _ amplitude: Double) -> FieldColourClouds.Input {
        .init(frequencies: SIMD8(repeating: hz), amplitudes: SIMD8(repeating: amplitude), count: 1)
    }

    func testAbsolutePitchAndLevelChooseColumnsWithoutOctaveFolding() {
        let low = FieldColourClouds.targets(tone(20, 1), spanningSpectrum: true)
        let high = FieldColourClouds.targets(tone(20_000, 1), spanningSpectrum: true)
        XCTAssertEqual(low[0], 1)
        XCTAssertEqual(high[11], 1)
        XCTAssertEqual(high[0], 0)
        let a = FieldColourClouds.targets(tone(440, 0.1), spanningSpectrum: true)
        let b = FieldColourClouds.targets(tone(880, 0.1), spanningSpectrum: true)
        XCTAssertNotEqual(a, b)
        XCTAssertLessThan(a.max(), FieldColourClouds.targets(tone(440, 0.5), spanningSpectrum: true).max())
        for bad in [tone(.nan, 1), tone(80, .infinity), tone(40_000, 1), tone(220, 0)] {
            XCTAssertEqual(FieldColourClouds.targets(bad, spanningSpectrum: true), .zero)
        }
    }

    func testSettingsAndLayerInterpolation() throws {
        let full = FieldVoxelMaterial(surface: .copper, mixPercent: 900)
        let zero = FieldVoxelMaterial(surface: .copper, mixPercent: -1)
        let half = FieldVoxelMaterial(surface: .copper, mixPercent: 50)
        XCTAssertEqual(full.mixPercent, 100)
        XCTAssertEqual(zero.mixPercent, 0)
        XCTAssertEqual((full.coefficients + zero.coefficients) / 2, half.coefficients)
        XCTAssertEqual(try JSONDecoder().decode(FieldVoxelMaterial.self, from: JSONEncoder().encode(half)), half)
        XCTAssertEqual(FieldVoxelMaterial(stored: "unknown", percent: nil), FieldVoxelMaterial())
        XCTAssertEqual(FieldLookChoice(primary: .voxel, material: half).listening, [.voxel])
        XCTAssertEqual(FieldLookChoice(primary: .water, partner: .voxel, mix: 0.5).listening, [.water, .voxel])
    }

    func testLiveMotionFreezesAndClearsAfterSilence() {
        var motion = FieldLookMotion()
        let choice = FieldLookChoice(primary: .voxel)
        func step(_ input: FieldColourClouds.Input, still: Bool = false) -> FieldVoxel.Shown {
            motion.step(drawing: choice, from: FieldFrame(), fieldPhase: 0, after: 1.0 / 30,
                        still: still, patternScale: 1, cloudInput: input).onScreen.voxel
        }
        let silence = step(.silence)
        let sound = step(tone(440, 0.4))
        XCTAssertGreaterThan(sound.levels.max(), 0)
        XCTAssertNotEqual(sound.levels, silence.levels)
        for _ in 0..<90 { XCTAssertEqual(step(tone(55, 1), still: true), sound) }
        for _ in 0..<120 { _ = step(.silence) }
        XCTAssertEqual(step(.silence).levels, .zero)
        XCTAssertEqual(FieldShader.LookUniforms.wordCount * 4, MemoryLayout<FieldShader.LookUniforms>.stride)
    }

    func testShotTimeIsSeekableAndFramesHaveMaterialAndDepth() {
        let copper = FieldVoxelMaterial(surface: .copper, mixPercent: 100)
        func shot(_ frame: Int, _ material: FieldVoxelMaterial = .init()) -> FieldVoxel.Shown {
            FieldVoxel.studioFrame(seed: 123, frame: frame, fps: 24, material: material).voxel
        }
        let first = shot(30), second = shot(60), warm = shot(30, copper)
        XCTAssertEqual(first, shot(30))
        XCTAssertEqual(first, FieldVoxel.studioFrame(seed: 123, frame: 60, fps: 48, material: .init()).voxel)
        XCTAssertNotEqual(first.levels, second.levels)
        XCTAssertEqual(first.levels, warm.levels)
        XCTAssertNotEqual(first, warm)
        for aspect in [9.0 / 16, 1, 16.0 / 9] {
            var changes = 0, bright = 0
            for y in 0..<60 {
                for x in 0..<60 {
                    func rgb(_ shown: FieldVoxel.Shown) -> ToneLight.RGB {
                        FieldVoxel.colour(u: Double(x) / 60, v: Double(y) / 60, aspect: aspect, shown: shown)
                    }
                    let pixel = rgb(first)
                    if pixel.peak > 0.12 { bright += 1 }
                    if pixel != rgb(warm) { changes += 1 }
                    XCTAssertTrue((0...1).contains(pixel.luminance))
                }
            }
            XCTAssertGreaterThan(changes, 110)
            XCTAssertGreaterThan(bright, 100)
        }
    }

    func testLiveAccentsReachTheGPUOnlyWithCurrentInputAndNeverEnterTheFilm() {
        let local = FieldFrame(pulse: 0.5, breath: 1)
        var clock = FieldMotion()
        let field = clock.step(local, after: 1, still: false, patternScale: 1)
        let active = FieldVoxelBody(frame: local, shown: field, still: false)
        var motion = FieldLookMotion()
        func sent(_ body: FieldVoxelBody) -> FieldShader.LookUniforms {
            let shown = motion.step(primary: .voxel, partner: nil, mix: 0, hertz: nil,
                                    drive: 0, tonicHz: 440, fieldPhase: 0, after: 1.0 / 60,
                                    still: false, patternScale: 1, body: body)
            return FieldShader.LookUniforms(shown.onScreen)
        }
        let first = sent(active)
        XCTAssertEqual(first.accent, 1, accuracy: 1e-5)
        XCTAssertEqual(first.phase, 0.7, accuracy: 1e-5)
        let revoked = sent(.init(frame: .init(), shown: field, still: false))
        XCTAssertEqual(revoked.phase, 0)
        XCTAssertEqual(revoked.accent, 0)
        let film = motion.step(drawing: .init(primary: .voxel), from: local, fieldPhase: 0,
                               after: 1.0 / 30, still: false, patternScale: 1)
        XCTAssertEqual(film.voxel.accent, 0)
        XCTAssertEqual(film.voxel.phase, 0)
    }

    func testInactiveVoxelDoesNotReplaceCloudsOrLeakIntoOtherLooks() {
        var motion = FieldLookMotion()
        func draw(_ choice: FieldLookChoice) -> FieldLookMotion.Shown {
            motion.step(drawing: choice, from: FieldFrame(), fieldPhase: 0, after: 0.1, still: false,
                        patternScale: 1, cloudInput: tone(440, 0.5)).onScreen
        }
        let clouds = draw(.init(primary: .colourClouds, partner: .voxel, mix: 1))
        XCTAssertFalse(clouds.isBlending)
        XCTAssertEqual(FieldShader.LookUniforms(clouds).band9, clouds.clouds.weights[9])
        XCTAssertGreaterThan(clouds.clouds.weights[9], 0)
        for _ in 0..<90 { _ = draw(.init(primary: .voxel)) }
        let live = draw(.init(primary: .voxel))
        XCTAssertGreaterThan(FieldShader.LookUniforms(live).band5, 0)
        for _ in 0..<90 { _ = draw(.init(primary: .rings)) }
        let reset = draw(.init(primary: .rings))
        XCTAssertEqual(reset.voxel, .init())
        XCTAssertEqual(FieldShader.LookUniforms(reset).band5, 0)
    }
}
