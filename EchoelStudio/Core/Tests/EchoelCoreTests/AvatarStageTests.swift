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

    func testLocalDirectionIsDeterministicAndKeepsTheArtistsData() throws {
        var stage = AvatarStage()
        XCTAssertTrue(stage.shortPlans().isEmpty)
        stage.enabled = true
        stage.concept = "Flight Home"
        stage.performer = .stack
        stage.shots[2].note = "Leave this here"
        stage.shots[2].track = .init(target: .camera, frames: 96, keys: [[0, 0, 0], [95, 10_000, 900]])
        let plans = stage.shortPlans()
        XCTAssertEqual(plans, stage.shortPlans())
        XCTAssertEqual(plans.map(\.name), ["Flut", "Signal", "Drift"])
        XCTAssertEqual(plans.map(\.difference), [22, 20, 17])
        XCTAssertEqual(Set(plans.map { $0.stage.shots }).count, 3)
        for plan in plans {
            XCTAssertTrue(plan.stage.isValid)
            XCTAssertEqual(plan.stage.concept, stage.concept)
            XCTAssertEqual(plan.stage.performer, .stack)
            XCTAssertEqual(plan.stage.shots.map(\.note), stage.shots.map(\.note))
            XCTAssertEqual(plan.stage.shots.map(\.track), stage.shots.map(\.track))
            let repeated = try XCTUnwrap(plan.stage.shortPlans().first { $0.name == plan.name })
            XCTAssertNotEqual(repeated.stage.shots.map(\.move), plan.stage.shots.map(\.move))
        }
        let first = try XCTUnwrap(plans.first).stage
        XCTAssertEqual(first.shots.map(\.move), [.conduct, .rise, .sway, .step])
        XCTAssertEqual(first.shots.map(\.camera), [.push, .portrait, .wide, .arc])
        XCTAssertEqual(first.shots.map(\.prop), [.halo, .ribbons, .none, .moons])
        XCTAssertEqual(first.shots.map(\.take), [.c, .a, .b, .a])
        stage.shots.removeLast()
        XCTAssertTrue(stage.shortPlans().isEmpty)
    }

    func testReviewSliderRoundTripsEveryFrameAtUnevenCuts() throws {
        var guide = MotionGuide()
        XCTAssertNil(guide.reviewFrame(for: -1, fraction: 0))
        XCTAssertNil(guide.reviewFrame(for: 4, fraction: 0))
        XCTAssertNil(guide.reviewFrame(for: 0, fraction: .nan))
        for bars in [4, 8, 16] {
            guide.bars = bars
            for bpm in [40, 111, 150, 239, 240] {
                guide.bpm = bpm
                for i in 0..<4 {
                    let span = guide.frames(for: i)
                    for n in span {
                        let f = Double(n - span.lowerBound) / Double(span.count - 1)
                        let frame = try XCTUnwrap(guide.reviewFrame(for: i, fraction: f))
                        XCTAssertEqual(frame, n)
                        XCTAssertEqual(guide.moment(at: frame).index, i)
                    }
                }
            }
        }
    }

    func testStackMotionBridgeAndOrbitStayIndependent() throws {
        let wire = """
        {"kind":"echoel.motion.v1","bpm":150,"bars":8,"fps":30,"aspect":"9:16","quality":"hd","performer":"stack","strength":78,
         "shots":[{"move":"conduct","camera":"push","prop":"halo","take":"c"},
                  {"move":"rise","camera":"portrait","prop":"ribbons","take":"a"},
                  {"move":"sway","camera":"wide","prop":"none","take":"b"},
                  {"move":"step","camera":"arc","prop":"moons","take":"a"}]}
        """
        let plan = try MotionGuide.read(Data(wire.utf8))
        var local = MotionGuide()
        local.stage.performer = .stack
        local.stage.concept = "Flight Home"
        local.quality = .hd
        local.stage = try XCTUnwrap(local.stage.shortPlans().first).stage
        XCTAssertEqual(try local.encoded(), try plan.encoded())
        XCTAssertEqual(plan.frameCount, 384)
        var original = plan
        original.stage.performer = .tide
        for i in 0..<4 {
            XCTAssertNotEqual(original.cacheKey(for: i), plan.cacheKey(for: i))
            let time = plan.moment(at: i * 96 + 32)
            let reference = AvatarScene.paths(for: plan.stage, at: time)
            XCTAssertNotEqual(reference, AvatarScene.paths(for: original.stage, at: time))
            let left = AvatarScene.inspection(plan.stage, at: time, degrees: -70)
            let right = AvatarScene.inspection(plan.stage, at: time, degrees: 70)
            XCTAssertFalse(left.isEmpty)
            XCTAssertNotEqual(left, right)
            XCTAssertEqual(right, AvatarScene.inspection(plan.stage, at: time, degrees: 900))
            XCTAssertTrue(AvatarScene.inspection(plan.stage, at: time, degrees: .nan).isEmpty)
            XCTAssertEqual(reference, AvatarScene.paths(for: plan.stage, at: time))
        }
        XCTAssertEqual(try MotionGuide.read(plan.encoded()), plan)
    }

    func testStackReviewKeepsTrackedPlanAndBoundariesPrivate() throws {
        var guide = MotionGuide()
        guide.bpm = 111
        guide.stage.performer = .stack
        let span = guide.frames(for: 2)
        guide.stage.shots[2].track = .init(target: .camera, frames: span.count,
                                          keys: [[0, 0, 0], [span.count - 1, 1000, 3000]])
        guide.stage.concept = "Hafen"
        guide.stage.shots[2].note = "private staging"
        let initial = guide
        let proposals = guide.stage.shortPlans()
        XCTAssertEqual(proposals.count, 3)
        XCTAssertEqual(guide, initial)
        for proposal in proposals {
            var next = guide
            next.stage = proposal.stage
            XCTAssertEqual(next.reviewFrame(for: 2, fraction: -0.5), span.lowerBound)
            XCTAssertEqual(next.reviewFrame(for: 2, fraction: 1.5), span.upperBound - 1)
            let raw = try next.encoded()
            let text = String(decoding: raw, as: UTF8.self)
            XCTAssertFalse(text.contains("private staging"))
            XCTAssertFalse(text.contains("Hafen"))
            let loaded = try MotionGuide.read(raw)
            XCTAssertEqual(loaded.stage.performer, .stack)
            XCTAssertEqual(loaded.stage.shots[2].track, initial.stage.shots[2].track)
            XCTAssertEqual(try loaded.encoded(), raw)
            XCTAssertThrowsError(try MotionGuide.read(Data(text.replacingOccurrences(
                of: "\"stack\"", with: "\"stack\",\"performer\":\"stack\"").utf8)))
        }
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

    func testStackKeepsMovingFacesOutOfSaturatedRed() throws {
        var guide = MotionGuide()
        guide.stage.performer = .stack
        guide.stage.concept = "Flight Home"
        let plans = guide.stage.shortPlans()
        XCTAssertEqual(plans.count, 3)
        var colors = Set<Int>()
        for proposal in plans {
            var next = guide
            next.stage = proposal.stage
            for index in next.stage.shots.indices {
                let cut = next.frames(for: index)
                for frame in [cut.lowerBound, cut.lowerBound + cut.count / 2, cut.upperBound - 1] {
                    let paths = AvatarScene.paths(for: next.stage, at: next.moment(at: frame))
                    XCTAssertFalse(paths.isEmpty)
                    for path in paths { colors.insert(path.rgb) }
                }
            }
        }
        // Keep distinct outlines, body tones, warm slices and highlights.
        XCTAssertGreaterThanOrEqual(colors.count, 9)
        var peak = 0.0
        for color in colors {
            let r = Double((color >> 16) & 255) / 255
            let g = Double((color >> 8) & 255) / 255
            let b = Double(color & 255) / 255
            XCTAssertEqual(VideoFlashLimit.redSignal(red: r, green: g, blue: b), 0)
            peak = max(peak, VideoFlashLimit.luminance(red: r, green: g, blue: b))
        }
        XCTAssertGreaterThan(peak, 0.25)
        XCTAssertLessThan(peak, 0.45)
    }
}
