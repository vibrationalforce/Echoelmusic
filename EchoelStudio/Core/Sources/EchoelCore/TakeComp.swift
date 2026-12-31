import Foundation

public typealias TakeGroupID = Identifier<TakeGroup>

/// A take folder (Recovery 4, 2026-11-04): several takes of one track stacked as lanes, and the
/// comp — which take sounds over which stretch of the timeline. Non-destructive: every take stays
/// as it was recorded, a region on an audio track or a placed clip on an instrument track; the
/// comp is only a list of stretches, each naming a take. Optional inside format 4: a track
/// without takes stores no key, exactly as before, and an earlier build that meets one plays
/// every take as an ordinary region or clip.
public struct TakeGroup: Codable, Equatable, Sendable, Identifiable {
    public var id: TakeGroupID
    /// The takes, oldest first — the lanes from top to bottom: region ids on an audio track,
    /// placement ids on an instrument track. Two at least, each in one group only.
    public var takes: [UUID]
    /// Which take sounds where: rising, never overlapping, each naming one of `takes`. Where no
    /// stretch lies, the group is silent.
    public var comp: [CompSegment]

    public init(id: TakeGroupID = TakeGroupID(), takes: [UUID], comp: [CompSegment]) {
        self.id = id
        self.takes = takes
        self.comp = comp
    }

    /// The most takes one group holds, and the most stretches its comp has: far more than any
    /// session records; the bounds keep a damaged file from carrying millions.
    public static let maximumTakes = 64
    public static let maximumSegments = 4_096
}

/// One stretch of a comp: the take `take` sounds from `start` to `end` (ticks, end excluded).
public struct CompSegment: Codable, Equatable, Hashable, Sendable {
    public var start: Tick
    public var end: Tick
    public var take: UUID

    public init(start: Tick, end: Tick, take: UUID) {
        self.start = start
        self.end = end
        self.take = take
    }

    var range: Range<Tick> { start..<end }
}

/// One take's lane under its track: the folder it is in, and its number on the track from 1.
public struct TakeLaneRow: Hashable, Sendable, Identifiable {
    public let group: TakeGroupID
    public let take: UUID
    public let number: Int
    public var id: UUID { take }
}

public enum TakeComp {
    /// Half the crossfade at a cut between two takes: 5 ms either side, so the outgoing take falls
    /// and the incoming one rises over 10 ms around the cut — short enough not to smear an attack,
    /// long enough that a waveform cut mid-cycle does not click.
    public static let halfCrossfadeSeconds = 0.005

    /// `comp` with nothing chosen under `stretches`, which rise, and everything else as it was.
    static func clearing(_ comp: [CompSegment], under stretches: [Range<Tick>]) -> [CompSegment] {
        var result: [CompSegment] = []
        var next = 0
        for segment in comp {
            while next < stretches.count, stretches[next].upperBound <= segment.start { next += 1 }
            var start = segment.start
            for stretch in stretches[next...].prefix(while: { $0.lowerBound < segment.end }) {
                if stretch.lowerBound > start {
                    result.append(CompSegment(start: start, end: stretch.lowerBound, take: segment.take))
                }
                start = Swift.max(start, stretch.upperBound)
            }
            if start < segment.end { result.append(CompSegment(start: start, end: segment.end, take: segment.take)) }
        }
        return result
    }

    /// The stretch a tap on a take lane chooses: the bar the tap falls in, inside the take.
    public static func stretch(tappedAt tick: Tick, in span: Range<Tick>, meter: MeterMap) -> Range<Tick>? {
        let at = Swift.max(0, tick)
        let bar = meter.barStart(at: at)
        let from = Swift.max(bar, span.lowerBound)
        let to = Swift.min(bar + meter.ticksPerBar(at: at), span.upperBound)
        return from < to ? from..<to : nil
    }

    /// The stretch a swipe along a take lane from `start` to `end` chooses, either direction: both
    /// ends on the grid, inside the take. Nil when nothing is left.
    public static func stretch(swipedFrom start: Tick, to end: Tick, in span: Range<Tick>, snap: SnapGrid,
                               meter: MeterMap) -> Range<Tick>? {
        let from = Swift.max(snap.nearest(Swift.min(start, end), meter: meter), span.lowerBound)
        let to = Swift.min(snap.nearest(Swift.max(start, end), meter: meter), span.upperBound)
        return from < to ? from..<to : nil
    }

    /// The stretches `comp` names `take` for, in order: also those a trim has hidden, which stay
    /// stored for the day the take is drawn out again.
    public static func chosen(_ take: UUID, in comp: [CompSegment]) -> [Range<Tick>] {
        comp.filter { $0.take == take }.map(\.range)
    }

    /// The stretches `take`, lying over `span`, is heard for in `comp`, in order.
    public static func chosen(_ take: UUID, in comp: [CompSegment], within span: Range<Tick>) -> [Range<Tick>] {
        chosen(take, in: comp).map { $0.clamped(to: span) }.filter { !$0.isEmpty }
    }

