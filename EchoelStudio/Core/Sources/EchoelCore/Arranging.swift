import Foundation

/// The arrangement's decisions as pure functions — bar snapping, hit-testing, song length and
/// which command a tap or a drag becomes — so the arrange view stays thin and this is tested
/// directly. Placements move, trim and split on the shared magnet (`SnapGrid`), stepless when it is off.
public enum Arranging {
    /// `tick` rounded to the nearest bar line; never before bar 1.
    public static func nearestBar(_ tick: Tick, signature: TimeSignature) -> Tick {
        nearestBar(tick, meter: MeterMap(signature: signature))
    }

    /// `tick` rounded to the nearest bar line of the song's meter; never before bar 1, never past
    /// the last bar line a song holds.
    public static func nearestBar(_ tick: Tick, meter: MeterMap) -> Tick {
        Swift.min(meter.nearestBarLine(tick), meter.barStart(at: MusicalTime.maximumTick))
    }

    /// The bar line at or before `tick`; never before bar 1.
    /// The loop length for a stretch of audio `seconds` long: the nearest whole number of bars
    /// at `bpm`, at least one — a loop recorded to the song's tempo comes out exact.
    public static func loopLength(seconds: Double, bpm: Double, signature: TimeSignature) -> Tick {
        let bar = MusicalTime.ticksPerBar(signature)
        guard seconds.isFinite, seconds > 0, bpm.isFinite, bpm > 0, bar > 0 else { return Swift.max(bar, 1) }
        let secondsPerBar = Double(bar) / Double(MusicalTime.ticksPerQuarter) * 60 / bpm
        let bars = Swift.min(Swift.max((seconds / secondsPerBar).rounded(), 1), Double(MusicalTime.maximumTick / bar))
        return Tick(bars) * bar
    }

    public static func barStart(_ tick: Tick, signature: TimeSignature) -> Tick {
        barStart(tick, meter: MeterMap(signature: signature))
    }

    /// The ticks from `tick` to the bar line `bars` bars after (before, when negative) the bar
    /// it is in — a move by whole bars of the meter, whatever their lengths.
    public static func ticks(movingBars bars: Int64, from tick: Tick, meter: MeterMap) -> Tick {
        let (index, overflow) = meter.bar(at: tick).addingReportingOverflow(bars)
        guard !overflow else { return 0 }
        let target = meter.tick(ofBar: Swift.max(0, index))
        return target == .max || target == .min ? 0 : target - tick
    }

    /// The song's loop: bar 1 to the bar line at or after `songEnd`, at least one bar; nil before
    /// the song starts.
    public static func songLoop(songEnd: Tick, meter: MeterMap) -> Range<Tick>? {
        guard songEnd >= 0 else { return nil }
        let end = Swift.max(meter.nextBarLine(atOrAfter: songEnd), meter.ticksPerBar(at: 0))
        return 0..<Swift.min(end, MusicalTime.maximumTick)
    }

    /// The bars a drag on the loop strip from `from` to `to` draws, in either direction: from the
    /// bar line at or before the earlier point to the bar line after the later one, so a touch
    /// inside one bar draws that bar. Never before bar 1, never past the last tick a song holds;
    /// nil for a point that is no tick a song can hold.
    public static func loopRegion(from: Tick, to: Tick, meter: MeterMap) -> Range<Tick>? {
        guard from >= 0 || to >= 0, from < MusicalTime.maximumTick || to < MusicalTime.maximumTick else { return nil }
        let early = Swift.max(0, Swift.min(from, to))
        let late = Swift.min(Swift.max(from, to), MusicalTime.maximumTick - 1)
        let start = meter.barStart(at: early)
        // A drag that ends exactly on a bar line ends there; anywhere else it takes the bar it is in.
        let afterLate = late > early && meter.barStart(at: late) == late ? late : meter.nextBarLine(atOrAfter: late + 1)
        let end = Swift.min(Swift.max(afterLate, start + meter.ticksPerBar(at: start)), MusicalTime.maximumTick)
        guard end > start else { return nil }
        return start..<end
    }

    /// Resolve a held block by identity when the menu action fires. A moved or trimmed
    /// block uses its current bounds. A deleted one must leave the existing loop alone.
    public enum LoopBlock: Sendable {
        case placement(PlacementID)
        case region(RegionID)

        public func bars(on trackID: TrackID, in project: Project) -> Range<Tick>? {
            guard let track = project.track(trackID) else { return nil }
            let start: Tick
            let stop: Tick
            switch self {
            case .placement(let id):
                guard let placement = track.placements.first(where: { $0.id == id }),
                      let end = Arranging.end(of: placement, in: track) else { return nil }
                start = placement.start
                stop = end
            case .region(let id):
                guard let region = track.regions.first(where: { $0.id == id }),
                      let end = Arranging.end(of: region, in: project) else { return nil }
                start = region.start
                stop = end
            }
            guard start >= 0, start < MusicalTime.maximumTick, stop >= start else { return nil }
            // A region shorter than one tick still occupies its first bar.
            return Arranging.loopRegion(from: start, to: stop, meter: project.meterMap)
        }
    }

    /// Where inside clip `clip` the song stands at `songTick`, in ticks from the clip's start: under
    /// the placement of it that covers that tick (the latest-starting one where several overlap),
    /// nil where no placement of it plays there, or for a tick that is no number. What the note
    /// editor's playhead shows; a clip launched in the session has no song position here.
    public static func position(inClip clip: ClipID, of project: Project, atSongTick songTick: Double) -> Double? {
        guard songTick.isFinite, let location = project.clipLocation(clip) else { return nil }
        let track = project.tracks[location.track]
        let length = Double(track.clips[location.clip].length)
        guard length > 0 else { return nil }
        let covering = track.placements.filter { (placement: Placement) -> Bool in
            placement.clip == clip && Double(placement.start) <= songTick && songTick < Double(placement.start) + length
        }
        guard let placement = covering.max(by: { $0.start < $1.start }) else { return nil }
        return songTick - Double(placement.start)
    }

