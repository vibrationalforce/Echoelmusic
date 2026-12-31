import EchoelCore
import Foundation
import XCTest
@testable import EchoelEngine

/// A guest's start that waits for the host's bar line, heard through the engine: silent until the bar,
/// and silent for good when Stop came first. The run without a Stop is the control: the same song and
/// the same wait do sound.
final class JamWaitingStartTests: XCTestCase {
    private let rate = 48_000.0

    private func song() throws -> Project {
        var project = Project(tempo: 100.25)
        let track = TrackID(), clip = ClipID(), bar = MusicalTime.ticksPerBar(.common)
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: track, id: clip, name: "C", length: 4 * bar).apply(to: &project)
        let notes = (0..<16).map { Note(pitch: 60, velocity: 110, start: Tick($0) * bar / 4, length: bar / 8) }
        try Command.addNotes(clip, notes).apply(to: &project)
        try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        return project
    }

    /// Five seconds of one phone from the host's word on. Returns when it was first heard and when its
    /// start was due, both on the phone's clock.
    private func listen(stopAt: Double?) throws -> (heard: Double?, due: Double) {
        let project = try song()
        let core = EngineCore(sampleRate: rate)
        core.setClickEnabled(false)
        var slots = SlotAssigner(capacity: core.slotCapacity)
        slots.update(for: project)
        core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: project), project: project, slots: slots.slots,
                                    sampleRate: rate, generation: 1))
        var follower = JamFollower()
        follower.joined(at: 0)
        for n in 0..<JamClockEstimate.minimumSamples {
            let asked = 0.1 * Double(n + 1)
            follower.received(JamPong(id: UInt32(n), guestSentAt: asked, hostReceivedAt: asked + 0.005,
                                      hostSentAt: asked + 0.005), at: asked + 0.010)
        }
        let word = JamState(tempo: 100.25, signature: TimeSignature(4, 4), isPlaying: true, anchorTick: 0, anchorTime: 10)
        guard case .start(let start) = follower.received(word, at: 10.05, playing: false) else {
            XCTFail("the host plays: a start is planned")
            return (nil, 0)
        }
        let block = 256
        var left = [Float](repeating: 0, count: block), right = left
        var heard: Double?, playing = false, stopped = false
        for index in 0..<Int(5 * rate) / block {
            let now = 10.05 + Double(index * block) / rate
            if let stopAt, now >= stopAt, !stopped {
                stopped = true
                follower.sitOut()
            }
            if !playing, follower.phase == .starting, now >= start.localTime {
                core.seek(toSample: TimeConversion(tempoMap: project.tempoMap, sampleRate: rate).sample(at: start.songTick(loop: nil)))
                core.play()
                playing = true
                follower.started(true)
            }
            if index % 24 == 0, case .start = follower.check(at: now, playing: playing) { XCTFail("a second start") }
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    core.render(frameCount: block, left: lp, right: rp)
                }
            }
            if heard == nil, let first = left.firstIndex(where: { Swift.abs($0) > 1e-4 }) { heard = now + Double(first) / rate }
        }
        return (heard, start.localTime)
    }

    func testAWaitingStartIsSilentUntilItsBarAndAStopBeforeItKeepsItSilent() throws {
        let control = try listen(stopAt: nil)
        let heard = try XCTUnwrap(control.heard, "the control run must sound, or silence after Stop proves nothing")
        XCTAssertGreaterThanOrEqual(heard, control.due, "nothing sounds before the bar line")
        XCTAssertLessThan(heard, control.due + 0.03)
        XCTAssertGreaterThan(control.due, 11, "there is a wait to stop in")
        for early in [10.1, 11, control.due - 0.01] {
            XCTAssertNil(try listen(stopAt: early).heard, "stopped at \(early)")
        }
    }
}
