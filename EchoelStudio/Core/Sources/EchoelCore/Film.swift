import Foundation

/// A picture rate as the fraction it is (30 000/1 001, not 29.97), so a frame's time is exact at any hour.
public struct FilmRate: Codable, Equatable, Hashable, Sendable {
    public let numerator: Int
    public let denominator: Int

    public init(_ numerator: Int, _ denominator: Int = 1) {
        self.numerator = numerator
        self.denominator = denominator
    }

    /// The rates film and video run at, slowest first.
    public static let standard = EDLExport.FrameRate.allCases.map(\.filmRate)

    var isValid: Bool { (1...1_000_000).contains(numerator) && (1...10_000).contains(denominator) && (1...240).contains(nominal) }

    /// Frames a timecode second counts.
    public var nominal: Int { denominator > 0 ? (numerator + denominator / 2) / denominator : 0 }
    public var framesPerSecond: Double { Double(numerator) / Double(denominator) }

    /// Whether SMPTE has a drop-frame count for this rate: 29.97 and 59.94.
    public var hasDropFrame: Bool { denominator == 1_001 && nominal > 0 && nominal % 30 == 0 }

    public func seconds(atFrame frame: Int) -> Double { Double(frame) * Double(denominator) / Double(numerator) }

    /// The frame nearest `seconds`; nil for a time no timecode counts.
    public func frame(nearest seconds: Double) -> Int? {
        let value = (seconds * Double(numerator) / Double(denominator)).rounded()
        return value.isFinite && value >= 0 && value < Double(Int32.max) ? Int(value) : nil
    }

    public var title: String {
        let shown = (framesPerSecond * 1_000).rounded() / 1_000
        return (shown == shown.rounded() ? String(Int(shown)) : "\(shown)") + " fps"
    }

    /// Labels left out at the start of nine minutes in ten: 2 at 29.97, 4 at 59.94.
    fileprivate var dropped: Int { nominal / 15 }

    /// The label of the frame `count` frames after 00:00:00:00, wrapping at 24 hours; drop-frame
    /// (SMPTE 12M) parts the frames with a semicolon.
    public func timecode(_ count: Int, dropFrame: Bool = false) -> String {
        guard isValid else { return "" }
        let drops = dropFrame && hasDropFrame
        let tenMinutes = nominal * 600 - 9 * dropped
        let day = drops ? tenMinutes * 144 : nominal * 86_400
        var n = ((count % day) + day) % day
        if drops {
            let rest = n % tenMinutes
            n += 9 * dropped * (n / tenMinutes) + (rest >= dropped ? dropped * ((rest - dropped) / (nominal * 60 - dropped)) : 0)
        }
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        return "\(two(n / nominal / 3_600)):\(two(n / nominal / 60 % 60)):\(two(n / nominal % 60))\(drops ? ";" : ":")\(two(n % nominal))"
    }

    /// The frame a typed label names, whichever of `: ; .` parts it. Nil when it is no label: a
    /// field out of range, or one that drop-frame leaves out.
    public func frame(ofTimecode text: String, dropFrame: Bool = false) -> Int? {
        let fields = text.trimmingCharacters(in: .whitespaces).split(omittingEmptySubsequences: false) { ":;.".contains($0) }
        let values = fields.compactMap { $0.count <= 2 && $0.allSatisfy { ("0"..."9").contains($0) } ? Int($0) : nil }
        guard isValid, fields.count == 4, values.count == 4, values[0] < 24, values[1] < 60, values[2] < 60, values[3] < nominal else { return nil }
        let minutes = values[0] * 60 + values[1], labels = (minutes * 60 + values[2]) * nominal + values[3]
        guard dropFrame, hasDropFrame else { return labels }
        guard values[2] > 0 || values[3] >= dropped || values[1] % 10 == 0 else { return nil }
        return labels - dropped * (minutes - minutes / 10)
    }
}

extension EDLExport.FrameRate {
    public var filmRate: FilmRate {
        actual == Double(nominal) ? FilmRate(nominal) : FilmRate(nominal * 1_000, 1_001)
    }

    public init?(_ rate: FilmRate) {
        guard let match = Self.allCases.first(where: { $0.filmRate == rate }) else { return nil }
        self = match
    }
}

