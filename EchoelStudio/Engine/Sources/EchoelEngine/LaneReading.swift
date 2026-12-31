import EchoelCore
import EchoelDSP

/// How an audio lane reads its arrangement where that differs from the snapshot: the region it reads
/// on in across a new tempo, and the one whose gain glides. Numbers only, no references, so the
/// render thread keeps one per lane and copies it freely.
///
/// A region that sounds when the tempo changes reads on from where it is in its file instead of
/// jumping to where the new tempo puts the playhead in it, as a region that is not stretched plays
/// in any studio. Flow writes a new tempo twice a second, a followed clock or jam host more often;
/// each one would move the read position by the time since the region began times the tempo's
/// change: a second of audio skipped or repeated, ten seconds in, by a step of 10 % (click hunt,
/// 2026-11-01). The next region starts on the grid again, and so does every one after a seek, a
/// start or a stop. A stretch a comp chooses of a take ends at its cut, wherever in the take that
/// is by then: the cut lies on a bar, and the next stretch starts there. What was heard to its end
/// is over until then, so nothing is heard twice.
struct LaneReading: Sendable {
    /// A region by its index in the lane, −1 for none, and the recording it is a part of
    /// (`EngineSnapshot.Region.chain`): what holds for one part holds for them all.
    private struct Recording: Sendable {
        var index = -1
        var chain = -1

        @inline(__always)
        func has(_ index: Int, _ chain: Int) -> Bool { index == self.index || (chain >= 0 && chain == self.chain) }
    }

    /// The region read on in; none: every region at its place. It plays its whole recording.
    private var held = Recording()
    /// Where its first frame lies in the output, that frame, how many follow, and where it ends.
    private var start: Int64 = 0
    private var offset: Double = 0
    private var length: Double = 0
    private var end: Int64 = 0
    private var fadeIn: Double = 0
    private var fadeInShape = FadeShape.linear

    /// Heard to its end, while its place in the song runs on – it read on ahead of it, or a faster
    /// tempo has the playhead inside it again: silent there. Two at the most; a third would sound.
    private var over = (Recording(), Recording())

    /// A region whose gain the song changed while it played (AUD-2 report): its index in the lane,
    /// or −1, and the glide from the gain it played at to the new one over `gainFrames` from
    /// `gainStart` – as a fader glides, so the level never steps mid-waveform. Kept as positions,
    /// not as a running value, so every pass over the same frames (a fade-out of where the lane read
    /// before) hears the same.
    private(set) var gliding = -1
    private var gainFrom: Float = 1
    private var gainTo: Float = 1
    private var gainStart: Int64 = 0
    private var gainFrames: Int64 = 1

    /// The gain of the gliding region on output sample `sample`. Before the glide began it is the
    /// new gain.
    @inline(__always)
    func gain(at sample: Int64) -> Float {
        let since = sample - gainStart
        guard since >= 0, since < gainFrames else { return gainTo }
        return gainFrom + (gainTo - gainFrom) * (Float(since) / Float(gainFrames))
    }

    /// The glide is over at `sample`.
    mutating func settle(at sample: Int64) {
        if gliding >= 0, sample >= gainStart + gainFrames { gliding = -1 }
    }

    /// `region`, the lane's `index`th, as the lane plays it: at its place, or where it reads on.
    @inline(__always)
    private func placed(_ region: EngineSnapshot.Region, _ index: Int) -> EngineSnapshot.Region {
        guard index == held.index else { return region }
        var moved = region
        moved.startSample = start
        moved.endSample = end
        moved.offset = offset
        moved.length = length
        moved.envelope = RegionEnvelope(gain: region.envelope.gain, fadeIn: fadeIn, fadeOut: region.last.fadeOut,
                                        fadeInShape: fadeInShape, fadeOutShape: region.last.fadeOutShape)
        return moved
    }