    /// Touching stretches of one take as one.
    static func merged(_ comp: [CompSegment]) -> [CompSegment] {
        var result: [CompSegment] = []
        for segment in comp {
            if let last = result.last, last.take == segment.take, last.end == segment.start {
                result[result.count - 1].end = segment.end
            } else {
                result.append(segment)
            }
        }
        return result
    }
}

/// The folders of one track. One of their takes at a time is heard at a place, however many of
/// them lie over it: after a run over two folders, or a loop take of more passes than one folder
/// holds. So a stretch is chosen here and nowhere else.
extension [TakeGroup] {
    /// `take` of folder `g` sounds over `stretches`, which rise and lie apart, and alone: what any
    /// folder chose there falls silent under it, and sounds again when it is chosen again.
    mutating func choose(_ take: UUID, in g: Int, over stretches: [Range<Tick>]) {
        for i in indices { self[i].comp = TakeComp.clearing(self[i].comp, under: stretches) }
        self[g].comp += stretches.map { CompSegment(start: $0.lowerBound, end: $0.upperBound, take: take) }
        self[g].comp.sort { $0.start < $1.start }
        self[g].comp = TakeComp.merged(self[g].comp)
    }

    /// `take` of folder `g` sounds over the parts of `stretches` where none of `heard`, what the
    /// folders sound of their takes now, does: an older take that joins fills the gaps and takes
    /// nothing from the takes heard there.
    mutating func fill(_ take: UUID, in g: Int, over stretches: [Range<Tick>], beside heard: [[CompSegment]]) {
        let wanted = stretches.map { CompSegment(start: $0.lowerBound, end: $0.upperBound, take: take) }
        let taken = heard.joined().map(\.range).sorted { $0.lowerBound < $1.lowerBound }
        choose(take, in: g, over: TakeComp.clearing(wanted, under: taken).map(\.range))
    }

    /// The newest take of folder `full` that is one of `under` goes over to folder `g`, as its
    /// first lane and with the stretches that name it. The rest of a full folder stays as it is.
    mutating func handOverNewest(of full: Int, among under: Set<UUID>, to g: Int) {
        guard let newest = self[full].takes.last(where: under.contains) else { return }
        self[g].takes.insert(newest, at: 0)
        self[g].comp += self[full].comp.filter { $0.take == newest }
        self[g].comp.sort { $0.start < $1.start }
        self[full].takes.removeAll { $0 == newest }
        self[full].comp.removeAll { $0.take == newest }
    }
}

extension Track {
    /// The track's take folders; empty while it has none.
    public var takeGroups: [TakeGroup] {
        get { storedTakeGroups ?? [] }
        set { storedTakeGroups = newValue.isEmpty ? nil : newValue }
    }

    public func takeGroupIndex(_ id: TakeGroupID) -> Int? {
        takeGroups.firstIndex { $0.id == id }
    }

    /// A lane for every take, folder after folder, oldest on top. Numbered on from folder to
    /// folder, so no two lanes of the track share a name.
    public var takeLanes: [TakeLaneRow] {
        let takes = takeGroups.flatMap { group in group.takes.map { (group: group.id, take: $0) } }
        return takes.enumerated().map { TakeLaneRow(group: $0.element.group, take: $0.element.take, number: $0.offset + 1) }
    }

    /// The folder `take` is in, if any.
    public func takeGroup(holding take: UUID) -> TakeGroup? {
        takeGroups.first { $0.takes.contains(take) }
    }

    /// Everything this track holds as a take — the regions of an audio track, the placements of an
    /// instrument track — looked up once: a long loop take puts thousands of takes on one track,
    /// and searching the list for each of them is that many squared.
    var heldTakes: Set<UUID> {
        switch kind {
        case .audio: Set(regions.lazy.map(\.id.rawValue))
        case .instrument: Set(placements.lazy.map(\.id.rawValue))
        case .returnTrack, .video: []
        }
    }

    /// The folders that play as folders: two takes or more that this track still holds. A folder
    /// cut down to one take — a song reduced for a bake — plays that take whole.
    var playingTakeGroups: [TakeGroup] {
        guard !takeGroups.isEmpty else { return [] }
        let held = heldTakes
        return takeGroups.filter { $0.takes.lazy.filter(held.contains).count >= 2 }
    }
}

extension Project {
    /// Where take `take` of `track` sounds on the timeline, ticks.
    public func takeSpan(_ take: UUID, on track: Track) -> Range<Tick>? {
        switch track.kind {
        case .audio:
            guard let region = track.regions.first(where: { $0.id.rawValue == take }),
                  let stop = Arranging.end(of: region, in: self), stop > region.start else { return nil }
            return region.start..<stop
        case .instrument:
            guard let placement = track.placements.first(where: { $0.id.rawValue == take }),
                  let stop = Arranging.end(of: placement, in: track), stop > placement.start else { return nil }
            return placement.start..<stop
        case .returnTrack, .video:
            return nil
        }
    }

