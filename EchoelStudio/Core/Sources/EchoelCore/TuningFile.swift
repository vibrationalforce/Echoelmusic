import Foundation

/// A local, immutable tuning for audition or export. Reading never edits a song or its clock.
/// SCL describes steps, KBM maps keys, ASCL carries a linear map in its SCL comments.
/// All decoding, validation and text generation belong off the audio thread.
public struct TuningFile: Sendable, Equatable {
    public enum ReadError: Error, Equatable, Sendable {
        case size, encoding, scale, mapping, reference, directives
    }

    public static let byteLimit = 128 * 1024
    public let system: TuningSystem
    public var referenceHz: Double { keyboard.hz }
    public var referenceNote: Int { keyboard.reference }
    public var middleNote: Int { keyboard.middle }
    private let keyboard: Keyboard
    private let descriptionLines: [String]
    private let annotations: [String]

    /// Linear by default. The musician's chosen MIDI note plays the first step, 1/1.
    public init(system: TuningSystem, referenceHz: Double = 440, referenceNote: Int = 69) throws {
        let map = Keyboard(middle: referenceNote, reference: referenceNote, hz: referenceHz)
        try self.init(system: system, map: map, source: [], metadata: [])
    }

    public init(scaleData: Data, keyboardData: Data? = nil, referenceHz: Double = 440, referenceNote: Int = 69) throws {
        try self.init(scl: Self.text(scaleData), kbm: keyboardData.map(Self.text),
                      referenceHz: referenceHz, referenceNote: referenceNote)
    }

    public init(scl: String, kbm: String? = nil, referenceHz: Double = 440, referenceNote: Int = 69) throws {
        let lines = try Self.lines(scl)
        let description = lines.filter { !$0.hasPrefix("!") }
        guard description.count >= 3, let count = Int(description[1]), (1...4096).contains(count) else {
            throw ReadError.scale
        }
        let pitches = description.dropFirst(2).filter { !$0.isEmpty }
        guard pitches.count == count else { throw ReadError.scale }
        let offsets = try pitches.map(Self.interval)
        guard let period = offsets.last else { throw ReadError.scale }
        let name = description[0].isEmpty ? "Imported scale" : description[0]
        let tuning = TuningSystem(id: "imported", name: name, degreesCents: [0] + offsets.dropLast(), periodCents: period)
        try Self.validate(tuning)
        let directives = lines.filter { Self.isDirective($0) }
        let map: Keyboard
        if let kbm {
            guard directives.isEmpty else { throw ReadError.directives }
            map = try Self.readKeyboard(kbm)
        } else if directives.isEmpty {
            map = Keyboard(middle: referenceNote, reference: referenceNote, hz: referenceHz)
        } else {
            map = try Self.abletonMap(directives, system: tuning)
        }
        let comments = directives.filter { line in
            let type = Self.directiveWords(line).first
            return type == "SOURCE" || type == "LINK" || type == "NOTE_NAMES"
        }
        try self.init(system: tuning, map: map, source: lines.filter { !Self.isDirective($0) }, metadata: comments)
    }

    private init(system: TuningSystem, map: Keyboard, source: [String], metadata: [String]) throws {
        try Self.validate(system)
        guard (0...127).contains(map.reference), map.hz.isFinite, map.hz > 0,
              map.degree(map.reference) != nil else { throw ReadError.reference }
        self.system = system
        keyboard = map
        descriptionLines = source
        annotations = metadata
        var mapped = false
        for key in map.first...map.last where map.degree(key) != nil {
            guard frequency(midi: key) != nil else { throw ReadError.reference }
            mapped = true
        }
        guard mapped else { throw ReadError.mapping }
    }

    /// The map is periodic in both directions. An unmapped key stays silent.
    public func degree(midi: Int) -> Int? {
        guard (keyboard.first...keyboard.last).contains(midi) else { return nil }
        return keyboard.degree(midi)
    }

    public func frequency(midi: Int) -> Double? {
        guard let step = degree(midi: midi) else { return nil }
        return frequency(degree: step)
    }

    /// This path also exposes degrees omitted by a traditional controller's key map.
    public func frequency(degree: Int) -> Double? {
        guard (-100_000_000...100_000_000).contains(degree), let anchor = keyboard.degree(referenceNote) else {
            return nil
        }
        let difference = Self.cents(degree, system) - Self.cents(anchor, system)
        let hz = referenceHz * exp2(difference / 1200)
        return hz.isFinite && hz > 0 ? hz : nil
    }

    /// Preserve source ratios, comments and spelling when converting an imported file.
    public var scl: String {
        // Preserve credits even for receivers that only understand plain Scala comments.
        let comments = annotations.map { "! " + Self.directiveWords($0).joined(separator: " ") + "\n" }
        return scaleText + comments.joined()
    }

