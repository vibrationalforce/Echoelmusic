import Foundation

/// A temporary search surface. Positions and incoming control values are never serialized.
public enum GenesisLandscape {
    public struct Focus: Sendable, Equatable {
        public let colour: Double
        public let drive: Double
        public init(_ colour: Double, _ drive: Double) {
            self.colour = Self.bound(colour)
            self.drive = Self.bound(drive)
        }
        private static func bound(_ value: Double) -> Double {
            value.isFinite ? min(1, max(0, value)) : 0.5
        }
        public func distance(to other: Self) -> Double {
            hypot(colour - other.colour, drive - other.drive)
        }
        public func approaching(_ target: Self, fraction: Double) -> Self {
            let t = Self.bound(fraction)
            return Self(colour + (target.colour - colour) * t, drive + (target.drive - drive) * t)
        }
        public static func resolving(manual: Self, x: Double?, y: Double?) -> Self? {
            func valid(_ value: Double?) -> Double? {
                guard let value, (0...1).contains(value) else { return nil }
                return value
            }
            let horizontal = valid(x), vertical = valid(y)
            guard horizontal != nil || vertical != nil else { return nil }
            return Self(horizontal ?? manual.colour, vertical ?? manual.drive)
        }
    }

    /// The relation refers to the source. A 75 BPM loop at 150 needs twice the ticks per hit.
    public enum Speed: String, Sendable, CaseIterable {
        case straight = "Original", half = "Half-time", double = "Double-time"
        public var scale: Double {
            switch self { case .straight: 1; case .half: 2; case .double: 0.5 }
        }
        public static func nearest(source: Double?, song: Double) -> Self {
            guard let source, Tempo.range.contains(source), Tempo.range.contains(song) else { return .straight }
            return allCases.min {
                abs(log2(source * $0.scale / song)) < abs(log2(source * $1.scale / song))
            } ?? .straight
        }
    }

    public enum Kind: String, Sendable, CaseIterable { case sound = "Sounds", rhythm = "Rhythms", sample = "Song audio" }
    public struct Point: Identifiable, Sendable, Equatable {
        public let id: String
        public let kind: Kind
        public let title: String
        public let detail: String
        public let position: Focus
        public let bpm: Double?
        public let media: MediaID?

        public init(file: MediaFile, position: Focus, bpm: Double?) {
            self.init(id: file.id.description, kind: .sample, title: file.name,
                      detail: "Song audio", position: position, bpm: bpm, media: file.id)
        }

        fileprivate init(id: String, kind: Kind, title: String, detail: String, position: Focus,
                         bpm: Double? = nil, media: MediaID? = nil) {
            self.id = id
            self.kind = kind
            self.title = title
            self.detail = detail
            self.position = position
            self.bpm = bpm.flatMap { Tempo.range.contains($0) ? $0 : nil }
            self.media = media
        }

        public func cost(at focus: Focus, tempo: Double) -> Double {
            let shape = position.distance(to: focus)
            guard let bpm, Tempo.range.contains(tempo) else { return shape }
            let adjusted = bpm * Speed.nearest(source: bpm, song: tempo).scale
            return shape + 0.55 * abs(log2(adjusted / tempo))
        }
    }

    /// Relative parameters, not predictions of perceived loudness or musical genre.
    public static let sounds: [Point] = InstrumentPreset.all.map { preset in
        let patch = InstrumentSettings(values: preset.values)
        let brightness = log2(max(20, patch.value(.cutoff)) / 20) / 10
        let edge = 1 / (1 + 18 * patch.value(.attack))
        let drive = 0.6 * edge + 0.4 * (1 - patch.value(.sustain))
        return Point(id: preset.name, kind: .sound, title: preset.name, detail: preset.family.rawValue,
                     position: Focus(brightness, drive))
    }

