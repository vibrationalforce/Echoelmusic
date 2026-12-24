import XCTest
import Foundation
@testable import EchoelCore

final class MotionGuideTests: XCTestCase {
    private let tracked = """
    {"kind":"echoel.motion.v2","bpm":150,"bars":8,"fps":30,"aspect":"9:16","quality":"preview","performer":"tide","strength":78,
     "shots":[{"move":"sway","camera":"wide","prop":"halo","take":"a","track":null},
              {"move":"step","camera":"arc","prop":"ribbons","take":"a","track":{"target":"camera","frames":96,"keys":[[0,1000,5000],[48,7500,5000],[95,1000,5000]]}},
              {"move":"conduct","camera":"portrait","prop":"moons","take":"a","track":null},
              {"move":"rise","camera":"push","prop":"halo","take":"a","track":null}]}
    """

    func testImportedTrackMovesOnlyOneShotAndLeavesNoSourceData() throws {
        let baseline = MotionGuide()
        var plan = try MotionGuide.read(Data(tracked.utf8))
        let path = try XCTUnwrap(plan.stage.shots[1].track)
        XCTAssertEqual(path.displacement(at: 0), .zero)
        XCTAssertEqual(path.displacement(at: 0.25).x, 0.325, accuracy: 1e-10)
        XCTAssertEqual(path.displacement(at: 0.5).x, 0.65, accuracy: 1e-10)
        XCTAssertEqual(path.displacement(at: 1), .zero)
        XCTAssertEqual(path.displacement(at: .nan), .zero)
        for i in 0..<4 {
            XCTAssertEqual(plan.cacheKey(for: i) == baseline.cacheKey(for: i), i != 1)
            let frame = plan.moment(at: i * 96 + 48)
            let base = AvatarScene.paths(for: baseline.stage, at: frame)
            let moved = AvatarScene.paths(for: plan.stage, at: frame)
            XCTAssertEqual(base.count, moved.count)
            for (p, q) in zip(base, moved) {
                let old = try XCTUnwrap(p.points.first), new = try XCTUnwrap(q.points.first)
                XCTAssertEqual(new.x - old.x, i == 1 ? -64.896 : 0, accuracy: 1e-8)
                XCTAssertEqual(new.y, old.y, accuracy: 1e-8)
            }
        }
        let raw = try plan.encoded()
        XCTAssertEqual(try MotionGuide.read(raw), plan)
        plan.stage.shots[0].note = "private"
        plan.stage.concept = "local"
        XCTAssertEqual(try plan.encoded(), raw)
        plan.stage.shots[1].track = nil
        XCTAssertEqual(try plan.encoded(), try baseline.encoded())
    }

    func testTrackRejectsCorruptOrStaleCoordinates() throws {
        for (old, new) in [
            ("\"track\":null", "\"track\":null,\"track\":null"),
            (",\"track\":null", ""), ("\"frames\":96", "\"frames\":96,\"frames\":96"),
            ("\"frames\":96", "\"frames\":96,\"source\":0"), ("\"frames\":96", "\"frames\":95"),
            ("\"target\":\"camera\"", "\"target\":\"unknown\""), ("v2", "v1"),
            ("[0,1000,", "[1,1000,"), ("[95,1000,", "[94,1000,"),
            ("[48,7500,", "[0,7500,"), ("[48,7500,", "[48,10001,"),
            ("[48,7500,", "[48,-1,"), ("[48,7500,", "[48,7500.1,"),
            ("[48,7500,", "[48,75e2,"), ("[48,7500,", "[48,7500.0,"),
            ("[48,7500,", "[48,"), ("[48,7500,", "[48,0,7500,"),
            ("[48,7500,", "[48,true,"), ("\"bpm\":150", "\"bpm\":111")
        ] {
            let bad = tracked.replacingOccurrences(of: old, with: new)
            XCTAssertNotEqual(bad, tracked)
            XCTAssertThrowsError(try MotionGuide.read(Data(bad.utf8)), new)
        }
        XCTAssertThrowsError(try MotionGuide.read(Data((tracked + String(repeating: " ", count: 16_384)).utf8)))
        var plan = try MotionGuide.read(Data(tracked.utf8))
        plan.bpm = 112
        XCTAssertFalse(plan.isValid)
        XCTAssertThrowsError(try plan.encoded())
        let legacy = String(decoding: try MotionGuide().encoded(), as: UTF8.self)
        XCTAssertThrowsError(try MotionGuide.read(Data((legacy + String(repeating: " ", count: 8192)).utf8)))
    }