    /// Every region of `lane` that sounds somewhere from output sample `start` up to `end`, as the
    /// lane plays it, with its index. A later part of a recording that is read on in is none: the
    /// part read on in plays it too. Nor is what is over. This runs in every block and a comp may cut a
    /// track into thousands of stretches, so what ended before `start` is passed over by halving.
    @inline(__always)
    func forEachSounding(in lane: EngineSnapshot.AudioLane, from start: Int64, to end: Int64,
                         _ body: (_ region: EngineSnapshot.Region, _ index: Int) -> Void) {
        lane.regions.withUnsafeBufferPointer { regions in
            // The one read on in has its own place, whatever its region says: before or after the others.
            let readsOn = regions.indices.contains(held.index) && self.start < end && self.end > start
            let first = Self.firstReaching(lane.reach, past: start)
            if readsOn, held.index < first { body(placed(regions[held.index], held.index), held.index) }
            var index = first
            while index < regions.count, regions[index].startSample < end {
                if index == held.index {
                    if readsOn { body(placed(regions[index], index), index) }
                } else if regions[index].endSample > start, !isLeftOut(index, regions[index].chain) {
                    body(placed(regions[index], index), index)
                }
                index += 1
            }
            if readsOn, held.index >= index { body(placed(regions[held.index], held.index), held.index) }
        }
    }

    /// Whether a region is not heard at its place: it is over, or the one read on in plays it.
    @inline(__always)
    private func isLeftOut(_ index: Int, _ chain: Int) -> Bool {
        held.has(index, chain) || over.0.has(index, chain) || over.1.has(index, chain)
    }

    // MARK: - A new snapshot under the playhead

    /// How `lane` reads from output sample `now` on, when up to then `old`, the same track's lane
    /// in the snapshot before, played with `self` up to sample `was` of its own time. `retimed`: the
    /// tempo changed. The gain of a region that sounds glides over `glide` frames.
    func following(_ old: EngineSnapshot.AudioLane, at was: Int64, in lane: EngineSnapshot.AudioLane, at now: Int64,
                   retimed: Bool, glide: Int64) -> LaneReading {
        var next = LaneReading()
        // One region sounding reads on under the new tempo; two at once go to the grid. Without a
        // new tempo only the one that was read on in does, while it sounds.
        let sounding = retimed ? only(in: old, at: was) : end > was ? held.index : -1
        next.readOn(self, in: old, region: sounding, at: was, in: lane, at: now, retimed: retimed)
        next.leaveOut(self, in: old, at: was, in: lane, at: now, retimed: retimed)
        next.glideOn(self, in: old, at: was, in: lane, at: now, over: glide)
        return next
    }

    /// The region that sounds at `sample`, if it is the only one; −1 otherwise.
    private func only(in lane: EngineSnapshot.AudioLane, at sample: Int64) -> Int {
        var found = -1, count = 0
        forEachSounding(in: lane, from: sample, to: sample + 1) { _, index in
            found = index
            count += 1
        }
        return count == 1 ? found : -1
    }

    private mutating func readOn(_ before: LaneReading, in old: EngineSnapshot.AudioLane, region index: Int, at was: Int64,
                                 in lane: EngineSnapshot.AudioLane, at now: Int64, retimed: Bool) {
        guard index >= 0, index < old.regions.count else { return }
        let region = old.regions[index], played = before.placed(region, index)
        // Its first frame, that one's sample in the new song's time, and the frame it is at.
        let first = played.offset - played.envelope.continuousBefore
        let from = played.startSample - played.envelope.continuousElapsed
        let origin = from + (now - was), head = first + Double(was - from) * played.step
        /// Where it ends in `region` of the new song: with its recording, or where a comp cuts it.
        func end(in region: EngineSnapshot.Region) -> (frame: Double, sample: Int64) {
            var last = region.last.frame + region.last.spare
            if region.last.cut < .max { last = Swift.min(last, first + Double(region.last.cut - origin) * region.step) }
            return (last, origin + Int64(((last - first) / region.step).rounded(.up)))
        }
        var found = retimed ? Self.region(like: Self.part(of: index, in: old, at: was), in: lane, at: now)
            : Self.region(of: region, in: lane, at: now)
        guard found >= 0 else { return }
        if end(in: lane.regions[found]).sample <= now {
            // Heard to its end ahead of its place: the part an edit cut off it sounds already.
            guard !retimed else { return }
            found = Self.part(after: found, holding: head, in: lane)
            guard found >= 0, end(in: lane.regions[found]).sample > now else { return }
        }
        let next = lane.regions[found], last = end(in: next)
        // Where the grid has it too: nothing to hold.
        if next.startSample - next.envelope.continuousElapsed == origin,
           next.offset - next.envelope.continuousBefore == first { return }
        held = Recording(index: found, chain: next.chain)
        start = origin
        offset = first
        length = last.frame - first
        self.end = last.sample
        fadeIn = played.envelope.fadeIn
        fadeInShape = played.envelope.fadeInShape
    }