    /// The bar line of the song's meter at or before `tick`; never before bar 1.
    public static func barStart(_ tick: Tick, meter: MeterMap) -> Tick {
        meter.barStart(at: Swift.max(0, tick))
    }

    /// Where a placement stops sounding: one clip length after its start.
    public static func end(of placement: Placement, in track: Track) -> Tick? {
        track.clips.first { $0.id == placement.clip }.map { placement.start + $0.length }
    }

    /// The placement covering `tick`, the latest-starting one if several overlap — the one
    /// drawn on top.
    public static func placement(in track: Track, at tick: Tick) -> Placement? {
        track.placements.last { p in
            guard let stop = Self.end(of: p, in: track) else { return false }
            return p.start <= tick && tick < stop
        }
    }

    /// Where an audio region stops, in ticks: the file time it plays, laid over the song's
    /// tempo map from its start. Nil when the song no longer has its file.
    public static func end(of region: AudioRegion, in project: Project) -> Tick? {
        guard let file = project.mediaFile(region.media), file.sampleRate > 0, file.sampleRate.isFinite else { return nil }
        if region.warpBPM != nil {
            // A warped region's file time is beats (AUD-2). Seconds and back again leave the
            // product a few ulps off a whole tick (3839.9999999999995 for a bar fitted at
            // 44.1 kHz), and a plain floor would end a fitted region one tick before its bar line.
            return project.position(of: region, atFileFrames: Double(region.length)).map { position in
                let nearest = position.rounded()
                return MusicalTime.integer(abs(position - nearest) <= 1e-6 ? nearest : position.rounded(.down))
            }
        }
        let map = project.tempoMap
        return map.tick(atSeconds: map.seconds(at: region.start) + Double(region.length) / file.sampleRate)
    }

    /// The audio region covering `tick`, the latest-starting one if several overlap.
    public static func region(in track: Track, at tick: Tick, project: Project) -> AudioRegion? {
        track.regions.last { r in
            guard let stop = Self.end(of: r, in: project) else { return false }
            return r.start <= tick && tick < stop
        }
    }

    /// The command for a region dragged by `delta` ticks, snapped to the nearest bar.
    /// Nil when it lands where it started.
    public static func moved(_ region: AudioRegion, in track: Track, byTicks delta: Tick,
                             signature: TimeSignature) -> Command? {
        moved(region, in: track, byTicks: delta, meter: MeterMap(signature: signature))
    }

    public static func moved(_ region: AudioRegion, in track: Track, byTicks delta: Tick, meter: MeterMap) -> Command? {
        moved(region, in: track, byTicks: delta, meter: meter, snap: .bar)
    }

    /// The command for a region dragged by `delta` ticks onto the nearest line of the magnet
    /// (`SnapGrid`); with the magnet off, exactly where it was dropped.
    public static func moved(_ region: AudioRegion, in track: Track, byTicks delta: Tick, meter: MeterMap,
                             snap: SnapGrid) -> Command? {
        let target = snap.nearest(region.start + delta, meter: meter)
        guard target != region.start else { return nil }
        return .moveRegion(track: track.id, region.id, start: target)
    }

    /// The song's length in whole bars: up to the end of the last placement or audio region,
    /// at least one bar.
    public static func songBars(of project: Project) -> Int {
        let meter = project.meterMap
        return Swift.max(1, Int(clamping: meter.bar(at: meter.nextBarLine(atOrAfter: placedEnd(of: project)))))
    }

    /// Where the last clip placement (its start plus the whole clip length) or audio region of
    /// the song ends; 0 for a song with none. Arrange counts its bars from it, and the song's loop
    /// runs at least to it (2026-11-18): until then the loop ended after the last NOTE, so a
    /// four-bar clip with notes only in bar 1 read "4 bars" in Arrange and looped one.
    public static func placedEnd(of project: Project) -> Tick {
        project.tracks.reduce(Tick(0)) { result, track in
            let clips = track.placements.reduce(result) { Swift.max($0, Self.end(of: $1, in: track) ?? 0) }
            return track.regions.reduce(clips) { Swift.max($0, Self.end(of: $1, in: project) ?? 0) }
        }
    }

    /// A tap on the track's lane at `tick`. On a placement: nil — the view opens or selects it.
    /// On empty space: the track's clip placed at the bar the tap fell in. Nil for a track
    /// that has no clip yet, or one that plays no notes.
    public static func tap(on track: Track, at tick: Tick, signature: TimeSignature) -> Command? {
        tap(on: track, at: tick, meter: MeterMap(signature: signature))
    }

    public static func tap(on track: Track, at tick: Tick, meter: MeterMap) -> Command? {
        guard track.kind == .instrument, tick >= 0, placement(in: track, at: tick) == nil,
              let clip = track.clips.first else { return nil }
        let start = barStart(tick, meter: meter)
        guard start <= MusicalTime.maximumTick else { return nil }
        return .placeClip(track: track.id, id: PlacementID(), clip: clip.id, start: start)
    }

    /// Append to this lane, even when another lane is longer. Nil creates an independent
    /// four-bar phrase. An explicit clip ID links only that clip. Both leave scene slots alone.
    public static func appendClip(_ existing: ClipID?, to trackID: TrackID, in project: Project)
        -> (clip: ClipID, start: Tick, commands: [Command])? {
        guard let track = project.track(trackID), track.kind == .instrument else { return nil }
        let meter = project.meterMap
        // A linked clip can have many placements. Look up each length once per clip.
        var lengths: [ClipID: Tick] = [:]
        for clip in track.clips { lengths[clip.id] = clip.length }
        var last: Tick = 0
        for placement in track.placements {
            guard let duration = lengths[placement.clip], duration > 0,
                  placement.start >= 0, placement.start <= MusicalTime.maximumTick - duration else { return nil }
            last = Swift.max(last, placement.start + duration)
        }
        let start = meter.nextBarLine(atOrAfter: last)
        guard start >= 0, start < MusicalTime.maximumTick else { return nil }
        let clip = existing ?? ClipID()
        var commands: [Command] = []
        if let existing {
            guard let source = track.clips.first(where: { $0.id == existing }), source.audio == nil,
                  source.length <= MusicalTime.maximumTick - start else { return nil }
        } else {
            let length = ticks(movingBars: 4, from: start, meter: meter)
            guard length > 0, length <= MusicalTime.maximumTick - start else { return nil }
            commands.append(.createClip(track: trackID, id: clip, name: track.nextClipName(), length: length))
        }
        commands.append(.placeClip(track: trackID, id: PlacementID(), clip: clip, start: start))
        return (clip, start, commands)
    }