    /// What each of `groups` sounds of the takes of `track`: its comp, cut to where every take lies
    /// now. A choice past the end of a trimmed take stays in the comp for the day the take is drawn
    /// out again; until then it is a gap (`Track.playedRegions`), and another take may go there.
    func heardComps(of groups: [TakeGroup], on track: Track) -> [[CompSegment]] {
        heardComps(of: groups, within: takeSpans(on: track))
    }

    /// The same with the spans of the track's takes at hand.
    private func heardComps(of groups: [TakeGroup], within spans: [UUID: Range<Tick>]) -> [[CompSegment]] {
        groups.map { group in
            group.comp.compactMap { segment in
                guard let range = spans[segment.take].map(segment.range.clamped), !range.isEmpty else { return nil }
                return CompSegment(start: range.lowerBound, end: range.upperBound, take: segment.take)
            }
        }
    }

    /// The takes of `track` other than `take` whose spans overlap its span: what a new take is
    /// folded with. Regions on an audio track, placements on an instrument track, in track order.
    func takes(overlapping take: UUID, on track: Track) -> [UUID] {
        guard let span = takeSpan(take, on: track) else { return [] }
        let ids: [UUID] = switch track.kind {
        case .audio: track.regions.map(\.id.rawValue)
        case .instrument: track.placements.map(\.id.rawValue)
        case .returnTrack, .video: []
        }
        let spans = takeSpans(on: track)
        return ids.filter { id in
            guard id != take, let other = spans[id] else { return false }
            return other.overlaps(span)
        }
    }

    /// `takeSpan` for every take of `track` in one pass over it: the first region or placement of
    /// an id speaks for it, and a placement's clip is the first of its id, as `takeSpan` reads them.
    private func takeSpans(on track: Track) -> [UUID: Range<Tick>] {
        let count = track.kind == .audio ? track.regions.count : track.placements.count
        var spans = [UUID: Range<Tick>](minimumCapacity: count)
        var seen = Set<UUID>(minimumCapacity: count)
        switch track.kind {
        case .audio:
            for region in track.regions where seen.insert(region.id.rawValue).inserted {
                guard let stop = Arranging.end(of: region, in: self), stop > region.start else { continue }
                spans[region.id.rawValue] = region.start..<stop
            }
        case .instrument:
            let lengths = Dictionary(track.clips.lazy.map { ($0.id, $0.length) }, uniquingKeysWith: { first, _ in first })
            for placement in track.placements where seen.insert(placement.id.rawValue).inserted {
                guard let length = lengths[placement.clip] else { continue }
                let stop = placement.start + length
                guard stop > placement.start else { continue }
                spans[placement.id.rawValue] = placement.start..<stop
            }
        case .returnTrack, .video:
            break
        }
        return spans
    }

    /// Takes that no longer exist leave their folders, with the stretches that named them; a
    /// folder down to one take is no folder (`rehousingLoneTakes`). Run after every command
    /// (`Command.apply`), so a deleted region, placement or track never leaves a folder naming it.
    /// A song that needs nothing is not touched, so its storage is not copied.
    mutating func pruneTakeGroups() {
        for t in tracks.indices where !tracks[t].takeGroups.isEmpty {
            let track = tracks[t]
            let held = track.heldTakes
            var seen = Set<UUID>(minimumCapacity: held.count)
            var groups: [TakeGroup] = []
            for var group in track.takeGroups {
                group.takes = group.takes.filter { held.contains($0) && seen.insert($0).inserted }
                let kept = Set(group.takes)
                group.comp = group.comp.filter { kept.contains($0.take) }
                if !group.takes.isEmpty { groups.append(group) }
            }
            if groups.contains(where: { $0.takes.count == 1 }) { groups = rehousingLoneTakes(of: groups, on: track) }
            if groups != track.takeGroups { tracks[t].takeGroups = groups }
        }
    }

    /// `groups` without a folder of one take. A take left alone is a plain part again and plays
    /// whole. Where it lies over takes of another folder it stays a take: a plain part would sound
    /// against the one chosen there, and have no lane to choose it on. It joins the nearest folder
    /// with room, so the lanes keep their order, and is heard where nothing else is chosen. Where
    /// they are all full it keeps its own folder, with the newest take of the nearest one.
    private func rehousingLoneTakes(of groups: [TakeGroup], on track: Track) -> [TakeGroup] {
        var groups = groups
        var i = 0
        while i < groups.count {
            guard groups[i].takes.count == 1 else {
                i += 1
                continue
            }
            let take = groups[i].takes[0]
            let under = Set(takes(overlapping: take, on: track))
            let near = groups.indices.filter { $0 != i && groups[$0].takes.contains(where: under.contains) }
                .sorted { Swift.abs($0 - i) < Swift.abs($1 - i) }
            guard let nearest = near.first, let span = takeSpan(take, on: track) else {
                groups.remove(at: i)
                continue
            }
            // Its whole span, and what a trim has hidden of its choices beyond it.
            let stretches = (TakeComp.clearing(groups[i].comp, under: [span]).map(\.range) + [span]).sorted { $0.lowerBound < $1.lowerBound }
            groups[i].comp = []
            let home: Int
            if let open = near.first(where: { groups[$0].takes.count < TakeGroup.maximumTakes }) {
                groups[open].takes.insert(take, at: open > i ? 0 : groups[open].takes.count)
                home = open
            } else {
                groups.handOverNewest(of: nearest, among: under, to: i)
                home = i
            }
            var filled = groups
            filled.fill(take, in: home, over: stretches, beside: heardComps(of: groups, on: track))
            // A comp of more stretches than it may have would not open again: rather a silent lane.
            if filled.allSatisfy({ $0.comp.count <= TakeGroup.maximumSegments }) { groups = filled }
            if home == i { i += 1 } else { groups.remove(at: i) }
        }
        return groups
    }

