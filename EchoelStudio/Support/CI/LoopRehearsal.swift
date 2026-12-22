import EchoelCore
import EchoelEngine
import Foundation

/// Render two hours of music offline. Exercise the app's real report consumer together
/// with the engine. This measures neither hardware deadlines nor USB recording.
@main
struct LoopRehearsal {
    private struct Lane {
        let id: TrackID
        let slot: Int
        let praia: ClipID
        let brisa: ClipID
    }

    @MainActor static func main() throws {
        let song = try BossaNovaSession.project()
        let core = EngineCore(sampleRate: 48_000)
        var slots = SlotAssigner(capacity: core.slotCapacity)
        slots.update(for: song)
        let state = SessionState()
        core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: song), project: song,
                                    slots: slots.slots, sampleRate: 48_000, generation: 1))
        core.setClickEnabled(false)
        core.setLoop(0..<(16 * MusicalTime.ticksPerQuarter))
        let lanes = song.tracks.compactMap { track -> Lane? in
            guard let slot = slots.slots[track.id], track.clips.count >= 2 else { return nil }
            return Lane(id: track.id, slot: slot, praia: track.clips[0].id, brisa: track.clips[1].id)
        }
        precondition(lanes.count == 4)

        let block = 256
        var left = [Float](repeating: 0, count: block), right = left
        func render() {
            left.withUnsafeMutableBufferPointer { lp in
                right.withUnsafeMutableBufferPointer { rp in
                    guard let l = lp.baseAddress, let r = rp.baseAddress else { preconditionFailure() }
                    core.render(frameCount: block, left: l, right: r)
                }
            }
        }
        render()
        for lane in lanes { core.launch(slot: lane.slot, .launch(lane.praia)) }
        render()
        core.play()

        // Each eight-bar pass lasts 8 s. The last wrap would start the next buffer.
        let pass = 8 * 48_000 / block
        let cycle = 3 * pass
        let cycles = 300
        var peak: Float = 0
        var starts = 0, returns = 0, cancellations = 0
        for index in 0..<(cycle * cycles) {
            let i = index % cycle
            if i == 810 || i == pass - 150 {
                for lane in lanes { core.launch(slot: lane.slot, .launch(lane.brisa)) }
            } else if i == 870 {
                for lane in lanes {
                    guard let tick = state.launchTicks[lane.id] else { preconditionFailure("Missing launch") }
                    core.launch(slot: lane.slot, .cancelLaunch(lane.brisa, at: tick))
                }
            } else if i == 2 * pass {
                for lane in lanes { core.launch(slot: lane.slot, .backToArrangement) }
            } else if i == cycle - 150 {
                for lane in lanes { core.launch(slot: lane.slot, .launch(lane.praia)) }
            }
            render()
            while let event = core.launchReports.pop() {
                guard let lane = lanes.first(where: { $0.slot == event.slot }) else {
                    preconditionFailure("Unknown lane")
                }
                state.apply(event, to: lane.id)
                switch event.state {
                case .playing: starts += 1
                case .arrangement: returns += 1
                case .cancelled: cancellations += 1
                case .queued: break
                case .stopped: preconditionFailure("Unexpected stop at block \(index)")
                }
            }
            let pending = (810..<870).contains(i) || ((pass - 150)..<pass).contains(i) || i >= cycle - 150
            precondition(state.queued.count == (pending ? lanes.count : 0), "Queue at block \(index)")
            for lane in lanes {
                let expected = i < pass ? lane.praia : (i < 2 * pass ? lane.brisa : nil)
                precondition(state.playing[lane.id] == expected, "Source at block \(index)")
                precondition(state.playingSince[lane.id] == (expected == nil ? nil : 0))
                precondition(state.detached.contains(lane.id) == (expected != nil))
            }
            var blockPeak: Float = 0
            for n in 0..<block {
                precondition(left[n].isFinite && right[n].isFinite, "Nonfinite sample at block \(index)")
                blockPeak = max(blockPeak, abs(left[n]), abs(right[n]))
            }
            precondition(blockPeak > 0 && blockPeak < 1, "Silent or clipping block \(index)")
            peak = max(peak, blockPeak)
        }
        precondition(core.wrapCount == Int64(cycles * 3 - 1))
        precondition(starts == cycles * lanes.count * 2)
        precondition(returns == cycles * lanes.count && cancellations == returns)
        let report = "Offline frames \(cycles * cycle * block) peak \(peak) wraps \(core.wrapCount) " +
                     "starts \(starts) cancellations \(cancellations) returns \(returns)\n"
        FileHandle.standardOutput.write(Data(report.utf8))
    }
}