    private var scaleText: String {
        if !descriptionLines.isEmpty { return descriptionLines.joined(separator: "\n") + "\n" }
        let steps = system.degreesCents.dropFirst() + [system.periodCents]
        let notes = steps.map { $0 == 1200 ? "2/1" : String($0) }
        return ([system.name, String(steps.count)] + notes).joined(separator: "\n") + "\n"
    }

    public var kbm: String {
        let fields = [keyboard.keys.count, keyboard.first, keyboard.last, middleNote, referenceNote].map(String.init)
        let mapping = keyboard.keys.map { $0.map(String.init) ?? "x" }
        return (keyboard.comments + fields + [String(referenceHz), String(keyboard.formal)] + mapping).joined(separator: "\n") + "\n"
    }

    /// Never silently flatten a KBM with missing, duplicated or rearranged notes.
    /// Live caps the playable upper frequency at 21 kHz when using explicit ranges.
    public var ascl: String? {
        guard keyboard.first == 0, let start = degree(midi: 0), let anchor = degree(midi: referenceNote),
              referenceHz <= 21_000 else { return nil }
        for key in 0...keyboard.last where degree(midi: key) != start + key { return nil }
        let count = system.degreesCents.count
        let shift = 4 - Self.split(anchor, count).period
        func position(_ key: Int) -> String? {
            let parts = Self.split(start + key, count)
            guard (-99...99).contains(parts.period + shift) else { return nil }
            return "\(parts.period + shift) \(parts.step)"
        }
        guard let low = position(0), let high = position(keyboard.last) else { return nil }
        let pitch = "! @ABL REFERENCE_PITCH 4 \(Self.split(anchor, count).step) \(referenceHz)"
        let range = "! @ABL NOTE_RANGE_BY_INDEX \(low) \(high)"
        return scaleText + ([pitch, range] + annotations).joined(separator: "\n") + "\n"
    }

    private struct Keyboard: Equatable, Sendable {
        var first = 0
        var last = 127
        let middle: Int
        let reference: Int
        let hz: Double
        var formal = 0
        var keys: [Int?] = []
        var comments: [String] = []

        func degree(_ key: Int) -> Int? {
            let delta = key - middle
            if keys.isEmpty { return delta }
            let parts = TuningFile.split(delta, keys.count)
            guard let step = keys[parts.step] else { return nil }
            return parts.period * formal + step
        }
    }

    private static func split(_ degree: Int, _ count: Int) -> (period: Int, step: Int) {
        let step = (degree % count + count) % count
        return ((degree - step) / count, step)
    }

    private static func cents(_ degree: Int, _ system: TuningSystem) -> Double {
        let parts = split(degree, system.degreesCents.count)
        return Double(parts.period) * system.periodCents + system.degreesCents[parts.step]
    }

    private static func validate(_ scale: TuningSystem) throws {
        guard (1...4096).contains(scale.degreesCents.count), scale.degreesCents.first == 0,
              scale.name.utf8.count <= 4096, !scale.name.trimmingCharacters(in: .whitespaces).hasPrefix("!"),
              !scale.name.utf8.contains(0), !scale.name.contains(where: \.isNewline)
        else { throw ReadError.scale }
        // Studio's degree picker requires a strictly ascending scale with one positive period.
        var previous = 0.0
        for step in scale.degreesCents.dropFirst() + [scale.periodCents] {
            guard step.isFinite, step > previous, step <= 120_000 else { throw ReadError.scale }
            previous = step
        }
    }

    private static func interval(_ row: String) throws -> Double {
        guard let token = row.split(whereSeparator: \.isWhitespace).first else { throw ReadError.scale }
        if token.contains(".") {
            guard let value = Double(token), value.isFinite else { throw ReadError.scale }
            return value
        }
        let parts = token.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let numerator = Int64(parts[0]), numerator > 0,
              let denominator = Int64(parts.count == 2 ? parts[1] : "1"), denominator > 0,
              let ratio = Rational(numerator: numerator, denominator: denominator) else { throw ReadError.scale }
        return TuningSystem.cents(of: ratio)
    }

    private static func text(_ data: Data) throws -> String {
        guard data.count <= byteLimit else { throw ReadError.size }
        if let text = String(data: data, encoding: .utf8) { return text }
        // Plain Scala files can be Latin-1. ASCL requires UTF-8.
        let latin = String(String.UnicodeScalarView(data.map { UnicodeScalar($0) }))
        guard !latin.contains("@ABL") else { throw ReadError.encoding }
        return latin
    }

    private static func lines(_ source: String) throws -> [String] {
        guard source.utf8.count <= byteLimit else { throw ReadError.size }
        guard !source.utf8.contains(0) else { throw ReadError.encoding }
        let text = source.first == "\u{FEFF}" ? source.dropFirst() : Substring(source)
        let rows = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard rows.count <= 8192 else { throw ReadError.size }
        var result = rows.map { $0.trimmingCharacters(in: .whitespaces) }
        while result.last == "" { result.removeLast() }
        return result
    }