    /// The command for a placement dragged by `delta` ticks, snapped to the nearest bar.
    /// Nil when it lands where it started.
    public static func moved(_ placement: Placement, in track: Track, byTicks delta: Tick,
                             signature: TimeSignature) -> Command? {
        moved(placement, in: track, byTicks: delta, meter: MeterMap(signature: signature))
    }

    public static func moved(_ placement: Placement, in track: Track, byTicks delta: Tick, meter: MeterMap) -> Command? {
        moved(placement, in: track, byTicks: delta, meter: meter, snap: .bar)
    }

    /// The command for a placement dragged by `delta` ticks onto the nearest line of the magnet
    /// (`SnapGrid`); with the magnet off, exactly where it was dropped. Nil when it lands where
    /// it started.
    public static func moved(_ placement: Placement, in track: Track, byTicks delta: Tick, meter: MeterMap,
                             snap: SnapGrid) -> Command? {
        let target = snap.nearest(placement.start + delta, meter: meter)
        guard target != placement.start else { return nil }
        return .movePlacement(track: track.id, placement.id, start: target)
    }

    public enum Edge: Sendable { case start, end }

    /// The commands for a clip placement's edge dragged by `delta` ticks onto the nearest line of
    /// the magnet (`SnapGrid`; with it off, to the tick), as an audio region's edge is (2026-11-19).
    /// The end: the clip ends there; longer reveals the original material before adding empty
    /// time, shorter hides what starts past the new end. The start: the placement starts there and every note and controller change keeps
    /// its place in the song; shorter drops the notes that now start before the clip and carries
    /// the controller value in effect there to the new start, longer adds empty time before it. An edge stops at the clip next to it on the track and at bar 1. A clip that plays
    /// in more than one place (a linked copy, or also in a session slot) first becomes a clip of
    /// its own (`newClip`), so the other places keep theirs. Nil when nothing changes.
    public static func trimmed(_ placement: Placement, edge: Edge, byTicks delta: Tick, in track: Track,
                               project: Project, snap: SnapGrid, newClip: ClipID = ClipID()) -> [Command]? {
        guard let index = track.clipIndex(placement.clip) else { return nil }
        let clip = track.clips[index]
        guard clip.audio == nil, clip.length > 0 else { return nil }
        let meter = project.meterMap
        let start = placement.start
        let end = start + clip.length
        let others = track.placements.filter { $0.id != placement.id }
        // Only a neighbour outward of the edge stops it; one that overlaps this clip (placements
        // may overlap) would otherwise turn the drag around.
        let nextStart = others.filter { $0.start >= end }.map(\.start).min()
        let previousEnd = others.filter { $0.start < start }.compactMap { Self.end(of: $0, in: track) }
            .filter { $0 <= start }.max() ?? 0
        var commands: [Command] = []
        var target = clip.id
        if track.uses(of: clip.id) >= 2 {
            commands.append(.makePlacementUnique(track: track.id, placement.id, clip: newClip))
            target = newClip
        }
        switch edge {
        case .end:
            var stop = snap.nearest(end + delta, meter: meter)
            if let nextStart { stop = Swift.min(stop, nextStart) }
            stop = Swift.min(stop, MusicalTime.maximumTick)
            guard stop > start, stop != end else { return nil }
            return commands + [.setClipLength(target, length: stop - start)]
        case .start:
            // This edit rebases MIDI events. Restore a hidden suffix before rebasing it.
            guard clip.retainedTail == nil else { return nil }
            var begin = snap.nearest(start + delta, meter: meter)
            begin = Swift.max(begin, previousEnd, 0)
            guard begin < end, begin != start else { return nil }
            let shift = begin - start
            let length = clip.length - shift
            let dropped = clip.notes.filter { $0.start - shift < 0 }.map(\.id)
            let kept = clip.notes.filter { $0.start - shift >= 0 }.map { note -> Note in
                var moved = note
                moved.start = note.start - shift
                return moved
            }
            var controls = clip.controls.filter { $0.start - shift >= 0 }.map { change -> ControlChange in
                var moved = change
                moved.start = change.start - shift
                return moved
            }
            // A pedal held down or a bend in effect where the clip now starts stays in effect:
            // the last dropped change of each kind moves to the new start, unless one is there.
            var lastDropped: [ControlChange.Kind: ControlChange] = [:]
            for change in clip.controls where change.start - shift < 0 {
                if let held = lastDropped[change.kind], held.start > change.start { continue }
                lastDropped[change.kind] = change
            }
            for change in lastDropped.values.sorted(by: { $0.start < $1.start })
            where !controls.contains(where: { $0.kind == change.kind && $0.start == 0 }) {
                var carried = change
                carried.start = 0
                controls.append(carried)
            }
            controls.sort { $0.start < $1.start }
            var edits: [Command] = []
            if !dropped.isEmpty { edits.append(.removeNotes(target, dropped)) }
            if !kept.isEmpty { edits.append(.updateNotes(target, kept)) }
            if !clip.controls.isEmpty { edits.append(.setControls(target, controls)) }
            // Longer: room first, then the notes move later into it. Shorter: the notes move
            // earlier first, then the clip ends where they still fit.
            let resize = Command.setClipLength(target, length: length)
            let body = shift < 0 ? [resize] + edits : edits + [resize]
            // Preserve the established command sequence outside take folders.
            let position: Command = track.takeGroup(holding: placement.id.rawValue) == nil
                ? .movePlacement(track: track.id, placement.id, start: begin)
                : .trimPlacementStart(track: track.id, placement.id, start: begin)
            return commands + body + [position]
        }
    }