    /// The part of region `index`'s recording that `lane` is in at `sample`, where an edit cut it.
    private static func part(of index: Int, in lane: EngineSnapshot.AudioLane, at sample: Int64) -> EngineSnapshot.Region {
        let chain = lane.regions[index].chain
        var part = index
        if chain >= 0 {
            lane.regions.withUnsafeBufferPointer { regions in
                for other in 0..<begun(regions, by: sample) where regions[other].chain == chain { part = other }
            }
        }
        return lane.regions[part]
    }

    /// Where `part` goes on at a new tempo: the same recording at the same speed, begun by then and
    /// not cut there by a comp. −1 for nowhere.
    private static func region(like part: EngineSnapshot.Region, in lane: EngineSnapshot.AudioLane, at now: Int64) -> Int {
        lane.regions.withUnsafeBufferPointer { regions in
            // The crossfade before a cut is a whole number of ticks long: at the new tempo it may
            // begin a moment after the playhead.
            var index = begun(regions, by: now + Int64(EngineCore.regionFadeFrames))
            while index > 0 {
                index -= 1
                if regions[index].id == part.id, regions[index].buffer === part.buffer, regions[index].step == part.step,
                   regions[index].last.cut > now { return index }
            }
            return -1
        }
    }

    /// Where `part` goes on after an edit, however that cut or trimmed it: the last region begun by
    /// then that lies as it lay and is not cut there by a comp. −1 for nowhere. What lies past the
    /// last frame of `part` is another part of its recording, with a pause cut out before it.
    private static func region(of part: EngineSnapshot.Region, in lane: EngineSnapshot.AudioLane, at now: Int64) -> Int {
        lane.regions.withUnsafeBufferPointer { regions in
            let end = part.last.frame + part.last.spare
            var index = begun(regions, by: now)
            while index > 0 {
                index -= 1
                if regions[index].offset < end, regions[index].last.cut > now, areOne(regions[index], part) { return index }
            }
            return -1
        }
    }

    /// The part that follows on region `index` without a break and has frame `head`; −1 for none.
    private static func part(after index: Int, holding head: Double, in lane: EngineSnapshot.AudioLane) -> Int {
        lane.regions.withUnsafeBufferPointer { regions in
            let end = regions[index].last.sample
            for other in regions.indices.dropFirst(index + 1) {
                guard regions[other].startSample <= end + 1 else { break }
                if regions[other].startSample >= end - 1, regions[other].offset <= head, head < regions[other].last.frame,
                   areOne(regions[other], regions[index]) { return other }
            }
            return -1
        }
    }

    /// The first index from which on a region can still sound after `sample`; `reach` never falls.
    @inline(__always)
    private static func firstReaching(_ reach: [Int64], past sample: Int64) -> Int {
        reach.withUnsafeBufferPointer { reach in
            var low = 0, high = reach.count
            while low < high {
                let middle = low + (high - low) / 2
                if reach[middle] > sample { high = middle } else { low = middle + 1 }
            }
            return low
        }
    }

