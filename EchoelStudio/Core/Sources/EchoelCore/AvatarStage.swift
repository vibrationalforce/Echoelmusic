import Foundation

/// A local production sheet. A single performer is cast for all four scenes.
/// No asset paths, song data or generated prompts are stored in the preset.
public struct AvatarStage: Hashable, Codable, Sendable {
    public enum Arc: String, CaseIterable, Codable, Sendable {
        case arrival, solo, release
        public var title: String { rawValue.capitalized }
    }
    public enum Performer: String, CaseIterable, Codable, Sendable {
        case tide, ember, prism, stack
        public var title: String { rawValue.capitalized }
    }
    public enum Move: String, CaseIterable, Codable, Sendable {
        case sway, step, conduct, rise
        public var title: String { rawValue.capitalized }
    }
    public enum Camera: String, CaseIterable, Codable, Sendable {
        case wide, arc, portrait, push
        public var title: String { rawValue.capitalized }
    }
    public enum Prop: String, CaseIterable, Codable, Sendable {
        case none, halo, ribbons, moons
        public var title: String { rawValue.capitalized }
    }
    public enum Take: String, CaseIterable, Codable, Sendable {
        case a, b, c
        public var title: String { rawValue.uppercased() }
    }

    /// One point from a user-selected clip, stored as [frame, x, y] in
    /// ten-thousandths of the source dimensions, with y increasing down.
    /// No source URI, sensor values, image data or model are needed to play it.
    public struct Track: Hashable, Codable, Sendable {
        public enum Target: String, CaseIterable, Codable, Sendable {
            case body, camera, hand
        }
        public let target: Target
        public let frames: Int
        public let keys: [[Int]]

        public init(target: Target, frames: Int, keys: [[Int]]) {
            self.target = target
            self.frames = frames
            self.keys = keys
        }

        public var isValid: Bool {
            guard (5...720).contains(frames), (2...128).contains(keys.count) else { return false }
            var last = -1
            for key in keys {
                guard key.count == 3, key[0] > last, key[0] < frames,
                      (0...10_000).contains(key[1]), (0...10_000).contains(key[2]) else { return false }
                last = key[0]
            }
            return keys[0][0] == 0 && last == frames - 1
        }

        /// Frame n in an N-frame shot has phase n/N. Reading at phase 1
        /// holds the last sample. Song-tempo edits use their own bar phase.
        func displacement(at phase: Double) -> SIMD2<Double> {
            guard isValid, phase.isFinite else { return .zero }
            let t = min(Double(frames - 1), max(0, phase) * Double(frames))
            var lo = 0, hi = keys.count - 1
            while hi - lo > 1 {
                let mid = (lo + hi) / 2
                if Double(keys[mid][0]) <= t { lo = mid } else { hi = mid }
            }
            let first = keys[0], a = keys[lo], b = keys[hi]
            let f = (t - Double(a[0])) / Double(b[0] - a[0])
            func delta(_ k: Int) -> Double {
                (Double(a[k] - first[k]) + f * Double(b[k] - a[k])) / 10_000
            }
            return SIMD2(delta(1), delta(2))
        }
    }

    public struct Shot: Hashable, Codable, Sendable {
        public var move: Move
        public var camera: Camera
        public var prop: Prop
        public var take: Take = .a
        public var note = ""
        public var track: Track?

        public init(_ move: Move, _ camera: Camera, _ prop: Prop) {
            self.move = move
            self.camera = camera
            self.prop = prop
        }
    }

    public var enabled = false
    public var concept = ""
    public var performer: Performer = .tide
    public var strength = 78
    public var shots: [Shot] = []
    public init() { arrange(.arrival) }

    /// Presets replace staging only. Keep the musician's brief, casting and annotations.
    public mutating func arrange(_ arc: Arc) {
        let old = shots
        switch arc {
        case .arrival:
            shots = [Shot(.sway, .wide, .halo), Shot(.step, .arc, .ribbons),
                     Shot(.conduct, .portrait, .moons), Shot(.rise, .push, .halo)]
        case .solo:
            shots = [Shot(.conduct, .portrait, .none), Shot(.sway, .push, .moons),
                     Shot(.step, .wide, .ribbons), Shot(.conduct, .arc, .halo)]
        case .release:
            shots = [Shot(.sway, .push, .none), Shot(.rise, .portrait, .halo),
                     Shot(.conduct, .arc, .moons), Shot(.step, .wide, .ribbons)]
        }
        for i in shots.indices where old.indices.contains(i) { shots[i].note = old[i].note }
    }

    /// Staging alternatives keep paths attached to their original shot lengths.
    /// Rank by edit distance, not by predictions of audience response.
    public struct Proposal: Equatable, Sendable {
        public let name: String
        public let difference: Int
        public let stage: AvatarStage
    }