    /// The commands for an audio region's edge dragged by `delta` ticks, snapped to the beat.
    /// The end changes how much of the file plays. The start moves where the region begins AND
    /// where in the file it starts, so the audio that stays sits exactly where it sat in the
    /// song; dragged before the file's first frame it stops there. Nil when nothing changes.
    public static func trimmed(_ region: AudioRegion, edge: Edge, byTicks delta: Tick,
                               in track: Track, project: Project) -> [Command]? {
        trimmed(region, edge: edge, byTicks: delta, in: track, project: project, snap: .beat)
    }

    /// The same with the edge on the nearest line of the magnet (`SnapGrid`); with it off, to
    /// the tick.
    public static func trimmed(_ region: AudioRegion, edge: Edge, byTicks delta: Tick,
                               in track: Track, project: Project, snap: SnapGrid) -> [Command]? {
        guard let file = project.mediaFile(region.media), file.sampleRate > 0, file.sampleRate.isFinite,
              let stop = end(of: region, in: project) else { return nil }
        let meter = project.meterMap
        let map = project.tempoMap
        // The nearest line of the magnet in the bar the edge is in.
        func snapped(_ tick: Tick) -> Tick { snap.nearest(tick, meter: meter) }
        func frames(from: Tick, to: Tick) -> Int {
            if region.warpBPM != nil, let a = project.fileFrames(of: region, at: from), let b = project.fileFrames(of: region, at: to) {
                return Int((b - a).rounded())
            }
            return Int(((map.seconds(at: to) - map.seconds(at: from)) * file.sampleRate).rounded())
        }
        switch edge {
        case .end:
            let target = snapped(stop + delta)
            guard target > region.start else { return nil }
            let length = Swift.min(Swift.max(1, frames(from: region.start, to: target)), file.frameCount - region.offset)
            guard length >= 1, length != region.length else { return nil }
            return [.trimRegion(track: track.id, region.id, offset: region.offset, length: length)]
        case .start:
            var target = snapped(region.start + delta)
            var offset = region.offset + frames(from: region.start, to: target)
            if offset < 0 {
                // The file begins later than the drag: the region starts on its first frame.
                offset = 0
                if region.warpBPM != nil, let first = project.position(of: region, atFileFrames: -Double(region.offset)) {
                    target = MusicalTime.integer(first.rounded(.down))
                } else {
                    target = map.tick(atSeconds: map.seconds(at: region.start) - Double(region.offset) / file.sampleRate)
                }
            }
            let endFrame = region.offset + region.length
            guard target != region.start, offset < endFrame else { return nil }
            let begin = Swift.max(0, target)
            let position: Command = track.takeGroup(holding: region.id.rawValue) == nil
                ? .moveRegion(track: track.id, region.id, start: begin)
                : .trimRegionStart(track: track.id, region.id, start: begin)
            return [.trimRegion(track: track.id, region.id, offset: offset, length: endFrame - offset), position]
        }
    }

    /// An audio region's end dragged by `delta` ticks, where the drag may go past its file: the
    /// region first plays as much of its file as there is, then repeats — copies straight after it,
    /// as Duplicate makes them, the last cut where the drag ended (on the magnet's line). One undo
    /// step. A loop is drawn longer instead of duplicated copy by copy (Michael, 10085). A shorter
    /// drag, or a video region, trims exactly as `trimmed` does. At most `maximumCopies` copies.
    public static func extended(_ region: AudioRegion, byTicks delta: Tick, in track: Track, project: Project,
                                snap: SnapGrid, maximumCopies: Int = 64) -> [Command]? {
        guard delta > 0, track.kind == .audio, let stop = end(of: region, in: project) else {
            return trimmed(region, edge: .end, byTicks: delta, in: track, project: project, snap: snap)
        }
        let target = snap.nearest(stop + delta, meter: project.meterMap)
        guard target > stop else { return nil }
        var scratch = project
        var commands: [Command] = []
        if let grown = trimmed(region, edge: .end, byTicks: delta, in: track, project: project, snap: snap) {
            guard applied(grown, to: &scratch) else { return nil }
            commands += grown
        }
        guard var last = scratch.track(track.id)?.regions.first(where: { $0.id == region.id }),
              var reached = end(of: last, in: scratch) else { return commands.isEmpty ? nil : commands }
        var copies = 0
        while reached < target, copies < maximumCopies {
            guard let current = scratch.track(track.id),
                  let copy = duplicated(last, in: current, project: scratch),
                  case let .placeAudio(_, id, _, _)? = copy.first,
                  applied(copy, to: &scratch),
                  let made = scratch.track(track.id)?.regions.first(where: { $0.id == id }),
                  let next = end(of: made, in: scratch), next > reached else { break }
            commands += copy
            last = made
            reached = next
            copies += 1
        }
        if copies > 0, reached > target, let current = scratch.track(track.id),
           let cut = trimmed(last, edge: .end, byTicks: target - reached, in: current, project: scratch, snap: .off) {
            commands += cut
        }
        return commands.isEmpty ? nil : commands
    }

    // MARK: - Clip loops (Michael, 2026-12-02: clips drawn longer as loops)