/// A point that belongs to the picture: it keeps its frame when the tempo changes, where a `Marker`
/// keeps its bar.
public struct FilmPoint: Codable, Equatable, Hashable, Sendable {
    /// Frames after the song's start.
    public var frame: Int
    public var name: String
    /// A moment the music strikes; otherwise a cue, where music begins or changes.
    public var isHit: Bool

    public init(frame: Int, name: String, isHit: Bool = true) {
        self.frame = frame
        self.name = name
        self.isHit = isHit
    }

    private enum CodingKeys: String, CodingKey { case frame, name, isHit = "hit" }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        frame = try c.decode(Int.self, forKey: .frame)
        name = try c.decode(String.self, forKey: .name)
        isHit = try c.decodeIfPresent(Bool.self, forKey: .isHit) ?? false
    }
}

/// The picture a song is written to: how it counts frames, the timecode at the song's start, and
/// the points locked to it. Optional inside format 5; a song without one stores no key.
public struct Film: Codable, Equatable, Hashable, Sendable {
    public var rate: FilmRate
    public var dropFrame: Bool
    /// The timecode frame at the song's first tick.
    public var start: Int
    /// Rising, one point a frame.
    public var points: [FilmPoint]

    public static let maximumPoints = 1_000

    /// One hour at the start, the editors' convention.
    public init(rate: FilmRate = EDLExport.FrameRate.fps25.filmRate, dropFrame: Bool = false, start: Int? = nil, points: [FilmPoint] = []) {
        self.rate = rate
        self.dropFrame = dropFrame
        self.start = start ?? rate.frame(ofTimecode: "01:00:00:00", dropFrame: dropFrame) ?? 0
        self.points = points
    }

    private enum CodingKeys: String, CodingKey { case rate, dropFrame, start, points }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rate = try c.decode(FilmRate.self, forKey: .rate)
        dropFrame = try c.decodeIfPresent(Bool.self, forKey: .dropFrame) ?? false
        start = try c.decode(Int.self, forKey: .start)
        points = try c.decodeIfPresent([FilmPoint].self, forKey: .points) ?? []
    }

    /// What is wrong with it, or nil.
    var problem: String? {
        guard rate.isValid else { return "a picture rate runs from 1 to 240 frames a second" }
        guard !dropFrame || rate.hasDropFrame else { return "only 29.97 and 59.94 count drop-frame" }
        guard (0..<rate.nominal * 86_400).contains(start) else { return "the start is a timecode of one day" }
        guard points.count <= Self.maximumPoints else { return "at most \(Self.maximumPoints) points" }
        var previous = -1
        for point in points {
            guard point.frame > previous, point.frame < Int(Int32.max) else { return "points rise from frame 0, each frame once" }
            guard !point.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, point.name.count <= 2 * Names.maximumLength else {
                return "a point's name is empty or too long"
            }
            previous = point.frame
        }
        return nil
    }

    public func timecode(ofFrame frame: Int) -> String { rate.timecode(start + frame, dropFrame: dropFrame) }

    public func timecode(atSeconds seconds: Double) -> String? { rate.frame(nearest: seconds).map(timecode(ofFrame:)) }

    /// The same picture counted at another rate: the start keeps its label, each point its moment
    /// on the nearest frame; of two points on one frame the first stays.
    public func counted(at new: FilmRate, dropFrame drops: Bool) -> Film {
        let drops = drops && new.hasDropFrame
        var label = rate.timecode(start, dropFrame: dropFrame).split { ":;".contains($0) }.map(String.init)
        if let last = label.last, let frame = Int(last) { label[label.count - 1] = String(Swift.min(frame, new.nominal - 1)) }
        // A label drop-frame leaves out becomes the first one of its minute.
        let first = label.dropLast() + ["\(new.dropped)"]
        let begin = [label, Array(first), ["01", "00", "00", "00"]].lazy
            .compactMap { new.frame(ofTimecode: $0.joined(separator: ":"), dropFrame: drops) }.first
        var moved: [FilmPoint] = []
        for var point in points {
            guard let frame = new.frame(nearest: rate.seconds(atFrame: point.frame)), frame > (moved.last?.frame ?? -1) else { continue }
            point.frame = frame
            moved.append(point)
        }
        return Film(rate: new, dropFrame: drops, start: begin, points: moved)
    }

    /// With `point` added, in place of one on its frame.
    public func adding(_ point: FilmPoint) -> Film { changing(frame: point.frame, to: point) }

    /// With the point on `frame` replaced; nil removes it.
    public func changing(frame: Int, to point: FilmPoint?) -> Film {
        var film = self
        film.points.removeAll { $0.frame == frame || $0.frame == point?.frame }
        if let point { film.points.append(point) }
        film.points.sort { $0.frame < $1.frame }
        return film
    }

    public func nextPointName(isHit: Bool) -> String {
        let taken = Set(points.map(\.name)), word = isHit ? "Hit" : "Cue"
        var number = 1
        while taken.contains("\(word) \(number)") { number += 1 }
        return "\(word) \(number)"
    }
}

