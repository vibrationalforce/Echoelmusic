import XCTest
import Foundation
@testable import EchoelCore

final class MotionGuideTests: XCTestCase {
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
