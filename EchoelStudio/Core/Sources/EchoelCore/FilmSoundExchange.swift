import Foundation

/// Timing and role exchange only. Never resolve files, URLs, scripts, mixer settings,
/// layer paths or commands embedded in somebody else's production sheet.
public enum FilmSoundExchange {
    public static let byteLimit = 65_536
    public static let cueLimit = 24

    public enum Failure: String, LocalizedError {
        case size = "Choose a cue sheet up to 64 KiB."
        case count = "Use one to 24 sound cues."
        case format = "Choose an Earshot events sheet or a Real SFX cue list."
        case rate = "Use a frame rate from 1 to 240 fps."
        case value = "Check cue times (0 to 3,600 seconds) and strengths (0 to 1)."
        case role = "Use a hit, click, whoosh, riser or chime for each cue."

        public var errorDescription: String? { rawValue }
    }

    // Leonxlnx/earshot: skills/real-sound/templates/cues.json and scripts/mix.py
    // Clipwing/skills: skills/real-sfx/scripts/{suggest_cues,mix,from_cues}.py
    private struct Pick: Codable { let role: String }

    private struct Event: Decodable {
        var f: Double?
        var kind: String?
        var t: Double?
        var pick: Pick?
        var role: String?
        var type: String?
        var uisfx: String?
        // Suggestion priority is independent of Earshot weight and Real SFX gain_db.
        var echoel_strength: Double?
    }

    private struct Sheet: Decodable {
        var fps: Double?
        var events: [Event]?
        var cues: [Event]?
    }

    private struct Earshot: Encodable {
        struct Mark: Encodable {
            let f: Double
            let kind: String
            let id: String
            let echoel_strength: Double
        }
        let fps: Double
        let total: Double
        let events: [Mark]
    }

    private struct RealSFX: Encodable {
        struct Mark: Encodable {
            let t: Double
            let pick: Pick
            let echoel_strength: Double
        }
        let duration: Double
        let cues: [Mark]
    }

    public static func read(_ data: Data) throws -> [FilmPictureCue] {
        guard data.count <= byteLimit else { throw Failure.size }
        let decoder = JSONDecoder()
        if let sheet = try? decoder.decode(Sheet.self, from: data) {
            guard (sheet.events == nil) != (sheet.cues == nil) else { throw Failure.format }
            if let events = sheet.events {
                // Earshot's mixer defaults to 60 fps. A Real SFX typed list can
                // also be wrapped in "events", in which case every time is t.
                let frames = events.contains { $0.f != nil }
                return try decode(events, rate: frames ? (sheet.fps ?? 60) : nil)
            }
            return try decode(sheet.cues ?? [], rate: nil)
        }
        guard let typed = try? decoder.decode([Event].self, from: data) else { throw Failure.format }
        return try decode(typed, rate: nil)
    }

    private static func decode(_ events: [Event], rate: Double?) throws -> [FilmPictureCue] {
        guard (1...cueLimit).contains(events.count) else { throw Failure.count }
        if let rate { try validateRate(rate) }
        let cues = try events.map { item -> FilmPictureCue in
            let seconds: Double
            if let rate {
                guard let frame = item.f, item.t == nil else { throw Failure.format }
                guard frame.isFinite, frame >= 0, frame <= 3_600 * rate else { throw Failure.value }
                seconds = min(3_600, frame / rate)
            } else {
                guard let time = item.t, item.f == nil else { throw Failure.format }
                seconds = time
            }
            let selectedRole = item.pick?.role ?? item.role ?? item.uisfx
            guard let name = selectedRole ?? item.type ?? item.kind else { throw Failure.role }
            let kind: FilmSoundKind
            switch name.lowercased() {
            case "click", "key", "tick", "tock", "tap", "snap", "press", "typing", "pop", "ui": kind = .click
            case "toggle-on", "toggle-off", "select", "progress-step": kind = .click
            case "whoosh", "swoosh", "suck", "swipe", "wipe", "slide", "transition": kind = .whoosh
            case "rise", "riser", "swell", "build": kind = .rise
            case "chime", "bell", "ding", "notify", "notification", "success": kind = .chime
            case "hit", "land", "drop", "thump", "impact", "sub_drop", "boom": kind = .hit
            default: throw Failure.role
            }
            return FilmPictureCue(seconds: seconds, kind: kind, strength: item.echoel_strength ?? 0.5)
        }
        return try checked(cues)
    }

    /// Keep fractional frames. Both exchange files allow two seconds of release
    /// after the final cue because a list of events has no film out-point.
    public static func earshot(_ cues: [FilmPictureCue], fps: Double) throws -> Data {
        try validateRate(fps)
        let sorted = try checked(cues)
        let events = sorted.enumerated().map { index, cue in
            let kind = cue.kind == .rise ? "riser" : cue.kind == .chime ? "bell" : cue.kind.rawValue
            return Earshot.Mark(f: cue.seconds * fps, kind: kind, id: "echoel:\(kind):\(index + 1)",
                                echoel_strength: cue.strength)
        }
        let total = (((sorted.last?.seconds ?? 0) + 2) * fps).rounded(.up)
        return try encode(Earshot(fps: fps, total: total, events: events))
    }

    /// Real SFX can render this audio-only sheet with a matching local library.
    public static func realSFX(_ cues: [FilmPictureCue]) throws -> Data {
        let sorted = try checked(cues)
        let events = sorted.map { cue in
            let role = cue.kind == .rise ? "riser" : cue.kind.rawValue
            return RealSFX.Mark(t: cue.seconds, pick: Pick(role: role), echoel_strength: cue.strength)
        }
        return try encode(RealSFX(duration: (sorted.last?.seconds ?? 0) + 2, cues: events))
    }

    private static func validateRate(_ fps: Double) throws {
        guard fps.isFinite, (1...240).contains(fps) else { throw Failure.rate }
    }

    private static func checked(_ cues: [FilmPictureCue]) throws -> [FilmPictureCue] {
        guard (1...cueLimit).contains(cues.count) else { throw Failure.count }
        for cue in cues {
            guard cue.seconds.isFinite, (0...3_600).contains(cue.seconds),
                  cue.strength.isFinite, (0...1).contains(cue.strength) else { throw Failure.value }
        }
        return cues.sorted { $0.seconds < $1.seconds }
    }

    private static func encode(_ sheet: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(sheet)
    }
}