extension Project {
    /// The tick a point of the picture falls on now; nil past the song's last tick.
    public func tick(of point: FilmPoint, map: TempoMap? = nil) -> Tick? {
        guard let film else { return nil }
        let position = (map ?? tempoMap).position(atSeconds: film.rate.seconds(atFrame: point.frame)).rounded()
        return position.isFinite && position >= 0 && position <= Double(MusicalTime.maximumTick) ? MusicalTime.integer(position) : nil
    }

    /// The markers and the points of the picture on the tick each falls on now, rising: what an
    /// export with a place for a named position carries.
    public var allMarkers: [Marker] {
        guard let film, !film.points.isEmpty else { return markers }
        let map = tempoMap
        return (markers + film.points.compactMap { point in tick(of: point, map: map).map { Marker(tick: $0, name: point.name) } })
            .enumerated().sorted { $0.element.tick != $1.element.tick ? $0.element.tick < $1.element.tick : $0.offset < $1.offset }.map(\.element)
    }

    /// The commands that turn `marker` into a hit on the frame it stands at, one undo step; nil
    /// without a film, or when a point already stands there.
    public func lockingToPicture(_ marker: Marker) -> [Command]? {
        guard let film, let frame = film.rate.frame(nearest: tempoMap.seconds(at: marker.tick)),
              !film.points.contains(where: { $0.frame == frame }) else { return nil }
        return [.removeMarker(at: marker.tick), .setFilm(film.adding(FilmPoint(frame: frame, name: marker.name)))]
    }

    /// The bar line nearest `point`, and the tempo that lets it fall exactly there.
    public struct Landing: Equatable, Sendable {
        /// Counted from 0.
        public let bar: Int64
        public let tick: Tick
        /// Where the tempo is set: at the change before the line, or at the last earlier point that
        /// already stands on a bar line, so a hit landed before stays landed.
        public let from: Tick
        public let bpm: Double
        /// The next later point that stands on a bar line and would leave it: its line lies here
        /// too, or no tempo of the app's range brings the song back to it.
        public let releases: FilmPoint?
    }

    /// Nil when no tempo of the app's range does it, or a tempo ramp runs there: a ramp has no one tempo to set.
    public func landing(of point: FilmPoint) -> Landing? {
        guard let film, let at = tick(of: point) else { return nil }
        let map = tempoMap, meter = meterMap
        let target = film.rate.seconds(atFrame: point.frame)
        let before = film.points.filter { $0.frame < point.frame }.compactMap { landedTick(of: $0, map: map, meter: meter) }
        let bar = meter.bar(at: at)
        let earlier = (bar: bar, tick: meter.tick(ofBar: bar)), later = (bar: bar + 1, tick: meter.tick(ofBar: bar + 1))
        for line in at - earlier.tick <= later.tick - at ? [earlier, later] : [later, earlier]
        where line.tick > 0 && line.tick <= MusicalTime.maximumTick {
            let change = tempoChanges.last { $0.tick < line.tick }
            let from = Swift.max(change?.tick ?? 0, before.last { $0 < line.tick } ?? 0)
            let next = tempoChanges.first { $0.tick > from }
            let ramps = [next, change?.tick == from ? change : nil].contains { $0.map { $0.curve != TempoCurve.step } ?? false }
            if ramps { continue }
            let seconds = target - map.seconds(at: from)
            guard seconds > 0 else { continue }
            let bpm = 60 * Double(line.tick - from) / Double(MusicalTime.ticksPerQuarter) / seconds
            if bpm.isFinite, Tempo.range.contains(bpm) {
                let next = film.points.first { $0.frame > point.frame && landedTick(of: $0, map: map, meter: meter) != nil }
                return Landing(bar: line.bar, tick: line.tick, from: from, bpm: bpm,
                               releases: holdingLaterPoints(after: point, on: line.tick).isEmpty ? next : nil)
            }
        }
        return nil
    }