    /// A track's folders as the editor keeps them: only an audio or an instrument track has any;
    /// unique folder ids; two to `maximumTakes` takes each, each a region or placement of the
    /// track and in one folder only; a comp of rising, non-overlapping stretches inside the song,
    /// each naming a take of its folder.
    static func validateTakeGroups(of track: Track) throws {
        guard !track.takeGroups.isEmpty else { return }
        guard track.kind == .audio || track.kind == .instrument else {
            throw invalid("takeGroups", "only an audio or an instrument track records takes")
        }
        var groupIDs = Set<TakeGroupID>(), takes = Set<UUID>()
        let held = track.heldTakes
        for group in track.takeGroups {
            guard groupIDs.insert(group.id).inserted else { throw CommandError.duplicateID(group.id.description) }
            guard (2...TakeGroup.maximumTakes).contains(group.takes.count) else {
                throw invalid("takeGroups", "a folder holds 2…\(TakeGroup.maximumTakes) takes")
            }
            for take in group.takes {
                guard takes.insert(take).inserted else { throw invalid("takeGroups", "a take is in two folders, or twice in one") }
                guard held.contains(take) else { throw invalid("takeGroups", "a take names nothing on its track") }
            }
            guard group.comp.count <= TakeGroup.maximumSegments else {
                throw invalid("takeGroups", "a comp has more than \(TakeGroup.maximumSegments) stretches")
            }
            var previous: Tick = 0
            for segment in group.comp {
                guard segment.start >= previous, segment.start < segment.end, segment.end <= MusicalTime.maximumTick else {
                    throw invalid("takeGroups", "a comp's stretches rise from 0, never overlap and end inside the song")
                }
                guard group.takes.contains(segment.take) else { throw invalid("takeGroups", "a comp names a take of another folder") }
                previous = segment.end
            }
        }
    }
}

// MARK: - Editing (through the commands)

extension Track {
    /// A take cut in two at `tick` (Split): the part after the cut, `tail`, joins the folder right
    /// after the take, and the comp's stretches of the take past the cut name it — the folder
    /// sounds as before. Refused in a full folder: one take more, and the saved song does not open.
    /// A refusal changes nothing.
    mutating func splitTake(_ head: UUID, at tick: Tick, into tail: UUID) throws {
        guard let g = takeGroups.firstIndex(where: { $0.takes.contains(head) }),
              let at = takeGroups[g].takes.firstIndex(of: head) else { return }
        var group = takeGroups[g]
        guard group.takes.count < TakeGroup.maximumTakes else {
            throw Project.invalid("at", "the take folder is full (\(TakeGroup.maximumTakes) takes)")
        }
        group.takes.insert(tail, at: at + 1)
        var comp: [CompSegment] = []
        for segment in group.comp {
            guard segment.take == head, segment.end > tick else {
                comp.append(segment)
                continue
            }
            if segment.start < tick { comp.append(CompSegment(start: segment.start, end: tick, take: head)) }
            comp.append(CompSegment(start: Swift.max(segment.start, tick), end: segment.end, take: tail))
        }
        group.comp = comp
        var track = self
        track.takeGroups[g] = group
        try Project.validateTakeGroups(of: track)
        self = track
    }