    func testTrackBoundsAndAllTargets() throws {
        var plan = MotionGuide()
        plan.bpm = 40
        plan.bars = 16
        for i in 0..<4 {
            let target = AvatarStage.Track.Target.allCases[i % 3]
            let keys = (0..<128).map { [$0 * 719 / 127, 10_000, 10_000] }
            plan.stage.shots[i].track = .init(target: target, frames: 720, keys: keys)
        }
        let raw = try plan.encoded()
        XCTAssertLessThanOrEqual(raw.count, MotionGuide.byteLimit)
        XCTAssertEqual(try MotionGuide.read(raw), plan)
        let tooMany = (0..<129).map { [$0 * 719 / 128, 0, 0] }
        plan.stage.shots[0].track = .init(target: .body, frames: 720, keys: tooMany)
        XCTAssertThrowsError(try plan.encoded())
        for target in AvatarStage.Track.Target.allCases {
            var g = MotionGuide()
            let path = AvatarStage.Track(target: target, frames: 96, keys: [[0, 0, 10000], [95, 10000, 0]])
            for i in 0..<4 { g.stage.shots[i].track = path }
            let loaded = try JSONDecoder().decode(AvatarStage.self, from: JSONEncoder().encode(g.stage))
            XCTAssertEqual(loaded, g.stage)
            for frame in [0, 95, 191, 287, 383] {
                let m = g.moment(at: frame)
                let rendered = AvatarScene.paths(for: loaded, at: m)
                XCTAssertEqual(rendered == AvatarScene.paths(for: MotionGuide().stage, at: m), frame == 0)
                XCTAssertTrue(rendered.allSatisfy { p in
                    p.points.allSatisfy { abs($0.x) < 5000 && abs($0.y) < 5000 }
                })
            }
            var muted = MotionGuide()
            muted.stage.strength = 0
            g.stage.strength = 0
            let at = g.moment(at: 95)
            XCTAssertEqual(AvatarScene.paths(for: g.stage, at: at), AvatarScene.paths(for: muted.stage, at: at))
        }
    }

    func testImportFromWebAndPrivacy() throws {
        let wire = """
        {"kind":"echoel.motion.v1","bpm":150,"bars":8,"fps":30,"aspect":"9:16","quality":"preview","performer":"tide","strength":78,"shots":[{"move":"sway","camera":"wide","prop":"halo","take":"a"},{"move":"step","camera":"arc","prop":"ribbons","take":"a"},{"move":"conduct","camera":"portrait","prop":"moons","take":"a"},{"move":"rise","camera":"push","prop":"halo","take":"a"}]}
        """
        var guide = try MotionGuide.read(Data(wire.utf8))
        XCTAssertEqual(guide, MotionGuide())
        let raw = try guide.encoded()
        guide.stage.concept = "Private"
        guide.stage.shots[2].note = "Personal"
        XCTAssertEqual(try guide.encoded(), raw)
        XCTAssertEqual(try MotionGuide.read(raw), MotionGuide())
        for (old, new) in [("150", "39"), ("150", "241"), ("150", "true"), ("150", "150,\"bpm\":150"),
                           ("150", "150,\"url\":5"), ("30", "60"), ("9:16", "1:1"), ("preview", "paid"),
                           ("tide", "unknown"), ("78", "101"), ("rise", "fetch"), ("motion.v1", "motion.v2")] {
            let input = wire.replacingOccurrences(of: old, with: new)
            XCTAssertThrowsError(try MotionGuide.read(Data(input.utf8)))
        }
        XCTAssertThrowsError(try MotionGuide.read(Data(repeating: 32, count: 8193)))
    }

    func testAllCutsUseAbsoluteTime() {
        var plan = MotionGuide()
        XCTAssertEqual(plan.frameCount, 384)
        XCTAssertEqual(plan.frames(for: 2), 192..<288)
        for bpm in 40...240 {
            plan.bpm = bpm
            for bars in [4, 8, 16] {
                plan.bars = bars
                var cursor = 0
                for i in 0..<4 {
                    let range = plan.frames(for: i)
                    XCTAssertEqual(cursor, range.lowerBound)
                    XCTAssertEqual(plan.moment(at: cursor).index, i)
                    XCTAssertEqual(plan.moment(at: range.upperBound - 1).index, i)
                    cursor = range.upperBound
                    XCTAssertEqual(cursor, Int((Double(i + 1) * Double(bars) * 1800 / Double(bpm)).rounded()))
                }
                XCTAssertEqual(cursor, plan.frameCount)
            }
        }
        plan.bpm = .max
        XCTAssertEqual(plan.frameCount, 0)
        XCTAssertTrue(plan.frames(for: .max).isEmpty)
        XCTAssertThrowsError(try plan.encoded())
    }

    func testReplaceOnlyOneShot() throws {
        let source = MotionGuide()
        var revision = source
        revision.stage.shots[1].take = .b
        revision.stage.shots[0].note = "Local"
        for i in 0..<4 {
            XCTAssertEqual(source.cacheKey(for: i) == revision.cacheKey(for: i), i != 1)
            let moment = source.moment(at: source.frames(for: i).lowerBound)
            XCTAssertEqual(AvatarScene.paths(for: source.stage, at: moment) ==
                           AvatarScene.paths(for: revision.stage, at: moment), i != 1)
        }
        revision.quality = .uhd
        XCTAssertEqual(revision.height, 3840)
        revision.aspect = .landscape
        XCTAssertEqual(revision.height, 2160)
        for i in 0..<4 { XCTAssertNotEqual(source.cacheKey(for: i), revision.cacheKey(for: i)) }
    }

    func testLiveMonitorNeverChangesExport() throws {
        let plan = MotionGuide()
        let frame = plan.moment(at: 47)
        let local = frame.rehearsal(pulse: 1, breath: 1)
        XCTAssertEqual(local.cameraScale, 1.06, accuracy: 1e-10)
        XCTAssertEqual(frame.rehearsal(pulse: .nan, breath: nil), frame)
        XCTAssertNotEqual(AvatarScene.paths(for: plan.stage, at: frame), AvatarScene.paths(for: plan.stage, at: local))
        XCTAssertEqual(plan.moment(at: 47), frame)
        XCTAssertEqual(try MotionGuide.read(plan.encoded()), plan)
    }
}
