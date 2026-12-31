import Foundation

/// What a MIDI file announces about its channels: MPE zones (registered parameter 6) and how far
/// the pitch wheel of a channel reaches (registered parameter 0). A file that announces nothing
/// is read channel by channel, with channel 10 as the drum kit.
struct MPEAnnouncements {
    enum Entry: Equatable {
        /// The zone managed by channel 1 (`manager` 0) or 16 (`manager` 15); 0 members closes it.
        case zone(manager: Int, members: Int)
        /// Full bend of a channel, in cents.
        case bendRange(channel: Int, cents: Int)
    }

    private(set) var entries: [(tick: Tick, entry: Entry)] = []
    private var high = [UInt8](repeating: 127, count: 16)
    private var low = [UInt8](repeating: 127, count: 16)

    var announcesZone: Bool {
        entries.contains { if case .zone = $0.entry { return true } else { return false } }
    }

    /// The controllers that only address a parameter; inside a zone they are no clip controllers.
    static let parameterControllers: Set<Int> = [6, 38, 96, 97, 98, 99, 100, 101]

    mutating func controller(_ number: UInt8, _ value: UInt8, channel: Int, tick: Tick) {
        switch number {
        case 101: high[channel] = value
        case 100: low[channel] = value
        case 98, 99: (high[channel], low[channel]) = (127, 127)
        case 6 where high[channel] == 0 && low[channel] == 6 && (channel == 0 || channel == 15):
            entries.append((tick, .zone(manager: channel, members: Swift.min(Int(value), 15))))
        case 6 where high[channel] == 0 && low[channel] == 0:
            entries.append((tick, .bendRange(channel: channel, cents: Int(value) * 100)))
        case 38 where high[channel] == 0 && low[channel] == 0:
            guard case .bendRange(channel, let cents)? = entries.last(where: {
                if case .bendRange(channel, _) = $0.entry { return true } else { return false }
            })?.entry else { return }
            entries.append((tick, .bendRange(channel: channel, cents: cents / 100 * 100 + Swift.min(Int(value), 99))))
        default: break
        }
    }

    /// The zones in force at `tick`, the first note.
    func zones(at tick: Tick) -> MPEFileZones {
        var zones = MPEFileZones()
        for (at, entry) in entries where at <= tick {
            guard case let .zone(manager, members) = entry else { continue }
            zones.announce(manager: manager, members: members)
        }
        return zones
    }

    mutating func append(_ other: MPEAnnouncements) {
        entries = (entries + other.entries).enumerated()
            .sorted { ($0.element.tick, $0.offset) < ($1.element.tick, $1.offset) }.map(\.element)
    }
}

/// How many member channels the lower (from channel 2 up) and the upper zone (from channel 15 down) have.
public struct MPEFileZones: Equatable, Sendable {
    public private(set) var lower = 0
    public private(set) var upper = 0

    public init() {}

    /// The later announcement keeps its size; the other zone gives way.
    public mutating func announce(manager: Int, members: Int) {
        let members = Swift.min(Swift.max(members, 0), 15)
        if manager == 0 {
            lower = members
            upper = Swift.min(upper, Swift.max(0, 14 - members))
        } else {
            upper = members
            lower = Swift.min(lower, Swift.max(0, 14 - members))
        }
    }

    var isEmpty: Bool { lower == 0 && upper == 0 }
    var managers: [Int] { (lower > 0 ? [0] : []) + (upper > 0 ? [15] : []) }

    public func members(of manager: Int) -> ClosedRange<Int> {
        manager == 0 ? 1...Swift.max(1, lower) : Swift.min(14, 15 - upper)...14
    }

    /// Whether a zone holds this channel, as its manager or as a member.
    func contains(_ channel: Int) -> Bool {
        managers.contains { $0 == channel || members(of: $0).contains(channel) }
    }
}