    /// The track's folders once `parts` are joined into one, `kept` (Consolidate). A folder that holds
    /// further takes goes on, with the joined part in the lane of the first of them, heard where they
    /// were: left out, it would leave a folder of rejected takes, and the last of those would sound
    /// again. `asOneClip`: their notes become one list, so a take of them that is not heard whole would
    /// sound where it was silent. Throws where joining would change what is heard.
    func takeGroups(joining parts: [(id: UUID, span: Range<Tick>)], into kept: UUID, asOneClip: Bool) throws -> [TakeGroup] {
        let ids = Set(parts.map(\.id))
        let goingOn = takeGroups.indices.filter { g in
            let takes = takeGroups[g].takes
            return takes.contains(where: ids.contains) && !takes.allSatisfy(ids.contains)
        }
        guard goingOn.count <= 1 else {
            throw Project.invalid("takes", "the parts are takes of two folders. Unfold the takes of one of them first.")
        }
        var heard: [Range<Tick>] = [], areWhole = true
        for part in parts where !part.span.isEmpty {
            guard let folder = takeGroup(holding: part.id) else {
                heard.append(part.span)
                continue
            }
            let chosen = TakeComp.chosen(part.id, in: folder.comp, within: part.span)
            areWhole = areWhole && chosen == [part.span]
            heard += chosen
        }
        guard areWhole || (!asOneClip && !goingOn.isEmpty) else {
            throw Project.invalid("takes", "a take of them is not heard whole. Use the whole take, or unfold the takes, first.")
        }
        guard let g = goingOn.first, let lane = takeGroups[g].takes.firstIndex(where: ids.contains) else { return takeGroups }
        // A split's end can round a tick short of where the next part starts: no gap.
        var stretches: [Range<Tick>] = []
        for next in heard.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = stretches.last, next.lowerBound <= last.upperBound + 1 {
                stretches[stretches.count - 1] = last.lowerBound..<Swift.max(last.upperBound, next.upperBound)
            } else {
                stretches.append(next)
            }
        }
        var groups = takeGroups
        groups[g].takes[lane] = kept
        for i in groups.indices {
            groups[i].takes = groups[i].takes.enumerated().filter { (i == g && $0.offset == lane) || !ids.contains($0.element) }.map(\.element)
            groups[i].comp.removeAll { ids.contains($0.take) }
        }
        groups.choose(kept, in: g, over: stretches)
        // One stretch more than a comp may have, and the saved song does not open.
        guard groups.allSatisfy({ $0.comp.count <= TakeGroup.maximumSegments }) else {
            throw Project.invalid("takes", "the take folder already has \(TakeGroup.maximumSegments) stretches. Unfold the takes first.")
        }
        return groups.filter { !$0.takes.isEmpty }
    }
}

extension Project {
    /// `foldTake`: the take joins the folder it is recorded over, with every loose take it
    /// overlaps, or opens a new folder `newGroup` with them, and sounds over its whole span. Older
    /// takes that join fill only where none of the takes is heard. A folder without room for all of
    /// them takes none: the new folder then holds the loose takes and the new one, or, where
    /// nothing lies loose, the full folder's newest take and the new one. More loose takes than
    /// one folder holds, left by one that was unfolded, fill further folders first. So a take that
    /// lies over another always has its lane, and one of them at a time is heard. Any folder it
    /// does not join falls silent under it.
    mutating func foldTake(_ take: UUID, on trackID: TrackID, newGroup: TakeGroupID) throws {
        let t = try requireTrack(trackID)
        var track = tracks[t]
        guard track.kind == .audio || track.kind == .instrument else {
            throw Self.invalid("track", "only an audio or an instrument track records takes")
        }
        guard let span = takeSpan(take, on: track) else {
            throw Self.invalid("take", "names no region or placement of the track")
        }
        let others = takes(overlapping: take, on: track)
        guard !others.isEmpty else { return }
        var groups = track.takeGroups
        let under = Set(others)
        let crossed = groups.indices.filter { groups[$0].takes.contains(where: under.contains) }
        let grouped = Set(groups.lazy.flatMap(\.takes))
        var free = others.filter { !grouped.contains($0) }
        // The folders heard where the take was recorded: the one it goes on from is among them.
        let sounding = heardComps(of: groups, on: track)
        let heard = crossed.filter { i in
            sounding[i].contains { $0.start < span.upperBound && $0.end > span.lowerBound }
        }
        let from = heard.isEmpty ? crossed : heard
        let joined: Int
        if let held = groups.firstIndex(where: { $0.takes.contains(take) }) {
            joined = held
        } else if let open = from.first(where: { groups[$0].takes.count + free.count < TakeGroup.maximumTakes }) {
            joined = open
        } else {
            guard !groups.contains(where: { $0.id == newGroup }) else { throw CommandError.duplicateID(newGroup.description) }
            while free.count >= TakeGroup.maximumTakes {
                // Named after one of its takes: a command makes up no id of its own.
                let oldest = Array(free.prefix(TakeGroup.maximumTakes - 1))
                let name = oldest.first { take in !groups.contains { $0.id.rawValue == take } } ?? newGroup.rawValue
                groups.append(TakeGroup(id: TakeGroupID(name), takes: oldest, comp: []))
                for other in oldest {
                    guard let otherSpan = takeSpan(other, on: track) else { continue }
                    groups.fill(other, in: groups.count - 1, over: [otherSpan], beside: heardComps(of: groups, on: track))
                }
                free.removeFirst(oldest.count)
            }
            groups.append(TakeGroup(id: newGroup, takes: [], comp: []))
            joined = groups.count - 1
            if free.isEmpty, let full = from.last { groups.handOverNewest(of: full, among: under, to: joined) }
        }
        groups[joined].takes.removeAll { $0 == take }
        for other in free.prefix(TakeGroup.maximumTakes - 1 - groups[joined].takes.count) {
            groups[joined].takes.append(other)
            guard let otherSpan = takeSpan(other, on: track) else { continue }
            groups.fill(other, in: joined, over: [otherSpan], beside: heardComps(of: groups, on: track))
        }
        // The new take last: the bottom lane, and what sounds over its span.
        groups[joined].takes.append(take)
        groups.choose(take, in: joined, over: [span])
        track.takeGroups = groups
        try Self.validateTakeGroups(of: track)
        tracks[t] = track
    }