    public static func rhythms(meter: TimeSignature) -> [Point] {
        StyleLibrary.standard.guides.compactMap { guide in
            guard guide.meter.signature == meter, let drums = guide.drums else { return nil }
            var count = 0, upper = 0
            for lane in drums.lanes {
                guard let note = lane.note, let pitch = kitPitch(note),
                      let pattern = try? AgentTools.pattern(lane.steps) else { continue }
                let hits = pattern.compactMap { $0 }.count
                count += hits
                if pitch >= 42 { upper += hits }
            }
            guard count > 0 else { return nil }
            let extent = Double(drums.stepsPerBar * drums.bars)
            let shape = Focus(Double(upper) / Double(count), Double(count) / (extent * 1.5))
            return Point(id: guide.id, kind: .rhythm, title: guide.name,
                         detail: "\(guide.regionAndEra) · \(guide.felt)", position: shape, bpm: guide.tempo.typical)
        }
    }

    /// Stable ranking is also the non-spatial way to visit every dot.
    public static func ranked(_ points: [Point], at focus: Focus, tempo: Double, query: String = "") -> [Point] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = points.filter { point in
            let speed = Speed.nearest(source: point.bpm, song: tempo)
            let hint = point.bpm.map { "\(Int($0.rounded())) BPM \(speed.rawValue)" } ?? ""
            return term.isEmpty || MediaBrowser.matches("\(point.title) \(point.detail) \(hint)", query: term)
        }
        return matches.sorted {
            let lhs = $0.cost(at: focus, tempo: tempo), rhs = $1.cost(at: focus, tempo: tempo)
            if lhs != rhs { return lhs < rhs }
            if $0.kind != $1.kind { return $0.kind.rawValue < $1.kind.rawValue }
            return $0.id < $1.id
        }
    }

    /// Local recommendation shared by the assistant's Genesis entry and direct navigation.
    public static func suggestion(for part: Genesis.Part, density: Genesis.Density, at focus: Focus,
                                  meter: TimeSignature, tempo: Double) -> (sound: Point?, rhythm: Point?) {
        let family: InstrumentPreset.Family
        switch part {
        case .bass: family = .bass
        case .texture: family = .pads
        default: family = .keys
        }
        let target = Focus(focus.colour, (focus.drive + (density == .sparse ? 0.2 : density == .driving ? 0.85 : 0.5)) / 2)
        let palette = sounds.filter { $0.detail == family.rawValue }
        return (ranked(palette, at: focus, tempo: tempo).first,
                ranked(rhythms(meter: meter), at: target, tempo: tempo).first)
    }

    static func kitPitch(_ note: Int) -> Int? {
        switch note {
        case 35, 36: 36
        case 37, 39: 39
        case 38, 40: 38
        case 41, 43, 45: 45
        case 42, 44: 42
        case 46: 46
        case 47, 48, 50: 50
        case 49, 51, 53, 57, 59: 49
        default: nil
        }
    }

    /// An opt-in local controller. One lower-zone member owns both axes until release, timeout
    /// or disconnect. An ordinary channel-1 CC, or pressure before note-on, cannot steer the map.
    public struct Expression: Sendable {
        private var owner: UInt64?
        private var member: UInt8 = 0
        private var key: UInt8 = 0
        private var slide: Double?
        private var pressure: Double?
        private var last: Double = 0
        public init() {}

        public mutating func receive(source: UInt64, status: UInt8, _ a: UInt8, _ b: UInt8, at now: Double) {
            let channel = status & 15, type = status & 0xf0
            guard channel != 0, a < 128, b < 128, now.isFinite, now >= last else { return }
            if now - last > 1 { self = Self() }
            if type == 0x90 && b > 0 {
                guard owner == nil || (source == owner && member == channel) else { return }
                self = Self()
                owner = source
                member = channel
                key = a
            } else {
                guard source == owner, channel == member else { return }
                if type == 0xd0 { pressure = Double(a) / 127 }
                else if type == 0xb0 && a == 74 { slide = Double(b) / 127 }
                else if ((type == 0x80 || type == 0x90) && a == key)
                    || (type == 0xb0 && [120, 121, 123].contains(a)) { self = Self() }
                else { return }
            }
            last = now
        }
        public mutating func disconnect(_ source: UInt64) {
            if source == owner { self = Self() }
        }
        public func focus(at now: Double, manual: Focus) -> Focus? {
            guard owner != nil, (0...1).contains(now - last) else { return nil }
            return Focus.resolving(manual: manual, x: slide, y: pressure)
        }
    }
}
