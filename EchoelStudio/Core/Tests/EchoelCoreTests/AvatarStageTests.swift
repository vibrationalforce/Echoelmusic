import Foundation
import XCTest
@testable import EchoelCore

final class AvatarStageTests: XCTestCase {
    func testOffByDefaultAndPresetRoundTrip() throws {
        var stage = AvatarStage()
        let moment = AvatarStage.Moment(progress: 0.1, beat: 0.125, level: 1)
        XCTAssertTrue(AvatarScene.paths(for: stage, at: moment).isEmpty)
        stage.enabled = true
        stage.concept = "Breakwater"
        stage.performer = .prism
        stage.shots[1].note = "Follow the wave"
        stage.arrange(.solo)
        stage.shots[3].take = .c
        let recalled = try JSONDecoder().decode(AvatarStage.self, from: JSONEncoder().encode(stage))
        XCTAssertEqual(recalled, stage)
        XCTAssertEqual(recalled.shots[1].note, "Follow the wave")
        XCTAssertEqual(recalled.performer, .prism)
        XCTAssertTrue(stage.isValid)
        stage.shots.removeLast()
        XCTAssertFalse(stage.isValid)
        XCTAssertTrue(AvatarScene.paths(for: stage, at: moment).isEmpty)
        stage.arrange(.arrival)
        stage.strength = .max
        XCTAssertFalse(stage.isValid)
        stage.strength = 100
        stage.concept = String(repeating: "a", count: 161)
        XCTAssertFalse(stage.isValid)
        stage.concept = ""
        stage.shots[0].note = String(repeating: "a", count: 65)
        XCTAssertFalse(stage.isValid)
    }

    func testRampedTempoMeterChangeAndNonzeroOrigin() {
        var song = Project(tempo: 146)
        song.tempoChanges = [.init(tick: 11520, bpm: 73, curve: .linear)]
        song.timeSignatureChanges = [.init(tick: 11520, signature: TimeSignature(5, 8))]
        let meter = song.meterMap, map = song.tempoMap
        let clock = AvatarStage.Clock(startBar: 1, endBar: 9)
        for i in 0...4 {
            let tick = meter.tick(ofBar: Int64(i * 2 + 1))
            let time = map.seconds(at: tick)
            let frame = FieldFrame.at(tick: map.position(atSeconds: time), meter: meter, context: song.context,
                                      level: 0, pulse: nil, hrv: nil, coherence: nil, isPlaying: true)
            let phase = clock.progress(at: frame.bars)
            XCTAssertEqual(phase, Double(i) / 4, accuracy: 1e-6)
            XCTAssertEqual(AvatarStage.Moment(progress: phase, beat: 0, level: 1).index, min(i, 3))
        }
        let tiny = AvatarStage.Clock(startBar: 0.1, endBar: 0.3)
        XCTAssertEqual(tiny.progress(at: 0.2), 0.5, accuracy: 1e-9)
        XCTAssertEqual(tiny.progress(at: .nan), 0)
    }

    func testFramesSeekExactlyAndReactToMixMovementCameraAndTakes() {
        var stage = AvatarStage()
        stage.enabled = true
        let still = AvatarStage.Moment(progress: 0.13, beat: 0, level: 0)
        let a = AvatarScene.paths(for: stage, at: still)
        XCTAssertFalse(a.isEmpty)
        XCTAssertNotEqual(a, AvatarScene.paths(for: stage, at: .init(progress: 0.13, beat: 0, level: 1)))
        XCTAssertNotEqual(a, AvatarScene.paths(for: stage, at: .init(progress: 0.13, beat: 0.5, level: 0)))
        XCTAssertEqual(a, AvatarScene.paths(for: stage, at: still))
        for take in [AvatarStage.Take.b, .c] {
            stage.shots[0].take = take
            XCTAssertNotEqual(a, AvatarScene.paths(for: stage, at: still))
        }
        stage.shots[0].take = .a
        stage.shots[0].camera = .portrait
        XCTAssertNotEqual(a, AvatarScene.paths(for: stage, at: still))
        stage.shots[0].camera = .wide
        stage.shots[0].move = .conduct
        XCTAssertNotEqual(a, AvatarScene.paths(for: stage, at: still))
    }

    func testSuggestedEditChangesOnlyTakesAndStaysStable() {
        var stage = AvatarStage()
        stage.enabled = true
        stage.concept = "Lighthouse"
        stage.shots[3].note = "Follow"
        for shape in [VideoExportPlan.Shape.vertical, .landscape, .square, .portrait] {
            let cut = AvatarScene.suggestedCut(stage, shape: shape)
            XCTAssertTrue(cut.isValid)
            XCTAssertEqual(AvatarScene.suggestedCut(cut, shape: shape), cut)
            XCTAssertGreaterThan(Set(cut.shots.map(\.take)).count, 1)
            var restored = cut
            for i in restored.shots.indices { restored.shots[i].take = .a }
            XCTAssertEqual(restored, stage)
        }
        stage.shots.removeAll()
        XCTAssertEqual(AvatarScene.suggestedCut(stage, shape: .vertical), stage)
    }

    func testEveryPerformerArcAndTakeProducesFiniteBoundedPaths() {
        var stage = AvatarStage()
        stage.enabled = true
        stage.strength = 100
        for arc in AvatarStage.Arc.allCases {
            stage.arrange(arc)
            for performer in AvatarStage.Performer.allCases {
                stage.performer = performer
                for take in AvatarStage.Take.allCases {
                    for i in stage.shots.indices { stage.shots[i].take = take }
                    for t in [0.0, 0.2499, 0.25, 0.5, 0.75, 1, .nan, .infinity] {
                        let time = AvatarStage.Moment(progress: t, beat: .infinity, level: .nan, bars: .nan)
                        let paths = AvatarScene.paths(for: stage, at: time)
                        XCTAssertTrue((1...400).contains(paths.count))
                        XCTAssertTrue(paths.allSatisfy { p in
                            p.points.count >= 2 && p.points.count <= 100 && (0...1).contains(p.alpha)
                                && p.points.allSatisfy { abs($0.x) < 5000 && abs($0.y) < 5000 }
                        })
                    }
                }
            }
        }
    }
}