    /// Take `take` of the track at `t` moves by `delta` ticks, and the stretches chosen of it move
    /// with it; the other lanes stay in song time. Refused where another take is heard, in
    /// whichever folder. What a trim has hidden, of this take or another, neither refuses a move
    /// nor comes back over it. Nothing changes before all of it is checked.
    mutating func moveComp(of take: UUID, onTrackAt t: Int, by delta: Tick) throws {
        var track = tracks[t]
        var groups = track.takeGroups
        guard delta != 0, let g = groups.firstIndex(where: { $0.takes.contains(take) }), let span = takeSpan(take, on: track) else { return }
        let chosen = TakeComp.chosen(take, in: groups[g].comp), heard = TakeComp.chosen(take, in: groups[g].comp, within: span)
        guard heard.allSatisfy({ $0.lowerBound >= -delta && $0.upperBound <= MusicalTime.maximumTick - delta }) else {
            throw Self.invalid("start", "moving this take would put a selected part outside the song")
        }
        // What a trim has hidden may lie outside the song now: only what is left of it goes along.
        func moved(_ stretches: [Range<Tick>]) -> [Range<Tick>] {
            stretches.compactMap { stretch in
                let start = Swift.max(0, stretch.lowerBound + delta), end = Swift.min(MusicalTime.maximumTick, stretch.upperBound + delta)
                return start < end ? start..<end : nil
            }
        }
        let sounding = moved(heard)
        groups[g].comp.removeAll { $0.take == take }
        let others = heardComps(of: groups, on: track)
        guard others.allSatisfy({ TakeComp.clearing($0, under: sounding) == $0 }) else {
            throw Self.invalid("start", "another take is selected there. Choose a free stretch or unfold the takes first.")
        }
        groups.fill(take, in: g, over: moved(chosen), beside: others)
        track.takeGroups = groups
        try Self.validateTakeGroups(of: track)
        tracks[t] = track
    }

    /// Where takes lay before a command that can move one of their edges outward.
    struct TakeEdges {
        /// By track, by take.
        var spans: [Int: [UUID: Range<Tick>]]
        /// The edge that moves. In the middle of an edit at the start the end moves as well, and back.
        var edge = Arranging.Edge.end
        /// It moves with the tempo, not with an edit of the take: the take then sounds on from where
        /// it was heard, up to the next one, and never comes back behind it.
        var byTempo = false
    }

    /// The edges `command` can move, as they lie before it. Nil for every other command, and where no
    /// folder is concerned.
    func takeEdges(before command: Command) -> TakeEdges? {
        func one(_ take: UUID, on track: TrackID, _ edge: Arranging.Edge = .end) -> TakeEdges? {
            guard let t = trackIndex(track), tracks[t].takeGroup(holding: take) != nil,
                  let span = takeSpan(take, on: tracks[t]) else { return nil }
            return TakeEdges(spans: [t: [take: span]], edge: edge)
        }
        switch command {
        case .setTempo, .setTempoChange, .removeTempoChange, .setTempoCurve:
            return takeEnds()
        case let .setClipLength(clip, _):
            guard let t = clipLocation(clip)?.track, !tracks[t].takeGroups.isEmpty else { return nil }
            let placed = Set(tracks[t].placements.lazy.filter { $0.clip == clip }.map(\.id.rawValue))
            return TakeEdges(spans: [t: takeSpans(on: tracks[t]).filter { placed.contains($0.key) }])
        case let .trimPlacementStart(track, id, _):
            return one(id.rawValue, on: track, .start)
        case let .trimRegionStart(track, id, _):
            return one(id.rawValue, on: track, .start)
        case let .setRegionWarp(track, id, _, _):
            return one(id.rawValue, on: track)
        case let .trimRegion(track, id, offset, _):
            // With another offset it is half of an edit at the start (`trimRegionStart` ends it).
            guard let region = self.track(track)?.regions.first(where: { $0.id == id }), region.offset == offset else { return nil }
            return one(id.rawValue, on: track)
        case let .moveRegion(track, id, start):
            // In ticks it lasts longer where the song is faster. Its choice moves along (`moveComp`).
            guard (0...MusicalTime.maximumTick).contains(start),
                  let t = trackIndex(track), let span = one(id.rawValue, on: track)?.spans[t]?[id.rawValue] else { return nil }
            return TakeEdges(spans: [t: [id.rawValue: start..<(start + (span.upperBound - span.lowerBound))]], byTempo: true)
        default:
            return nil
        }
    }

    /// Where every audio take in a folder ends: the edges a tempo moves.
    private func takeEnds() -> TakeEdges? {
        var spans: [Int: [UUID: Range<Tick>]] = [:]
        for t in tracks.indices where tracks[t].kind == .audio && !tracks[t].takeGroups.isEmpty { spans[t] = takeSpans(on: tracks[t]) }
        return spans.isEmpty ? nil : TakeEdges(spans: spans, byTempo: true)
    }