extension MIDIFileImport {
    /// One instrument per zone: a member channel is one finger, not one instrument, and channel 10
    /// inside a zone is a finger like the others. `rest` is what lies outside every zone.
    static func readingZones(_ parsed: [ParsedTrack]) throws -> (zones: [ImportedTrack], rest: [ParsedTrack], leftOut: Content.NoteExpression) {
        guard parsed.contains(where: { $0.announcements.announcesZone }) else { return ([], parsed, []) }
        // A chunk's own announcement speaks for that chunk. One in a chunk without notes speaks
        // for every chunk that announces nothing itself: the usual shape of a split file.
        var shared = MPEAnnouncements()
        for track in parsed where track.notes.isEmpty { shared.append(track.announcements) }
        var groups: [(announcements: MPEAnnouncements, zones: MPEFileZones, tracks: [Int])] = []
        var followers: [Int] = []
        for (index, track) in parsed.enumerated() where !track.notes.isEmpty {
            if track.announcements.announcesZone {
                let first = track.notes.map(\.note.start).min() ?? 0
                groups.append((track.announcements, track.announcements.zones(at: first), [index]))
            } else {
                followers.append(index)
            }
        }
        if shared.announcesZone, !followers.isEmpty {
            let first = followers.flatMap { parsed[$0].notes.map(\.note.start) }.min() ?? 0
            let zones = shared.zones(at: first)
            var used = Set<Int>()
            // The fingers of one instrument lie on channels of their own; two chunks that play
            // the same channel are two instruments.
            let split = followers.allSatisfy { index in
                Set(parsed[index].notes.map(\.channel)).filter(zones.contains).allSatisfy { used.insert($0).inserted }
            }
            let leaders = parsed.indices.filter { parsed[$0].notes.isEmpty }
            for tracks in split ? [followers] : followers.map({ [$0] }) {
                var announcements = shared
                for index in tracks { announcements.append(parsed[index].announcements) }
                groups.append((announcements, zones, leaders + tracks))
            }
        }

        var result: [ImportedTrack] = []
        var rest = parsed
        var leftOut: Content.NoteExpression = []
        var points = 0
        for group in groups where !group.zones.isEmpty {
            for manager in group.zones.managers {
                let tracks = group.tracks.map { parsed[$0] }
                let played = tracks.filter { track in
                    track.notes.contains { $0.channel == manager || group.zones.members(of: manager).contains($0.channel) }
                }
                guard !played.isEmpty else { continue }
                let zone = try instrument(tracks, manager: manager, members: group.zones.members(of: manager),
                                          announcements: group.announcements, points: &points)
                leftOut.formUnion(zone.leftOut)
                var track = zone.track
                let name = tracks.compactMap(\.name).first
                track.name = group.zones.managers.count == 1 ? name
                    : Names.derived(name ?? "", suffix: manager == 0 ? "Lower Zone" : "Upper Zone")
                result.append(track)
            }
            for index in group.tracks {
                rest[index].notes.removeAll { group.zones.contains($0.channel) }
                for channel in rest[index].controls.keys.filter(group.zones.contains) { rest[index].controls[channel] = nil }
            }
        }
        return (result, rest, leftOut)
    }