    /// A clip drawn longer as a loop, read back from the arrangement: the song format has no loop
    /// of its own. The head is the first placement; the copies are placements of the same clip,
    /// each starting where the one before ends, so an edit to the notes is heard in every pass. A
    /// loop that ends inside a pass ends in a tail: a clip of its own, played nowhere else, with
    /// the loop clip's name and exactly its notes and controller changes up to the tail's length,
    /// which is what cutting a linked copy leaves (`trimmed`). A tail whose notes were edited is a
    /// clip like any other, and the loop ends before it.
    public struct ClipLoop: Equatable, Sendable {
        public let clip: ClipID
        /// One pass: the clip's length.
        public let length: Tick
        public let head: Placement
        /// The whole passes after the head, in order.
        public let copies: [Placement]
        public let tail: Placement?
        /// Where the loop stops sounding.
        public let end: Tick

        /// The placement the loop's grip sits on: its tail, else its last pass.
        public var last: Placement { tail ?? copies.last ?? head }
    }

    /// How many passes after its head a loop holds at most, so one drag never lays out thousands
    /// of placements; a loop laid out longer by hand stays as long as it is.
    public static let loopCopyLimit = 256

    /// The loop `placement` belongs to, as its head, a copy or its tail; a clip on its own is a
    /// loop of one pass. Nil when its clip is not on the track or has no length.
    public static func loop(containing placement: Placement, in track: Track) -> ClipLoop? {
        LoopIndex(track).loop(containing: placement)
    }

    /// The placements the loop grip sits on: the last placement of every loop on the track.
    public static func loopEnds(in track: Track) -> Set<PlacementID> {
        let index = LoopIndex(track)
        var ends = Set<PlacementID>()
        var seen = Set<PlacementID>()
        for placement in track.placements where !seen.contains(placement.id) {
            guard let loop = index.loop(containing: placement) else { continue }
            seen.formUnion([loop.head.id] + loop.copies.map(\.id) + (loop.tail.map { [$0.id] } ?? []))
            ends.insert(loop.last.id)
        }
        return ends
    }

    /// Where the loop `placement` belongs to ends when its end is drawn to `tick`: on the magnet's
    /// line (`SnapGrid`; with it off, at the tick), never before its head ends, and not past the
    /// next clip on the track, the last tick or `maximumCopies` passes after the head. What the
    /// grip shows while the finger moves. Nil when the placement's clip cannot loop.
    public static func loopEnd(of placement: Placement, at tick: Tick, in track: Track, meter: MeterMap,
                               snap: SnapGrid, maximumCopies: Int = loopCopyLimit) -> Tick? {
        guard let found = Self.loop(containing: placement, in: track) else { return nil }
        return Self.loopEnd(of: found, at: tick, in: track, meter: meter, snap: snap, maximumCopies: maximumCopies)
    }

    private static func loopEnd(of loop: ClipLoop, at tick: Tick, in track: Track, meter: MeterMap, snap: SnapGrid,
                                maximumCopies: Int) -> Tick {
        let headEnd = loop.head.start + loop.length
        let members = Set([loop.head.id] + loop.copies.map(\.id) + (loop.tail.map { [$0.id] } ?? []))
        // Only a clip that starts at or after the loop's end stops it; one lying over the loop
        // (placements may overlap) would otherwise pull the end back.
        let next = track.placements.filter { !members.contains($0.id) && $0.start >= loop.end }.map(\.start).min()
        let (extra, overflow) = loop.length.multipliedReportingOverflow(by: Tick(clamping: Swift.max(0, maximumCopies)))
        let fits = !overflow && extra <= MusicalTime.maximumTick - headEnd
        let limit = fits ? headEnd + extra : MusicalTime.maximumTick
        let upper = Swift.min(next ?? MusicalTime.maximumTick, MusicalTime.maximumTick, Swift.max(loop.end, limit))
        return Swift.min(Swift.max(snap.nearest(tick, meter: meter), headEnd), Swift.max(upper, headEnd))
    }

    /// The commands that make the loop `placement` belongs to end at `tick` (`loopEnd`): whole
    /// passes as linked copies of its clip, and a pass the end cuts as a clip of its own
    /// (`newClip`). The loop is laid out anew from its head each time, so it is drawn longer and
    /// shorter from its last placement, where the grip sits; the old tail goes with its clip. The
    /// head is never shortened. One undo step. Nil when nothing changes.
    public static func looped(_ placement: Placement, at tick: Tick, in track: Track, project: Project,
                              snap: SnapGrid, maximumCopies: Int = loopCopyLimit,
                              newClip: ClipID = ClipID()) -> [Command]? {
        guard let current = Self.loop(containing: placement, in: track) else { return nil }
        let target = Self.loopEnd(of: current, at: tick, in: track, meter: project.meterMap, snap: snap,
                                  maximumCopies: maximumCopies)
        guard target != current.end else { return nil }
        let span = target - current.head.start
        let whole = Int(span / current.length) - 1
        let rest = span % current.length
        func start(ofPass pass: Int) -> Tick { current.head.start + Tick(pass) * current.length }
        var commands: [Command] = []
        if let tail = current.tail { commands.append(.deleteClip(tail.clip)) }
        if whole < current.copies.count {
            commands += current.copies[whole...].map { Command.removePlacement(track: track.id, $0.id) }
        }
        if whole > current.copies.count {
            for pass in (current.copies.count + 1)...whole {
                commands.append(.placeClip(track: track.id, id: PlacementID(), clip: current.clip, start: start(ofPass: pass)))
            }
        }
        if rest > 0 {
            let piece = PlacementID()
            commands += [.placeClip(track: track.id, id: piece, clip: current.clip, start: start(ofPass: whole + 1)),
                         .makePlacementUnique(track: track.id, piece, clip: newClip)]
            if let source = track.clips.first(where: { $0.id == current.clip }) {
                // A loop's partial last pass is generated from the source; it is not a trim
                // of that source. Only this disposable new copy loses the unplayed events.
                let extra = source.notes.filter { $0.start >= rest }.map(\.id)
                if !extra.isEmpty { commands.append(.removeNotes(newClip, extra)) }
                let controls = source.controls.filter { $0.start < rest }
                if controls.count != source.controls.count { commands.append(.setControls(newClip, controls)) }
            }
            commands.append(.setClipLength(newClip, length: rest))
        }
        var scratch = project
        guard !commands.isEmpty, applied(commands, to: &scratch) else { return nil }
        return commands
    }