    /// How many of `regions`, which lie in the song's order, have begun by `sample`.
    private static func begun(_ regions: UnsafeBufferPointer<EngineSnapshot.Region>, by sample: Int64) -> Int {
        var low = 0, high = regions.count
        while low < high {
            let middle = (low + high) / 2
            if regions[middle].startSample <= sample { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// The frame of its file at output sample 0, were it that long.
    private static func home(_ region: EngineSnapshot.Region) -> Double {
        region.offset - region.envelope.continuousBefore
            - Double(region.startSample - region.envelope.continuousElapsed) * region.step
    }

    /// Whether two regions of one song are parts of one recording that lies as it was recorded. A cut
    /// falls on a whole frame of the file and a whole sample of the output, so up to one of each beside.
    private static func areOne(_ one: EngineSnapshot.Region, _ other: EngineSnapshot.Region) -> Bool {
        one.buffer === other.buffer && one.step == other.step && Swift.abs(home(one) - home(other)) <= 1 + one.step
    }

    // MARK: - What is over

    private mutating func leaveOut(_ before: LaneReading, in old: EngineSnapshot.AudioLane, at was: Int64,
                                   in lane: EngineSnapshot.AudioLane, at now: Int64, retimed: Bool) {
        if retimed {
            // Whatever the playhead is in and had come to its end, or goes on in the one read on in.
            for index in lane.regions.indices {
                guard lane.regions[index].startSample <= now else { break }
                if lane.regions[index].endSample > now,
                   before.hasHeard(lane.regions[index], in: old, by: was, goesOn: held.index >= 0) { leaveOut(index, in: lane) }
            }
        } else {
            // What was over, and of the recording read on in the parts its read head has passed.
            leaveOut(before.over.0, in: old, in: lane, at: now)
            leaveOut(before.over.1, in: old, in: lane, at: now)
            if before.held.index >= 0 {
                let region = old.regions[before.held.index]
                leaveOut(region, heardTo: before.offset + Double(was - before.start) * region.step, in: lane, at: now)
            }
        }
    }

    private mutating func leaveOut(_ index: Int, in lane: EngineSnapshot.AudioLane) {
        let chain = lane.regions[index].chain
        guard !isLeftOut(index, chain) else { return }
        if over.0.index < 0 {
            over.0 = Recording(index: index, chain: chain)
        } else if over.1.index < 0 {
            over.1 = Recording(index: index, chain: chain)
        }
    }

    private mutating func leaveOut(_ recording: Recording, in old: EngineSnapshot.AudioLane, in lane: EngineSnapshot.AudioLane,
                                   at now: Int64) {
        guard recording.index >= 0 else { return }
        let heard = old.regions[recording.index]
        leaveOut(heard, heardTo: heard.last.frame + heard.last.spare, in: lane, at: now)
    }

    /// Every part of `heard` that is still to come or runs at `now` and has no frame past `frame`. An
    /// end that an edit drew out past what was heard is not over.
    private mutating func leaveOut(_ heard: EngineSnapshot.Region, heardTo frame: Double, in lane: EngineSnapshot.AudioLane,
                                   at now: Int64) {
        // Where the song has that frame: no part of it begins later.
        let sample = (frame - Self.home(heard)) / heard.step
        for index in lane.regions.indices {
            guard Double(lane.regions[index].startSample) <= sample else { break }
            if lane.regions[index].endSample > now, lane.regions[index].last.frame + lane.regions[index].last.spare <= frame + 0.5,
               Self.areOne(lane.regions[index], heard) { leaveOut(index, in: lane) }
        }
    }

    /// Whether `region`, of the song at a new tempo, came to its end in `lane` by `sample`, or is
    /// heard in another part of its recording that `goesOn`.
    private func hasHeard(_ region: EngineSnapshot.Region, in lane: EngineSnapshot.AudioLane, by sample: Int64, goesOn: Bool) -> Bool {
        lane.regions.withUnsafeBufferPointer { regions in
            var index = Self.begun(regions, by: sample)
            while index > 0 {
                index -= 1
                // A take may be heard in several stretches. This one begins where it did, but for
                // the crossfade before its cut, which has more or fewer ticks at another tempo.
                let moved = regions[index].start - region.start, crossfade = MusicalTime.ticksPerQuarter / 8
                guard moved >= -crossfade else { return false }
                guard regions[index].id == region.id, moved <= crossfade else { continue }
                guard regions[index].buffer === region.buffer, regions[index].step == region.step else { return false }
                if over.0.has(index, regions[index].chain) || over.1.has(index, regions[index].chain) { return true }
                if held.has(index, regions[index].chain) { return goesOn || end <= sample }
                return regions[index].endSample <= sample
            }
            return false
        }
    }

    /// A region the new snapshot plays at another gain than the last one – the same file, the same
    /// frames, at the same place in its lane – glides there from the level it is playing at now, if
    /// it sounds at the playhead. Every other gain change takes effect at once: nothing hears it.
    private mutating func glideOn(_ before: LaneReading, in old: EngineSnapshot.AudioLane, at was: Int64,
                                  in lane: EngineSnapshot.AudioLane, at now: Int64, over frames: Int64) {
        guard old.regions.count == lane.regions.count else { return }
        let reading = self
        var changed = false
        reading.forEachSounding(in: lane, from: now, to: now + 1) { _, index in
            let a = old.regions[index], b = lane.regions[index]
            guard !changed, a.buffer === b.buffer, a.offset == b.offset, a.length == b.length, a.step == b.step else { return }
            if index == before.gliding, b.envelope.gain == before.gainTo {
                (gliding, gainFrom, gainTo, gainFrames) = (index, before.gainFrom, before.gainTo, before.gainFrames)
                gainStart = before.gainStart + (now - was)
            } else if a.envelope.gain != b.envelope.gain {
                gliding = index
                gainFrom = index == before.gliding ? before.gain(at: was) : a.envelope.gain
                gainTo = b.envelope.gain
                gainStart = now
                gainFrames = Swift.max(1, frames)
                changed = true
            }
        }
    }

    // MARK: - What a lane sounds like

    /// What one region sounds like at one sample: the frame of its buffer it reads there, and how loud.
    struct Sound: Sendable {
        var source: ObjectIdentifier?
        var step: Double = 0
        var frame: Double = 0
        var level: Float = 0

        /// The same to −80 dB, and to a ten-thousandth of a frame.
        func isLike(_ other: Sound) -> Bool {
            source == other.source && step == other.step && Swift.abs(frame - other.frame) < 1e-4
                && Swift.abs(level - other.level) < 1e-4
        }
    }

    /// Whether a lane sounds alike in both: the same sounds, in any order. Takes the matches out of
    /// `after`.
    static func alike(_ before: UnsafeMutablePointer<Sound>, _ count: Int, _ after: UnsafeMutablePointer<Sound>,
                      _ other: Int) -> Bool {
        guard count == other, count <= soundLimit else { return false }
        for index in 0..<count {
            guard let match = (0..<count).first(where: { after[$0].isLike(before[index]) }) else { return false }
            after[match].source = nil
        }
        return true
    }

    /// Regions at once a lane is compared by; one that plays more counts as changed by any edit.
    static let soundLimit = 8

    /// Writes what sounds in `lane` at `sample` into `sounds`, `soundLimit` at the most, and says
    /// how many regions sound there.
    func hear(_ lane: EngineSnapshot.AudioLane, at sample: Int64, into sounds: UnsafeMutablePointer<Sound>) -> Int {
        var count = 0
        forEachSounding(in: lane, from: sample, to: sample + 1) { played, index in
            var envelope = played.envelope
            if index == gliding { envelope.gain = gain(at: sample) }
            let first = played.offset - envelope.continuousBefore
            let since = Double(sample - played.startSample + envelope.continuousElapsed) * played.step
            let last = Swift.min(played.offset + played.length, Double(played.buffer.frameCount)) + envelope.continuousAfter
            guard since >= 0, first + since < last else { return }
            let level = envelope.level(since: since, until: last - first - since,
                                       edge: EngineCore.regionFadeFrames * played.step)
            guard Swift.abs(level) >= 1e-4 else { return }
            if count < Self.soundLimit {
                sounds[count] = Sound(source: ObjectIdentifier(played.buffer), step: played.step,
                                      frame: first + since, level: level)
            }
            count += 1
        }
        return count
    }
}