    private var motif: (move: Int, prop: Int) {
        let text = concept.lowercased()
        func matches(_ terms: [String]) -> Bool { terms.contains { text.contains($0) } }
        if matches(["unterwasser", "tauch", "underwater", "tiefsee", "korall"]) { return (1, 3) }
        if matches(["flug", "flieg", "start", "flight", "fly", "flügel"]) { return (3, 1) }
        if matches(["raumklang", "spatial", "audio", "klang", "beat", "bass"]) { return (2, 2) }
        if matches(["hafen", "hamburg", "kran", "brücke", "container", "harbou", "harbor"]) { return (1, 1) }
        if matches(["elbe", "bille", "wasser", "fluss", "welle", "meer", "tide", "sea", "river"]) { return (0, 2) }
        return (0, 0)
    }

    public func shortPlans() -> [Proposal] {
        guard enabled, isValid else { return [] }
        let offset = motif
        func plan(_ name: String, _ cameras: [Camera], _ moves: [Move],
                  _ props: [Prop], _ takes: [Take]) -> Proposal {
            var next = self
            let sameCameras = shots.indices.filter { shots[$0].camera == cameras[$0] }.count
            let sameMoves = shots.indices.filter { shots[$0].move == moves[($0 + offset.move) % 4] }.count
            let rotation = offset.move + (sameCameras >= 3 && sameMoves >= 3 ? 1 : 0)
            var difference = 0
            for i in shots.indices {
                var shot = shots[i]
                shot.camera = cameras[i]
                shot.move = moves[(i + rotation) % 4]
                shot.prop = props[(i + offset.prop) % 4]
                shot.take = takes[i]
                if shot.camera != shots[i].camera { difference += 3 }
                if shot.move != shots[i].move { difference += 2 }
                if shot.prop != shots[i].prop { difference += 1 }
                next.shots[i] = shot
            }
            return Proposal(name: name, difference: difference, stage: next)
        }
        let plans = [
            plan("Drift", [.wide, .arc, .push, .portrait], [.sway, .step, .conduct, .rise],
                 [.none, .ribbons, .halo, .moons], [.a, .b, .a, .c]),
            plan("Signal", [.portrait, .wide, .arc, .push], [.conduct, .rise, .sway, .step],
                 [.halo, .none, .moons, .ribbons], [.b, .c, .a, .b]),
            plan("Flut", [.push, .portrait, .wide, .arc], [.rise, .sway, .step, .conduct],
                 [.moons, .halo, .ribbons, .none], [.c, .a, .b, .a])
        ]
        return plans.sorted { $0.difference > $1.difference }
    }

    public var isValid: Bool {
        (0...100).contains(strength) && shots.count == 4 &&
        concept.count <= 160 && concept.utf8.count <= 1_280 &&
        shots.allSatisfy { $0.note.count <= 64 && $0.note.utf8.count <= 512 && $0.track?.isValid != false }
    }

    public var hasTracks: Bool { shots.contains { $0.track != nil } }

    /// Scene boundaries use musical bars, including through meter and tempo changes.
    /// The last, possibly partial, bar of a long-form film belongs to its ending.
    public struct Clock: Sendable {
        private let start: Double
        private let end: Double
        private let cuts: [Double]

        public init(startBar: Double, endBar: Double) {
            let from = startBar.isFinite ? max(0, startBar) : 0
            let to = endBar.isFinite ? max(from, endBar) : from
            start = from
            end = to
            let span = to - from
            cuts = [0.25, 0.50, 0.75].map { part in
                let cue = from + span * part
                // A video edit can begin a fraction of a sample before its nominal bar.
                return span >= 3.9999 ? cue.rounded() : cue
            }
        }

        public func progress(at bars: Double) -> Double {
            guard bars.isFinite, end > start else { return 0 }
            let t = min(end, max(start, bars))
            let index = cuts.firstIndex(where: { t + 0.000001 < $0 }) ?? 3
            let a = index == 0 ? start : cuts[index - 1]
            let b = index == 3 ? end : cuts[index]
            let fraction = b > a ? min(1, max(0, (t - a) / (b - a))) : 0
            return (Double(index) + fraction) / 4
        }
    }

    public struct Moment: Equatable, Sendable {
        public let progress: Double
        public let beat: Double
        public let level: Double
        public let bars: Double
        public private(set) var cameraScale: Double = 1

        /// Ephemeral modulation for the local monitor only. No raw sensor values
        /// in the preset, segment key, offline renderer or shared plan.
        public func rehearsal(pulse: Double?, breath: Double?) -> Self {
            func offset(_ value: Double?) -> Double {
                guard let value, value.isFinite else { return 0 }
                return min(1, max(0, value)) - 0.5
            }
            var preview = self
            preview.cameraScale = 1 + 0.04 * offset(pulse) + 0.08 * offset(breath)
            return preview
        }

        public init(progress: Double, beat: Double, level: Double, bars: Double? = nil) {
            func unit(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
            self.progress = unit(progress)
            self.beat = unit(beat)
            self.level = unit(level)
            let time = bars ?? self.progress * 8
            self.bars = time.isFinite ? max(0, time).truncatingRemainder(dividingBy: 8) : 0
        }

        public var index: Int { min(3, Int(progress * 4)) }
        public var phase: Double { progress * 4 - Double(index) }
    }
}