    /// What the loop functions look up on one track, gathered once.
    private struct LoopIndex {
        let clips: [ClipID: Clip]
        /// How many places play each clip: placements and session slots (`Track.uses(of:)`).
        let uses: [ClipID: Int]
        let starting: [Tick: [Placement]]
        let ending: [Tick: [Placement]]

        init(_ track: Track) {
            var clips: [ClipID: Clip] = [:]
            for clip in track.clips where clips[clip.id] == nil { clips[clip.id] = clip }
            var uses: [ClipID: Int] = [:]
            var starting: [Tick: [Placement]] = [:]
            var ending: [Tick: [Placement]] = [:]
            for placement in track.placements {
                uses[placement.clip, default: 0] += 1
                starting[placement.start, default: []].append(placement)
                if let clip = clips[placement.clip] { ending[placement.start + clip.length, default: []].append(placement) }
            }
            for slot in track.slots { uses[slot.clip, default: 0] += 1 }
            self.clips = clips
            self.uses = uses
            self.starting = starting
            self.ending = ending
        }

        /// A clip of notes with a length: what a loop repeats.
        func loopable(_ id: ClipID) -> Clip? {
            guard let clip = clips[id], clip.audio == nil, clip.length > 0, clip.retainedTail == nil else { return nil }
            return clip
        }

        /// Whether `piece` is the cut last pass of a loop whose last whole pass is `pass`.
        func isTail(_ piece: Placement, after pass: Placement) -> Bool {
            guard piece.clip != pass.clip, uses[piece.clip] == 1,
                  let whole = loopable(pass.clip), let cut = loopable(piece.clip),
                  whole.retainedTail == nil, cut.retainedTail == nil,
                  piece.start == pass.start + whole.length, cut.length < whole.length, cut.name == whole.name else {
                return false
            }
            return cut.notes == whole.notes.filter { $0.start < cut.length }
                && cut.controls == whole.controls.filter { $0.start < cut.length }
        }

        func loop(containing placement: Placement) -> ClipLoop? {
            // A tail belongs to the loop of the pass it follows, when that pass is the loop's last.
            if let pass = ending[placement.start]?.first(where: { isTail(placement, after: $0) }),
               let found = run(through: pass, tail: placement) {
                return found
            }
            return run(through: placement, tail: nil)
        }

        /// The passes linked to `placement` on either side, and the tail after them: `known` when
        /// it starts where the passes end (nil when it does not), else whichever tail follows.
        private func run(through placement: Placement, tail known: Placement?) -> ClipLoop? {
            guard let clip = loopable(placement.clip) else { return nil }
            let length = clip.length
            func linked(at tick: Tick) -> Placement? {
                starting[tick]?.first { $0.clip == clip.id }
            }
            var head = placement
            while let before = linked(at: head.start - length) { head = before }
            var copies: [Placement] = []
            var last = head
            while let next = linked(at: last.start + length) {
                copies.append(next)
                last = next
            }
            let tail: Placement?
            if let known {
                guard known.start == last.start + length else { return nil }
                tail = known
            } else {
                tail = starting[last.start + length]?.first { isTail($0, after: last) }
            }
            let end = tail.flatMap { piece in clips[piece.clip].map { piece.start + $0.length } } ?? last.start + length
            return ClipLoop(clip: clip.id, length: length, head: head, copies: copies, tail: tail, end: end)
        }
    }

    /// Applies `commands` to a scratch copy of the song; false when one is refused.
    private static func applied(_ commands: [Command], to project: inout Project) -> Bool {
        do {
            for command in commands { try command.apply(to: &project) }
            return true
        } catch {
            return false
        }
    }

    /// A linked copy of the placement straight after it ("Duplicate as Linked", an alias): a second
    /// placement of the same clip, so an edit to the notes is heard in both.
    public static func duplicated(_ placement: Placement, in track: Track) -> Command? {
        duplicated(placement, in: track, as: PlacementID())
    }

    private static func duplicated(_ placement: Placement, in track: Track, as id: PlacementID) -> Command? {
        guard let stop = Self.end(of: placement, in: track), stop <= MusicalTime.maximumTick else { return nil }
        return .placeClip(track: track.id, id: id, clip: placement.clip, start: stop)
    }

    /// An independent copy of the placement straight after it, as in any DAW's Duplicate: the
    /// linked copy given a clip of its own in the same undo step.
    public static func copied(_ placement: Placement, in track: Track) -> [Command]? {
        let id = PlacementID()
        guard let place = duplicated(placement, in: track, as: id) else { return nil }
        return [place, .makePlacementUnique(track: track.id, id, clip: ClipID())]
    }

    /// The command that gives a linked placement a clip of its own; nil when nothing else plays
    /// its clip.
    public static func madeUnique(_ placement: Placement, in track: Track) -> Command? {
        guard track.uses(of: placement.clip) >= 2 else { return nil }
        return .makePlacementUnique(track: track.id, placement.id, clip: ClipID())
    }

    /// A copy of an audio or video region straight after it: the same stretch of the same file, no
    /// media copied. One undo step of two commands, as placing shows the whole file before the trim.
    public static func duplicated(_ region: AudioRegion, in track: Track, project: Project) -> [Command]? {
        guard let stop = Self.end(of: region, in: project), stop <= MusicalTime.maximumTick else { return nil }
        let copy = RegionID()
        let place: Command
        switch track.kind {
        case .audio: place = .placeAudio(track: track.id, id: copy, media: region.media, start: stop)
        case .video: place = .placeVideo(track: track.id, id: copy, media: region.media, start: stop)
        default: return nil
        }
        var commands = [place, .trimRegion(track: track.id, copy, offset: region.offset, length: region.length)]
        // The copy fades and sounds as the region does (AUD-2).
        if track.kind == .audio {
            commands += Self.edits(of: region, onto: copy, in: track)
        }
        // The copy of a video part shows its colour correction (COLOR).
        if track.kind == .video, let grade = region.grade {
            commands.append(.setRegionGrade(track: track.id, copy, grade: grade))
        }
        return commands
    }

