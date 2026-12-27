import Foundation

/// The take of the earlier Echoelmusic app: what its piano roll played, apart from any song beside
/// it. A take holds the one bar that sounded as it was saved (`notes`, with the mixer already in
/// its velocities) and the bars its composer wrote (`rawTake.bars`, each in its own bar's time,
/// before the mixer). `LegacySharedTake` reads one from a shared file, `LegacySong` one from a row
/// of the library.
struct LegacyTake: Sendable {
    /// Its tracks here, in this order. The earlier app knew no other role.
    static let roles = ["harmony", "lead", "bass"]
    /// Four quarters of the earlier app: it counted every bar of a take as one of 4/4.
    static let ticksPerBar: Tick = 4 * LegacySong.ticksPerQuarter

    /// A note as the earlier app wrote it, with the values its own reader gave a missing field.
    struct Event: Decodable, Sendable {
        var id: UUID
        var role: String
        var pitch: Int
        var startTick: Tick
        var lengthTicks: Tick
        var velocity: Float
        let hasOperators: Bool
        let hasMPE: Bool

        private enum CodingKeys: String, CodingKey {
            case id, role, pitch, startTick, lengthTicks, startStep, lengthSteps, velocity, operators, mpe
        }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            /// Ticks, or the sixteenth steps a take saved before the tick fields holds.
            func ticks(_ key: CodingKeys, orSteps steps: CodingKeys, fallback: Tick) throws -> Tick {
                if let ticks = try fields.decodeIfPresent(Tick.self, forKey: key) { return ticks }
                let count = try fields.decodeIfPresent(Tick.self, forKey: steps) ?? fallback
                return LegacySong.steps(count) ?? .max
            }
            id = try fields.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            role = try fields.decodeIfPresent(String.self, forKey: .role) ?? "harmony"
            pitch = try fields.decode(Int.self, forKey: .pitch)
            startTick = try ticks(.startTick, orSteps: .startStep, fallback: 0)
            lengthTicks = try ticks(.lengthTicks, orSteps: .lengthSteps, fallback: 1)
            velocity = try fields.decodeIfPresent(Float.self, forKey: .velocity) ?? 0.8
            hasOperators = fields.contains(.operators)
            hasMPE = fields.contains(.mpe)
        }
    }

    /// The composer's bars. A note that cannot be read is one missing note, as in the earlier app.
    struct Composed: Decodable, Sendable {
        var bars: [[LegacySong.Lenient<Event>]]
        var events: [[Event]] { bars.map { $0.compactMap(\.value) } }
    }

    /// The notes of each role in this format's ticks, from the start of the take.
    private(set) var parts: [String: [Note]] = [:]
    private(set) var length: Tick

    /// `length` is the shortest the take gets; a note that ends later makes it longer.
    init(length: Tick) {
        self.length = length
    }

    enum Outcome { case placed, silent, impossible }

    /// Adds one note. One without velocity is left out; one no song can hold leaves the take as it was.
    mutating func add(_ event: Event) -> Outcome {
        guard Note.pitchRange.contains(event.pitch), (0...1).contains(event.velocity),
              let start = LegacySong.converted(event.startTick), let duration = LegacySong.converted(event.lengthTicks),
              duration > 0, start <= MusicalTime.maximumTick - duration else { return .impossible }
        guard event.velocity > 0 else { return .silent }
        guard Self.roles.contains(event.role) else { return .impossible }
        parts[event.role, default: []].append(Note(id: NoteID(event.id), pitch: event.pitch,
                                                   velocity: Swift.max(1, Int(event.velocity * 127)),
                                                   start: start, length: duration))
        length = Swift.max(length, start + duration)
        return .placed
    }

    /// A track per role with one clip at the start of the song.
    func place(in song: inout Project, muted: Bool = false) throws {
        for role in Self.roles {
            guard let notes = parts[role], !notes.isEmpty else { continue }
            let track = TrackID(), clip = ClipID()
            try Command.addTrack(id: track, name: role.capitalized, kind: .instrument, index: nil).apply(to: &song)
            try Command.createClip(track: track, id: clip, name: role.capitalized, length: length).apply(to: &song)
            try Command.addNotes(clip, notes).apply(to: &song)
            try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &song)
            if muted { try Command.setMute(track, true).apply(to: &song) }
        }
    }

    /// Ends the take on a bar line, as the earlier app looped it.
    mutating func fillLastBar() {
        let bar = Self.ticksPerBar * LegacySong.scale
        let (full, overflow) = ((length + bar - 1) / bar).multipliedReportingOverflow(by: bar)
        if !overflow, full <= MusicalTime.maximumTick { length = full }
    }

    /// Whether `clip` of the earlier app's song holds every note of this take. Its mixer may have
    /// given them other levels there.
    func isIn(_ clip: LegacySong.Clip) -> Bool {
        struct Place: Hashable { var pitch: Int; var start: Tick }
        let there = Set((clip.melody?.notes ?? []).compactMap(\.value).compactMap { note -> Place? in
            guard let old = note.startTick ?? LegacySong.steps(note.startStep ?? 0),
                  let start = LegacySong.converted(old) else { return nil }
            return Place(pitch: note.pitch, start: start)
        })
        return parts.values.joined().allSatisfy { there.contains(Place(pitch: $0.pitch, start: $0.start)) }
    }

    /// The take's notes as bytes that are the same on every launch and every platform.
    var identity: Data {
        Data(Self.roles.flatMap { role in
            (parts[role] ?? []).map { "\(role) \($0.pitch) \($0.start) \($0.length) \($0.velocity);" }
        }.joined().utf8)
    }

    // MARK: - Several bars

    /// The composer's bars one after the other, as the earlier app played a take of several bars it
    /// opened; nil for one it played as the single bar that sounded, with fewer than two bars or an
    /// empty first one. The bars were kept from before the mixer: each role gets the level it has in
    /// the bar that sounded, read from the notes both hold.
    static func arrangement(of bars: [[Event]], sounding: [Event]) -> [Event]? {
        guard bars.count > 1, bars.first?.isEmpty == false else { return nil }
        var levels: [String: Float] = [:]
        for role in roles { levels[role] = level(of: role, in: sounding, from: bars) }
        var used = Set<UUID>()
        var out: [Event] = []
        for (number, bar) in bars.enumerated() {
            for event in bar {
                var placed = event
                let (start, overflow) = event.startTick.addingReportingOverflow(Tick(number) * ticksPerBar)
                placed.startTick = overflow ? .max : start
                // A bar that comes back is written with the same note ids.
                if !used.insert(event.id).inserted { placed.id = UUID() }
                placed.velocity = Swift.min(1, event.velocity * (levels[event.role] ?? 1))
                out.append(placed)
            }
        }
        return out
    }

    /// The middle one of what the mixer made of the role's notes, so one note edited by hand does not
    /// speak for all. A note the mixer held at full level says too little and counts only when all are.
    private static func level(of role: String, in sounding: [Event], from bars: [[Event]]) -> Float? {
        var written: [UUID: Float] = [:]
        for event in bars.joined() where event.role == role && event.velocity > 0 { written[event.id] = event.velocity }
        let pairs = sounding.compactMap { event in written[event.id].map { (mixed: event.velocity, raw: $0) } }
        let open = pairs.filter { $0.mixed < 1 }
        let ratios = (open.isEmpty ? pairs : open).map { $0.mixed / $0.raw }.filter(\.isFinite).sorted()
        return ratios.isEmpty ? nil : ratios[ratios.count / 2]
    }
}