    private static func readKeyboard(_ source: String) throws -> Keyboard {
        let all = try lines(source)
        let rows = all.filter { !$0.isEmpty && !$0.hasPrefix("!") }
        guard rows.count >= 7, let size = Int(rows[0]), (0...4096).contains(size), rows.count == 7 + size,
              let low = Int(rows[1]), let high = Int(rows[2]), low >= 0, low <= high, high <= 127,
              let middle = Int(rows[3]), (0...127).contains(middle), let reference = Int(rows[4]),
              let hz = Double(rows[5]), let formal = Int(rows[6]), (-65536...65536).contains(formal)
        else { throw ReadError.mapping }
        var map = Keyboard(first: low, last: high, middle: middle, reference: reference, hz: hz, formal: formal)
        map.comments = all.filter { $0.hasPrefix("!") }
        for row in rows.dropFirst(7) {
            if row == "x" || row == "X" { map.keys.append(nil) }
            else if let value = Int(row), (-65536...65536).contains(value) { map.keys.append(value) }
            else { throw ReadError.mapping }
        }
        return map
    }
}

private extension TuningFile {
    static func isDirective(_ line: String) -> Bool {
        line.first == "!" && line.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace).first == "@ABL"
    }

    static func directiveWords(_ line: String) -> [Substring] {
        Array(line.dropFirst().split(whereSeparator: \.isWhitespace).dropFirst())
    }

    private static func abletonMap(_ lines: [String], system: TuningSystem) throws -> Keyboard {
        let n = system.degreesCents.count
        var root: Int?
        var hz = 440.0
        var first: Int?
        var last: Int?
        var band: ClosedRange<Double>?
        func index(_ oct: Substring, _ step: Substring, reference: Bool = false) throws -> Int {
            let limits = reference ? -2...8 : -99...99
            guard let octave = Int(oct), limits.contains(octave), let k = Int(step), (0..<n).contains(k)
            else { throw ReadError.directives }
            return octave * n + k
        }
        for line in lines {
            let args = directiveWords(line)
            switch args.first {
            case "REFERENCE_PITCH":
                guard root == nil, args.count == 4, let frequency = Double(args[3]), frequency.isFinite,
                      frequency > 0 else { throw ReadError.reference }
                root = try index(args[1], args[2], reference: true)
                hz = frequency
            case "NOTE_RANGE_BY_INDEX":
                guard root != nil, first == nil, band == nil, args.count == 3 || args.count == 5
                else { throw ReadError.directives }
                first = try index(args[1], args[2])
                if args.count == 5 { last = try index(args[3], args[4]) }
            case "NOTE_RANGE_BY_FREQUENCY":
                guard first == nil, band == nil, args.count == 2 || args.count == 3,
                      let low = Double(args[1]), let high = Double(args.count == 3 ? args[2] : "21000"),
                      low >= 4, low <= high, high <= 21_000 else { throw ReadError.directives }
                band = low...high
            case "NOTE_NAMES", "SOURCE", "LINK": break // Inert metadata, never fetched.
            default: throw ReadError.directives
            }
        }
        let anchor = root ?? (4 * n + (n == 12 ? 9 : 0))
        let base = cents(anchor, system)
        func frequency(_ degree: Int) -> Double {
            hz * exp2((cents(degree, system) - base) / 1200)
        }
        // A bounded lower-bound search avoids unbounded loops for malformed, tiny periods.
        func lowerBound(_ target: Double) throws -> Int {
            var low = -8_388_608, high = 8_388_608
            while low < high {
                let mid = low + (high - low) / 2
                if frequency(mid) < target * (1 - 1e-12) { low = mid + 1 } else { high = mid }
            }
            guard low > -8_388_608, low < 8_388_608 else { throw ReadError.directives }
            return low
        }
        let start: Int
        if let first { start = first }
        else if let band { start = try lowerBound(band.lowerBound) }
        else {
            let upper = try lowerBound(440)
            let nearest = abs(frequency(upper) - 440) < abs(frequency(upper - 1) - 440) ? upper : upper - 1
            start = nearest - (n == 12 ? 69 : 64)
        }
        var end = min(start + 127, last ?? (start + 127))
        if first != nil || band != nil {
            let limit = band?.upperBound ?? 21_000
            while end >= start && frequency(end) > limit * (1 + 1e-12) { end -= 1 }
        }
        guard start <= end else { throw ReadError.directives }
        let ref = max(0, min(end - start, anchor - start))
        let offset = split(start + ref, n).step
        let middle = ref - offset
        if middle >= 0 {
            return Keyboard(last: end - start, middle: middle, reference: ref, hz: frequency(start + ref))
        }
        // The range starts mid-scale and its 1/1 lies below MIDI 0. Shift the map itself.
        return Keyboard(last: end - start, middle: 0, reference: ref, hz: frequency(start + ref),
                        formal: 1, keys: [-middle])
    }
}