    /// A take heard to its edge is heard to it where the edge lies now, further out: drawn longer,
    /// repeated, set to another speed, or a recording that lasts more bars at a faster tempo. As a
    /// part outside a folder is, it is heard where it is drawn. It takes nothing from another take
    /// heard there. An edge that came nearer changes nothing: what lies past it stays stored.
    mutating func followTakeEdges(_ edges: TakeEdges) {
        for (t, before) in edges.spans where tracks.indices.contains(t) {
            let track = tracks[t], now = takeSpans(on: track)
            var groups = track.takeGroups
            // The later take first: where two copies of one clip grow over one place, it is the one that goes on.
            for (take, was) in before.sorted(by: { ($0.value.lowerBound, $0.key.uuidString) > ($1.value.lowerBound, $1.key.uuidString) }) {
                guard let span = now[take], let g = groups.firstIndex(where: { $0.takes.contains(take) }) else { continue }
                var gained: Range<Tick>
                switch edges.edge {
                case .start: gained = span.lowerBound..<Swift.max(span.lowerBound, Swift.min(was.lowerBound, span.upperBound))
                case .end: gained = Swift.min(span.upperBound, Swift.max(was.upperBound, span.lowerBound))..<span.upperBound
                }
                // A take may reach past the longest song, a comp may not: such a song would not open again.
                gained = gained.clamped(to: 0..<MusicalTime.maximumTick)
                let edge = edges.edge == .start ? was.lowerBound : was.upperBound - 1
                guard !gained.isEmpty, TakeComp.chosen(take, in: groups[g].comp).contains(where: { $0.contains(edge) }) else { continue }
                let heard = heardComps(of: groups, within: now)
                if edges.byTempo, let next = heard.joined().filter({ $0.take != take && $0.end > gained.lowerBound }).map(\.start).min() {
                    gained = gained.lowerBound..<Swift.max(gained.lowerBound, Swift.min(gained.upperBound, next))
                }
                var filled = groups
                filled.fill(take, in: g, over: [gained], beside: heard)
                // A comp of more stretches than it may have would not open again: rather silent there.
                if filled.allSatisfy({ $0.comp.count <= TakeGroup.maximumSegments }) { groups = filled }
            }
            if groups != track.takeGroups { tracks[t].takeGroups = groups }
        }
    }

    /// The song as a followed clock or Flow plays it, at another tempo than `song`, which it was made
    /// from: a take heard to its end in the song is heard to its end here too, as after setting that
    /// tempo in the song (`followTakeEdges`). What is played, never stored.
    public func keepingTakeEnds(of song: Project) -> Project {
        guard tempoMap != song.tempoMap, tracks.count == song.tracks.count, let edges = song.takeEnds() else { return self }
        var played = self
        played.followTakeEdges(edges)
        return played
    }

    /// `compTake`: take `take` of folder `group` sounds over `start ..< end`, and alone: what any
    /// other folder of the track chose there falls silent under it, as under a new take
    /// (`foldTake`).
    mutating func compTake(_ take: UUID, in group: TakeGroupID, on trackID: TrackID, from start: Tick, to end: Tick) throws {
        let t = try requireTrack(trackID)
        var track = tracks[t]
        guard let g = track.takeGroupIndex(group) else {
            throw Self.invalid("group", "no such take folder on the track")
        }
        guard track.takeGroups[g].takes.contains(take) else { throw Self.invalid("take", "is not a take of the folder") }
        guard start >= 0, start < end, end <= MusicalTime.maximumTick else {
            throw Self.invalid("end", "the stretch runs from 0 or later to after its start, inside the song")
        }
        guard let span = takeSpan(take, on: track), start >= span.lowerBound, end <= span.upperBound else {
            throw Self.invalid("take", "the selection must stay within the take")
        }
        track.takeGroups.choose(take, in: g, over: [start..<end])
        try Self.validateTakeGroups(of: track)
        tracks[t] = track
    }
}

// MARK: - Playing a comp