    /// The command that cuts the placement at `tick` — the playhead, read when the musician asks.
    /// Nil when the tick is not strictly inside it.
    /// The cut at the magnet's line nearest `tick` (`SnapGrid`); with it off, at `tick` itself.
    public static func split(_ placement: Placement, in track: Track, at tick: Tick, meter: MeterMap,
                             snap: SnapGrid) -> Command? {
        split(placement, in: track, at: snap.nearest(tick, meter: meter))
    }

    public static func split(_ placement: Placement, in track: Track, at tick: Tick) -> Command? {
        guard let stop = Self.end(of: placement, in: track), tick > placement.start, tick < stop else { return nil }
        return .splitPlacement(track: track.id, placement.id, at: tick, head: ClipID(), tail: ClipID(), placement: PlacementID())
    }

    // MARK: - Cutting parts at the playhead

    /// The command that cuts the audio or video part on the magnet's line nearest `tick` — the
    /// playhead, read when the musician asks; with the magnet off, at `tick` itself. Nil when the
    /// part is not on `track` or the line leaves nothing of its file on one side: exactly when
    /// `splitRegion` would refuse, so a view can say so before the cut is asked for.
    public static func split(_ region: AudioRegion, in track: Track, at tick: Tick, project: Project,
                             snap: SnapGrid) -> Command? {
        guard track.regions.contains(where: { $0.id == region.id }) else { return nil }
        let line = snap.nearest(tick, meter: project.meterMap)
        guard line > region.start, let elapsed = project.fileFrames(of: region, at: line), elapsed.isFinite,
              elapsed.rounded() >= 1, elapsed.rounded() < Double(region.length) else { return nil }
        return .splitRegion(track: track.id, region.id, at: line, newID: RegionID())
    }

    /// The commands that trim the part's start or end to the magnet's line nearest `tick`: what lies
    /// before the line goes (`.start`) or what lies after it (`.end`), and what stays sits where it
    /// sat in the song. One undo step. Nil when the line is not inside the part — a trim to the
    /// playhead never makes a part longer.
    public static func trimmed(_ region: AudioRegion, edge: Edge, to tick: Tick, in track: Track, project: Project,
                               snap: SnapGrid) -> [Command]? {
        guard track.regions.contains(where: { $0.id == region.id }),
              let stop = Self.end(of: region, in: project) else { return nil }
        let line = snap.nearest(tick, meter: project.meterMap)
        guard line > region.start, line < stop else { return nil }
        // The line is already on the magnet: the drag it stands for needs no second snap.
        let delta = edge == .start ? line - region.start : line - stop
        return trimmed(region, edge: edge, byTicks: delta, in: track, project: project, snap: .off)
    }

    /// The commands that take a video part out and close the gap it leaves: the removal, then every
    /// part of the track that begins after it, moved up by the time the removed part showed. One
    /// undo step. A part runs at the speed of its file, so the parts are laid by the clock — where
    /// the song is that many seconds earlier — and not by a count of ticks, which a tempo change
    /// would make wrong. Parts before it, other tracks, markers and subtitles do not move.
    ///
    /// A part begins on a whole tick, and after a tempo change the clock rarely falls on one. So
    /// the parts move as the sequence they are: one that touched the part before it (within a
    /// tick, the rounding of a split) is laid where that part now stops, on its end tick, as a
    /// copy is laid after its original — it never begins after the picture before it has ended,
    /// which would be a frame of the film with nothing in it. One that began after a pause, or
    /// while the part before it still showed, keeps that distance in time.
    ///
    /// Nil on any track but a video track, and when another part of the track begins while this
    /// one shows or still runs under it: two parts on top of each other leave no single gap to
    /// close.
    public static func removedClosingGap(_ region: AudioRegion, in track: Track, project: Project) -> [Command]? {
        guard track.kind == .video, track.regions.contains(where: { $0.id == region.id }),
              let file = project.mediaFile(region.media), file.sampleRate > 0, file.sampleRate.isFinite,
              let stop = Self.end(of: region, in: project) else { return nil }
        let others = track.regions.filter { $0.id != region.id }
        // A part cut next to this one may end a tick into it, the rounding of a split.
        guard !others.contains(where: { other in
            other.start >= region.start ? other.start < stop : (Self.end(of: other, in: project) ?? 0) > region.start + 1
        }) else { return nil }
        let map = project.tempoMap
        let began = map.seconds(at: region.start)
        // The part the picture last came from: where it stopped before, by how much it has moved
        // up, where it stops now, and one frame of its file — what a cut rounds its end to.
        var reach = (stop: stop, moved: Double(region.length) / file.sampleRate, ends: began, frame: 1 / file.sampleRate)
        var reached = began + reach.moved
        var commands: [Command] = [.removeRegion(track: track.id, region.id)]
        for later in others.sorted(by: { $0.start < $1.start }) where later.start >= stop {
            guard let media = project.mediaFile(later.media), media.sampleRate > 0, media.sampleRate.isFinite,
                  let laterStop = Self.end(of: later, in: project) else { return nil }
            let was = map.seconds(at: later.start)
            let position: Double
            if later.start >= reach.stop, later.start <= reach.stop + 1 {
                // It touched: the tick the part before it now ends on. That end is whole frames of
                // a file, so it can miss a tick's own time by a frame; within that it is the tick,
                // and a part cut on a bar line stays on one. Otherwise the tick before the end.
                guard let touching = Self.start(touching: reach.ends, frame: reach.frame, map: map) else { return nil }
                position = Double(touching)
            } else {
                position = map.position(atSeconds: was - reach.moved).rounded()
            }
            guard position.isFinite else { return nil }
            let start = Swift.max(region.start, MusicalTime.integer(position))
            if start != later.start {
                commands.append(.moveRegion(track: track.id, later.id, start: start))
            }
            let duration = Double(later.length) / media.sampleRate
            if was + duration > reached {
                let begins = map.seconds(at: start)
                reach = (stop: laterStop, moved: was - begins, ends: begins + duration, frame: 1 / media.sampleRate)
                reached = was + duration
            }
        }
        var scratch = project
        return applied(commands, to: &scratch) ? commands : nil
    }