    /// The bar line `point` stands on exactly, nil when it stands on none.
    private func landedTick(of point: FilmPoint, map: TempoMap, meter: MeterMap) -> Tick? {
        guard let film, let tick = tick(of: point, map: map), tick > 0, meter.tick(ofBar: meter.bar(at: tick)) == tick,
              abs(map.seconds(at: tick) - film.rate.seconds(atFrame: point.frame)) < 1e-6 else { return nil }
        return tick
    }

    /// The commands that land a bar line on `point`, one undo step: the tempo, a tempo after it that
    /// keeps a later point on the bar line it already stands on, and every video part and subtitle
    /// back to its moment of the clock.
    public func landingCommands(for point: FilmPoint) -> [Command]? {
        landing(of: point).map { landing in
            keepingPicture([landing.from == 0 ? .setTempo(bpm: landing.bpm) : .setTempoChange(at: landing.from, bpm: landing.bpm)]
                + holdingLaterPoints(after: point, on: landing.tick))
        }
    }

    /// The tempo from `line` on, where `point` lands, that brings the song back to its old clock by
    /// the next tempo change or the next point on a bar line. Empty when no later point stands on
    /// one, or no tempo of the app's range does it: then `Landing.releases` names the point that moves off.
    private func holdingLaterPoints(after point: FilmPoint, on line: Tick) -> [Command] {
        let map = tempoMap, meter = meterMap
        guard let film, let landed = film.points.lazy.filter({ $0.frame > point.frame })
            .compactMap({ landedTick(of: $0, map: map, meter: meter) }).first, landed > line else { return [] }
        let here = tempoChanges.last { $0.tick <= line }, next = tempoChanges.first { $0.tick > line }
        guard ![here, next].contains(where: { $0.map { $0.curve != TempoCurve.step } ?? false }) else { return [] }
        let back = Swift.min(landed, next?.tick ?? landed)
        let seconds = map.seconds(at: back) - film.rate.seconds(atFrame: point.frame)
        guard seconds > 0 else { return [] }
        let bpm = 60 * Double(back - line) / Double(MusicalTime.ticksPerQuarter) / seconds
        guard bpm.isFinite, Tempo.range.contains(bpm) else { return [] }
        return [.setTempoChange(at: line, bpm: bpm)] + (next?.tick == back ? [] : [.setTempoChange(at: back, bpm: map.bpm(at: back))])
    }

    /// `changes`, new tempi, and with them the commands that hold video parts and subtitles on the
    /// clock they showed at. Parts that touched still touch. Notes, audio and automation follow the
    /// tempo as they always do.
    public func keepingPicture(_ changes: [Command]) -> [Command] {
        var after = self
        for change in changes {
            guard (try? change.apply(to: &after)) != nil else { return changes }
        }
        let was = tempoMap, now = after.tempoMap
        func moved(_ tick: Tick) -> Tick {
            let position = now.position(atSeconds: was.seconds(at: tick)).rounded()
            return position.isFinite ? Swift.min(Swift.max(0, MusicalTime.integer(position)), MusicalTime.maximumTick) : tick
        }
        var commands = changes
        for track in tracks where track.kind == .video {
            var previous: (stop: Tick, ends: Double, frame: Double)?
            for region in track.regions.sorted(by: { $0.start < $1.start }) {
                guard let file = mediaFile(region.media), file.sampleRate > 0, file.sampleRate.isFinite else { continue }
                var start = moved(region.start)
                if let previous, region.start >= previous.stop, region.start <= previous.stop + 1 {
                    start = Arranging.start(touching: previous.ends, frame: previous.frame, map: now) ?? start
                }
                if start != region.start { commands.append(.moveRegion(track: track.id, region.id, start: start)) }
                previous = Arranging.end(of: region, in: self).map {
                    ($0, now.seconds(at: start) + Double(region.length) / file.sampleRate, 1 / file.sampleRate)
                }
            }
        }
        let cues = subtitles.map { cue in
            let start = moved(cue.start)
            return SubtitleCue(id: cue.id, start: start, end: Swift.max(start + 1, moved(cue.end)), text: cue.text)
        }
        if cues != subtitles { commands.append(.placeSubtitles(cues)) }
        return commands
    }
}