    private static func instrument(_ tracks: [ParsedTrack], manager: Int, members: ClosedRange<Int>,
                                   announcements: MPEAnnouncements, points: inout Int) throws
        -> (track: ImportedTrack, leftOut: Content.NoteExpression) {
        func controls(_ channel: Int) -> [ControlChange] {
            tracks.flatMap { $0.controls[channel] ?? [] }.enumerated()
                .sorted { ($0.element.start, $0.offset) < ($1.element.start, $1.offset) }.map(\.element)
        }
        // A zone starts at ±2 semitones on its manager and ±48 on its members, and a range sent
        // on one member counts for all of them.
        var managerRange: [(tick: Tick, cents: Int)] = [(0, 200)]
        var memberRange: [(tick: Tick, cents: Int)] = [(0, 4_800)]
        for (tick, entry) in announcements.entries {
            switch entry {
            case .zone(manager, _):
                managerRange.append((tick, 200))
                memberRange.append((tick, 4_800))
            case .bendRange(manager, let cents): managerRange.append((tick, cents))
            case .bendRange(let channel, let cents) where members.contains(channel): memberRange.append((tick, cents))
            default: break
            }
        }
        func cents(_ ranges: [(tick: Tick, cents: Int)], at tick: Tick) -> Int {
            ranges.last { $0.tick <= tick }?.cents ?? 0
        }

        var leftOut: Content.NoteExpression = []
        var clip: [ControlChange] = []
        for var change in controls(manager) {
            if case .controller(let number) = change.kind, MPEAnnouncements.parameterControllers.contains(number) { continue }
            if change.kind == .pitchBend {
                // A clip's wheel reaches two semitones.
                let away = Double(change.value - ControlChange.bendCentre) * Double(cents(managerRange, at: change.start)) / 200
                let wanted = ControlChange.bendCentre + Int(away.rounded())
                change.value = Swift.min(Swift.max(wanted, 0), 16_383)
                // The top of the wheel is one step short of two semitones.
                if wanted < 0 || wanted > 16_384 { leftOut.insert(.wideBend) }
            }
            clip.append(change)
        }

        var notes = tracks.flatMap { track in track.notes.filter { $0.channel == manager }.map(\.note) }
        if tracks.contains(where: { track in track.pressed.contains { $0 == manager || members.contains($0) } }) { leftOut.insert(.pressure) }
        for channel in members {
            let changes = controls(channel)
            let bends = changes.filter { $0.kind == .pitchBend }
            for change in changes {
                guard case .controller(let number) = change.kind, !MPEAnnouncements.parameterControllers.contains(number) else { continue }
                leftOut.insert(number == 74 ? .slide : (64...69).contains(number) ? .pedal : .controllers)
            }
            for var note in tracks.flatMap({ track in track.notes.filter { $0.channel == channel }.map(\.note) }) {
                // The first bend after the strike; the one before it is where the note starts.
                var low = 0, high = bends.count
                while low < high {
                    let middle = (low + high) / 2
                    if bends[middle].start <= note.start { low = middle + 1 } else { high = middle }
                }
                var curve: [Note.PitchBend] = []
                if low > 0, bends[low - 1].value != ControlChange.bendCentre {
                    curve.append(.init(offset: 0, wheel: bends[low - 1].value, cents: cents(memberRange, at: note.start)))
                }
                for change in bends[low...] {
                    let offset = change.start - note.start
                    guard offset < note.length else { break }
                    points += 1
                    // Fingers that never lift would read the same bends for every note again.
                    guard points <= maximumControls else { throw ReadError.tooManyControls }
                    let point = Note.PitchBend(offset: offset, wheel: change.value, cents: cents(memberRange, at: change.start))
                    if curve.last?.offset == offset { curve.removeLast() }
                    curve.append(point)
                }
                note.pitchBends = curve.isEmpty ? nil : curve
                notes.append(note)
            }
        }
        notes.sort { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
        return (ImportedTrack(name: nil, isDrums: false, notes: notes, controls: clip, channel: UInt8(manager),
                              paddedEnd: tracks.compactMap(\.paddedEnd).max()), leftOut)
    }
}

extension Note.PitchBend {
    /// The point a 14-bit wheel at `wheel` makes on a channel whose full bend is `cents`.
    public init(offset: Tick, wheel: Int, cents: Int) {
        let wheel = Swift.min(Swift.max(wheel, 0), 16_383)
        if cents % 100 == 0, Self.rangeLimits.contains(cents / 100) {
            self.init(offset: offset, value: UInt32(wheel) << 18, range: cents / 100)
            return
        }
        let range = Swift.min(Swift.max((cents + 99) / 100, 1), Self.rangeLimits.upperBound)
        self.init(offset: offset, semitones: Double(wheel - ControlChange.bendCentre) / 8_192 * Double(cents) / 100, range: range)
    }
}