    /// The tick a part begins on so it touches one whose picture ends at `seconds`, `frame` long
    /// each: that tick's own time when the end misses it by no more than a frame, else the tick before.
    static func start(touching seconds: Double, frame: Double, map: TempoMap) -> Tick? {
        let exact = map.position(atSeconds: seconds), nearest = exact.rounded()
        guard exact.isFinite else { return nil }
        return MusicalTime.integer(abs(map.seconds(atPosition: nearest) - seconds) <= frame + 1e-9 ? nearest : exact.rounded(.down))
    }

    /// The command that joins the placement with every placement touching or overlapping it, and
    /// theirs in turn — the run it sits in. Nil when it stands alone, and when joining would change
    /// what is heard of its takes (`Track.takeGroups(joining:into:asOneClip:)`).
    public static func consolidated(_ placement: Placement, in track: Track) -> Command? {
        joinableRuns(in: track).first { $0.contains(placement.id) }.map { .consolidatePlacements(track: track.id, $0, clip: ClipID()) }
    }

    /// Every placement `consolidated` joins with others: worked out once for a lane, as each of its
    /// blocks asks — a long loop take lies there as hundreds of clips.
    public static func joinable(in track: Track) -> Set<PlacementID> {
        Set(joinableRuns(in: track).joined())
    }

    private static func joinableRuns(in track: Track) -> [[PlacementID]] {
        let lengths = Dictionary(track.clips.lazy.map { ($0.id, $0.length) }, uniquingKeysWith: { first, _ in first })
        let spans: [(PlacementID, Tick, Tick)] = track.placements.compactMap { p in lengths[p.clip].map { (p.id, p.start, p.start + $0) } }
        return runs(of: spans, slack: 0).filter { run in
            guard run.count >= 2, let first = run.first else { return false }
            return (try? track.takeGroups(joining: run.map { ($0.0.rawValue, $0.1..<$0.2) }, into: first.0.rawValue, asOneClip: true)) != nil
        }.map { $0.map(\.0) }
    }

    /// The command that joins the audio region with the pieces it continues or that continue it —
    /// only when that needs no render (`Project.joinedWithoutRendering`) and changes nothing that is
    /// heard of its takes. Nil otherwise.
    public static func consolidated(_ region: AudioRegion, in track: Track, project: Project) -> Command? {
        joinableRuns(in: track, project: project).first { $0.contains(region.id) }.map { .consolidateRegions(track: track.id, $0) }
    }

    /// Every audio region `consolidated` joins with others, worked out once for a lane.
    public static func joinable(in track: Track, project: Project) -> Set<RegionID> {
        Set(joinableRuns(in: track, project: project).joined())
    }

    private static func joinableRuns(in track: Track, project: Project) -> [[RegionID]] {
        let spans: [(RegionID, Tick, Tick)] = track.regions.compactMap { r in end(of: r, in: project).map { (r.id, r.start, $0) } }
        let regions = Dictionary(track.regions.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A split's end can round a tick short of where the next piece starts.
        return runs(of: spans, slack: 1).filter { run in
            guard run.count >= 2, let joined = project.joinedWithoutRendering(run.compactMap { regions[$0.0] }) else { return false }
            return (try? track.takeGroups(joining: run.map { ($0.0.rawValue, $0.1..<Swift.max($0.1, $0.2)) },
                                          into: joined.id.rawValue, asOneClip: false)) != nil
        }.map { $0.map(\.0) }
    }

    /// The spans in runs connected by touching or overlapping (within `slack` ticks), each in order
    /// of start.
    static func runs<ID>(of spans: [(ID, Tick, Tick)], slack: Tick) -> [[(ID, Tick, Tick)]] {
        var result: [[(ID, Tick, Tick)]] = []
        var reach: Tick = .min
        for span in spans.sorted(by: { $0.1 < $1.1 }) {
            if result.isEmpty || span.1 > reach + slack {
                result.append([span])
                reach = span.2
            } else {
                result[result.count - 1].append(span)
                reach = Swift.max(reach, span.2)
            }
        }
        return result
    }
}

extension Project {
    /// What a WAV export renders: a note that plays in a clip placed on an instrument track, or an
    /// audio region on an audio track whose file the song still has. A song with neither — the
    /// four-track starter's empty Beat — rendered a WAV file of no length (critic 2026-10-22).
    /// Notes and regions only, as the render measures its length: a clip that only moves the
    /// wheel or a controller sounds nothing on its own.
    public var arrangementHasSound: Bool {
        tracks.contains { track in
            switch track.kind {
            case .instrument: track.placedClips.contains { clip in clip.notes.contains { $0.start < clip.length } }
            case .audio: track.regions.contains { $0.length > 0 && mediaFile($0.media) != nil }
            case .returnTrack, .video: false
            }
        }
    }

    /// What a MIDI export writes: a note or a controller move inside a clip placed on an
    /// instrument track. Without one the file held empty tracks.
    public var arrangementHasEvents: Bool {
        tracks.contains { track in
            track.kind == .instrument && track.placedClips.contains { clip in
                clip.notes.contains { $0.start < clip.length } || clip.controls.contains { $0.start < clip.length }
            }
        }
    }
}

extension Track {
    /// The clips the arrangement plays, once each however often they are placed.
    fileprivate var placedClips: [Clip] {
        let placed = Set(placements.map(\.clip))
        return clips.filter { placed.contains($0.id) }
    }
}
