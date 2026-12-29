import XCTest
@testable import EchoelCore

final class FieldVoxelBodyTests: XCTestCase {
    func testPulseFollowsTheExistingHeartClockInsteadOfTheSongBeat() {
        var motion = FieldMotion()
        // A normalized 0.125 is 60 bpm. Give the rate two seconds to reach one turn per second.
        let frame = FieldFrame(beatPhase: 0.7, level: 1, pulse: 0.125, isPlaying: true)
        _ = motion.step(frame, after: 2, still: false, patternScale: 1)
        for expected in [0.5, 1.0, 0.5, 0.0] {
            let shown = motion.step(frame, after: 0.25, still: false, patternScale: 1)
            let body = FieldVoxelBody(frame: frame, shown: shown, still: false)
            XCTAssertEqual(body.pulse, expected, accuracy: 1e-12)
            XCTAssertEqual(body.breath, 0)
        }
    }

    func testBreathIsCentredAndFollowsTheGlideWhileMeasured() {
        var motion = FieldMotion()
        let empty = FieldFrame(breath: 0)
        let first = motion.step(empty, after: 0, still: false, patternScale: 1)
        XCTAssertEqual(FieldVoxelBody(frame: empty, shown: first, still: false).breath, -1)
        let full = FieldFrame(breath: 1)
        let shown = motion.step(full, after: 0.1, still: false, patternScale: 1)
        let body = FieldVoxelBody(frame: full, shown: shown, still: false)
        XCTAssertEqual(body.breath, 2 * shown.breath - 1, accuracy: 1e-12)
        XCTAssertLessThan(body.breath, 0)
        XCTAssertEqual(body.pulse, 0)
        let lost = motion.step(FieldFrame(), after: 0.01, still: false, patternScale: 1)
        XCTAssertNotEqual(lost.breath, 0.5)
        XCTAssertEqual(FieldVoxelBody(frame: FieldFrame(), shown: lost, still: false), .neutral)
    }

    func testSharingRevocationCutsBothSignalsEvenWithAStaleShownFrame() {
        let local = FieldFrame(pulse: 0.5, breath: 1)
        func stream(_ consent: BioEgressPolicy.Consent) -> FieldFrame {
            local.leavingDevice { source in
                guard BioEgressPolicy.allowsLeaving(of: source, consent: consent) else { return nil }
                switch source {
                case .heartRate: return local.pulse
                case .breath: return local.breath
                default: return nil
                }
            }
        }
        var motion = FieldMotion()
        let shared = stream(.init(sharesBody: true))
        let shown = motion.step(shared, after: 1, still: false, patternScale: 1)
        let live = FieldVoxelBody(frame: shared, shown: shown, still: false)
        XCTAssertEqual(live.breath, 1)
        XCTAssertEqual(live.pulse, 1, accuracy: 1e-12)
        XCTAssertEqual(FieldVoxelBody(frame: shared, shown: shown, still: true), .neutral)
        let revoked = stream(.off)
        XCTAssertEqual(FieldVoxelBody(frame: revoked, shown: shown, still: false), .neutral)
        let next = motion.step(revoked, after: 1.0 / 30, still: false, patternScale: 1)
        XCTAssertEqual(FieldVoxelBody(frame: revoked, shown: next, still: false), .neutral)
    }

    func testMusicAloneCannotCreateEitherSignal() {
        var motion = FieldMotion()
        let frame = FieldFrame(beatPhase: 0.5, barPhase: 0.2, level: 1, isPlaying: true)
        let shown = motion.step(frame, after: 1, still: false, patternScale: 1)
        XCTAssertEqual(FieldVoxelBody(frame: frame, shown: shown, still: false), .neutral)
    }

    func testInvalidMeasurementsAndInvalidMotionFailClosedPerSignal() {
        let frame = FieldFrame(pulse: 0.5, breath: 1)
        var motion = FieldMotion()
        let shown = motion.step(frame, after: 1, still: false, patternScale: 1)
        for bad in [Double.nan, .infinity, -.infinity, -0.01, 1.01] {
            var invalid = frame
            invalid.breath = bad
            let onlyPulse = FieldVoxelBody(frame: invalid, shown: shown, still: false)
            XCTAssertEqual(onlyPulse.breath, 0)
            XCTAssertEqual(onlyPulse.pulse, 1, accuracy: 1e-12)
            invalid.pulse = bad
            XCTAssertEqual(FieldVoxelBody(frame: invalid, shown: shown, still: false), .neutral)
            var stale = shown
            stale.pulsePhase = bad
            let onlyBreath = FieldVoxelBody(frame: frame, shown: stale, still: false)
            XCTAssertEqual(onlyBreath.pulse, 0)
            XCTAssertEqual(onlyBreath.breath, 1)
            stale.breath = bad
            XCTAssertEqual(FieldVoxelBody(frame: frame, shown: stale, still: false), .neutral)
        }
        var inactive = shown
        inactive.hasPulse = false
        XCTAssertEqual(FieldVoxelBody(frame: frame, shown: inactive, still: false).pulse, 0)
    }
}