extension Track {
    /// The audio regions the track plays: each region outside a folder as it is, and for each
    /// folder the pieces of its takes its comp chooses — at a cut between two takes the outgoing
    /// one falls and the incoming one rises over `TakeComp.halfCrossfadeSeconds` either side, with
    /// equal power, whether the two lie in one folder or in two; where a piece meets silence it
    /// rises or falls over the same span, unless it is the take's own edge, which keeps the take's
    /// own fade. Compiled off the render thread; the engine and the export both play this list, so
    /// they play the same comp.
    public func playedRegions(in project: Project) -> [AudioRegion] {
        let groups = kind == .audio ? playingTakeGroups : []
        guard !groups.isEmpty else { return regions }
        let grouped = Set(groups.flatMap(\.takes))
        var result = regions.filter { !grouped.contains($0.id.rawValue) }
        let playing = groups.flatMap { group in
            // Trim only the playback copy, before deciding which cuts can crossfade. A stored
            // choice outside its take stays available for extension but must sound like a gap.
            group.comp.compactMap { choice -> (region: AudioRegion, segment: CompSegment, stop: Tick)? in
                guard let region = regions.first(where: { $0.id.rawValue == choice.take }),
                      let stop = Arranging.end(of: region, in: project) else { return nil }
                var segment = choice
                segment.start = Swift.max(segment.start, region.start)
                segment.end = Swift.min(segment.end, stop)
                guard segment.start < segment.end else { return nil }
                return (region, segment, stop)
            }
        }
        // What meets a stretch at its cut, in its own folder or in another of the track.
        let ending = Dictionary(playing.map { ($0.segment.end, $0.region) }, uniquingKeysWith: { first, _ in first })
        let starting = Dictionary(playing.map { ($0.segment.start, $0.region) }, uniquingKeysWith: { first, _ in first })
        for (region, segment, stop) in playing {
            // A cut between two parts of one recording that a split left side by side is no cut:
            // the file runs on, so nothing fades there.
            let crossIn = ending[segment.start].map { !Self.continues($0, into: region, at: segment.start, in: project) } ?? false
            let crossOut = starting[segment.end].map { !Self.continues(region, into: $0, at: segment.end, in: project) } ?? false
            if let piece = Self.piece(of: region, segment, stop: stop, crossIn: crossIn, crossOut: crossOut, in: project) {
                result.append(piece)
            }
        }
        // Stable, so a plain region keeps its place among those starting on its tick.
        return result.enumerated().sorted { $0.element.start != $1.element.start ? $0.element.start < $1.element.start : $0.offset < $1.offset }
            .map(\.element)
    }

    /// Whether `next` carries on `previous`'s file at `tick` without a break: one file, `previous`
    /// ending and `next` starting there, the frames following on.
    static func continues(_ previous: AudioRegion, into next: AudioRegion, at tick: Tick, in project: Project) -> Bool {
        previous.media == next.media && previous.offset + previous.length == next.offset
            && next.start == tick && Arranging.end(of: previous, in: project).map { Swift.abs($0 - tick) <= 1 } == true
            && previous.warpBPM == next.warpBPM && previous.warpMode == next.warpMode
            && previous.playedTransposeCents == next.playedTransposeCents
    }

    /// Half a crossfade at `tick`, in ticks of the tempo there; at least one.
    static func halfCrossfadeTicks(at tick: Tick, in project: Project) -> Tick {
        let bpm = project.tempoMap.bpm(at: Swift.max(0, tick))
        let ticks = TakeComp.halfCrossfadeSeconds * bpm / 60 * Double(MusicalTime.ticksPerQuarter)
        guard ticks.isFinite, ticks > 0 else { return 1 }
        return Swift.max(1, Tick(ticks.rounded(.up)))
    }

    /// The part of `region` that `segment` chooses, as a region of its own.
    private static func piece(of region: AudioRegion, _ segment: CompSegment, stop: Tick,
                              crossIn: Bool, crossOut: Bool, in project: Project) -> AudioRegion? {
        let half = { (tick: Tick) -> Tick in halfCrossfadeTicks(at: tick, in: project) }
        let from = Swift.max(region.start, crossIn ? segment.start - half(segment.start) : segment.start)
        let to = Swift.min(stop, crossOut ? segment.end + half(segment.end) : segment.end)
        guard from < to else { return nil }
        func frames(_ tick: Tick) -> Int? {
            if tick <= region.start { return 0 }
            if tick >= stop { return region.length }
            guard let value = project.fileFrames(of: region, at: tick), value.isFinite else { return nil }
            return Swift.min(Swift.max(Int(value.rounded()), 0), region.length)
        }
        guard let first = frames(from), let last = frames(to), last > first else { return nil }
        var piece = region
        piece.start = from
        piece.offset = region.offset + first
        piece.length = last - first
        // Rising: the take's own fade where the piece starts with the take; over the crossfade at a
        // cut; over one crossfade's length where it comes in out of silence.
        if from == region.start {
            piece.fadeIn = region.fadeIn
        } else {
            let peak = crossIn ? segment.start + half(segment.start) : from + 2 * half(from)
            piece.fadeIn = frames(Swift.min(peak, to)).map { $0 - first }
            piece.fadeInCurve = .equalPower
        }
        if to == stop {
            let own = region.effectiveFades.fadeOut
            piece.fadeOut = own > 0 ? Swift.min(own, piece.length) : nil
        } else {
            let fall = crossOut ? segment.end - half(segment.end) : to - 2 * half(to)
            piece.fadeOut = frames(Swift.max(fall, from)).map { last - $0 }
            piece.fadeOutCurve = .equalPower
        }
        // Held inside the piece, the rise first ("in wins"), as every region's are.
        let (rise, fallFrames) = piece.effectiveFades
        piece.fadeIn = rise > 0 ? rise : nil
        piece.fadeOut = fallFrames > 0 ? fallFrames : nil
        return piece
    }
}
