import Foundation

extension VoiceCue {
    /// The local language model can propose one compound scene or the existing song tools.
    /// No executable tools and no sample, transcript history, or body measurements in the schema.
    public static let operation = "Voice Arrangement"
    private static let fields: Set<String> = ["parts", "style", "bars", "bpm", "chords", "hum", "filter",
                                              "azimuth", "elevation", "distance", "visuals", "track"]
    public static var instructions: String {
        EchoelAIRequest.instructions + """

        Additional single operation: Voice Arrangement. Use this for new music, a hummed part, body mapping,
        visuals or positioning. Never combine this operation with steps. Include only requested fields.
        parts: comma-separated subset of chords,bass,arp,drums. style: straight, techno or disco.
        bars: 1 to 32. bpm: song base tempo. chords: space-separated symbols, one per bar, e.g. Dm7 Dm7 Fmaj7 G.
        hum: bass or lead for a captured melody. Never create a second bass when the melody is the bass.
        filter: heart, breath or both for a synth cutoff. visuals: on to show a local music and body Field.
        azimuth: degrees (-180 to 180, positive left, negative right). elevation: -90 to 90. distance: 0 to 1.
        track: existing one-based number only if the musician specified it for the filter or position.
        Do not invent a sensor reading. Do not supply defaults. Use decimal points and the same field/value shape.
        Example: {"operation":"Voice Arrangement","arguments":[{"field":"parts","value":"bass,drums"},{"field":"style","value":"techno"},{"field":"filter","value":"heart"},{"field":"visuals","value":"on"}]}
        """
    }

    /// Return nil only for a normal, independently checked EchoelAI song request.
    public static func decode(_ response: String, hasHum: Bool) throws -> VoiceCue? {
        var schema = EchoelAIRequest.schema
        schema[operation] = fields
        let plan = try EchoelAIWire.decodePlan(response, schema: schema)
        guard plan.contains(where: { $0.operation == operation }) else { return nil }
        guard plan.count == 1, let args = plan.first?.arguments, !args.isEmpty else {
            throw EchoelAIWire.Failure.malformed
        }
        let invalid = EchoelAIWire.Failure.malformed
        func number(_ name: String, _ range: ClosedRange<Double>) throws -> Double? {
            guard let raw = args[name] else { return nil }
            guard let value = Double(raw), value.isFinite, range.contains(value) else { throw invalid }
            return value
        }
        var cue = VoiceCue()
        if let text = args["parts"] {
            for part in text.components(separatedBy: ",") {
                guard let parsed = VoiceComposition.Part(rawValue: part.trimmingCharacters(in: .whitespaces)),
                      cue.music.parts.insert(parsed).inserted else { throw invalid }
            }
        }
        if let text = args["chords"] {
            let tokens = text.split(whereSeparator: \.isWhitespace)
            guard (1...32).contains(tokens.count) else { throw invalid }
            cue.music.chords = try tokens.map {
                guard let chord = VoiceComposition.chordSymbol(String($0)) else { throw invalid }
                return chord
            }
            cue.music.parts.insert(.chords)
        }
        if let style = args["style"] {
            guard let choice = VoiceComposition.Style(rawValue: style) else { throw invalid }
            cue.music.style = choice
        }
        if let bars = args["bars"] {
            guard let n = Int(bars), (1...32).contains(n), n >= cue.music.chords.count else { throw invalid }
            cue.music.bars = n
        } else if !cue.music.chords.isEmpty { cue.music.bars = cue.music.chords.count }
        cue.music.bpm = try number("bpm", Tempo.range)
        if let hum = args["hum"] {
            guard hasHum, ["bass", "lead"].contains(hum) else { throw invalid }
            cue.hummedBass = hum == "bass"
        }
        if let source = args["filter"] {
            guard ["heart", "breath", "both"].contains(source) else { throw invalid }
            cue.scene.heartFilter = source != "breath"
            cue.scene.breathFilter = source != "heart"
        }
        if let direction = args["visuals"] {
            guard direction == "on" else { throw invalid }
            cue.scene.visuals = true
        }
        if let track = args["track"] {
            guard let n = Int(track), (1...EchoelAIWire.maximumTracks).contains(n), cue.scene.needsTrack ||
                    args["azimuth"] != nil || args["elevation"] != nil || args["distance"] != nil else { throw invalid }
            cue.trackNumber = n
        }
        cue.scene.azimuth = try number("azimuth", -180...180)
        cue.scene.elevation = try number("elevation", -90...90)
        cue.scene.distance = try number("distance", 0...1)
        return cue
    }

    static let spokenNumbers = ["one":1, "ein":1, "eins":1, "einen":1, "two":2, "zwei":2, "three":3, "drei":3, "four":4, "vier":4,
                                "five":5, "fünf":5, "six":6, "sechs":6, "seven":7, "sieben":7,
                                "eight":8, "acht":8, "sixteen":16, "sechzehn":16, "thirty-two":32, "zweiunddreißig":32]

    /// A compact German/English vocabulary works even when the optional language model is unavailable.
    /// No auto-execution. Preview names every interpreted action before Apply.
    public static func parse(_ request: String, hasHum: Bool) throws -> VoiceCue {
        guard request.utf8.count <= EchoelAIWire.maximumRequestBytes else { throw EchoelAIWire.Failure.requestSize }
        let clean = request.replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"(?<=\d),(?=\d)"#, with: ".", options: .regularExpression)
            .replacingOccurrences(of: #"(?<!\d)\.|\.(?!\d)"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "°", with: " grad ")
            .replacingOccurrences(of: #"(?i)(\d)(bpm|bars|takte)\b"#, with: "$1 $2", options: .regularExpression)
        let raw = clean.components(separatedBy: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ",:;!?|→")))
            .filter { !$0.isEmpty }
        let words = raw.map { $0.lowercased() }
        func has(_ tokens: String...) -> Bool { tokens.contains { words.contains($0) } }
        let invalid = AgentError.invalid("Check the cue. Try “4 bars disco chords, bass, 122 BPM” or use Ask EchoelAI.")
        guard !clean.contains("/"), !has("no", "not", "don't", "stop", "without", "off", "remove", "delete", "undo", "mute",
                   "kein", "keine", "keinen", "nicht", "aus", "ohne", "lösche", "entferne", "rückgängig",
                   "leiser", "lauter", "stumm", "pan", "volume", "faster", "slower") else { throw invalid }
        func word(_ i: Int) -> String { words.indices.contains(i) ? words[i] : "" }
        func integer(_ i: Int) -> Int? { Int(word(i)) ?? spokenNumbers[word(i)] }
        var cue = VoiceCue()
        let techno = has("techno", "deep-techno", "technogroove")
        let disco = has("disco", "disco-y", "discoartig")
        guard !techno || !disco else { throw invalid }
        cue.music.style = techno ? .techno : disco ? .disco : .straight
        if has("chord", "chords", "akkorde", "akkordfolge", "akkorden", "harmonie") { cue.music.parts.insert(.chords) }
        if has("drums", "drum", "beat", "schlagzeug", "groove", "technogroove") { cue.music.parts.insert(.drums) }
        if has("arpeggio", "arp", "arpeggiator") { cue.music.parts.insert(.arp) }
        if has("bass", "bassline", "basslinie", "basslauf") { cue.music.parts.insert(.bass) }
        if has("hum", "hummed", "gesummte", "gesummten", "summen", "gesungen", "gesungene") {
            guard hasHum else { throw AgentError.invalid("Hum a melody before using it in a request.") }
            cue.hummedBass = cue.music.parts.contains(.bass)
        }
        if (techno || disco) && (cue.music.parts.isEmpty || has("groove", "technogroove")) {
            cue.music.parts.formUnion([.chords, .bass, .drums])
        }
        cue.scene.visuals = has("visual", "visuals", "projektion", "lichtprojektion", "projection", "field", "ringe", "rings")
        if has("filter", "cutoff", "tiefpass", "filterfrequenz") {
            cue.scene.heartFilter = has("puls", "pulsfrequenz", "herz", "herzschlag", "heart", "heartbeat", "pulse")
            cue.scene.breathFilter = has("breath", "breathing", "atem", "atmung") &&
                (!cue.scene.visuals || !cue.scene.heartFilter)
            guard cue.scene.usesFilter else { throw invalid }
        }
        let left = has("left", "links"), right = has("right", "rechts")
        guard !left || !right else { throw invalid }
        if left || right { cue.scene.azimuth = left ? 45 : -45 }
        if has("hinten", "behind") { cue.scene.azimuth = left ? 135 : right ? -135 : 180 }
        if has("vorne", "front", "center", "mitte") { cue.scene.azimuth = 0 }
        if has("oben", "above") { cue.scene.elevation = 30 }
        if has("unten", "below") { cue.scene.elevation = -30 }
        var bars: Int?
        var i = 0
        while i < words.count {
            defer { i += 1 }
            let w = words[i]
            if w == "bpm" || w == "tempo" {
                let value = w == "bpm" ? Double(word(i - 1)) ?? Double(word(i + 1)) : Double(word(i + 1))
                guard let bpm = value, Tempo.range.contains(bpm), cue.music.bpm == nil || cue.music.bpm == bpm else {
                    throw invalid
                }
                cue.music.bpm = bpm
            } else if ["takt", "takte", "bars", "bar"].contains(w) {
                guard let count = integer(i - 1), (1...32).contains(count), bars == nil else { throw invalid }
                bars = count
            } else if ["grad", "degrees"].contains(w) {
                guard let degrees = Double(word(i - 1)), (0...180).contains(degrees), left || right else { throw invalid }
                cue.scene.azimuth = left ? degrees : -degrees
            } else if ["azimuth", "azimut", "elevation", "höhe", "distance", "abstand"].contains(w) {
                guard let n = Double(word(i + 1)), n.isFinite else { throw invalid }
                if w == "distance" || w == "abstand" { cue.scene.distance = n }
                else if w == "höhe" || w == "elevation" { cue.scene.elevation = n }
                else { cue.scene.azimuth = n }
                i += 1
                if ["degrees", "grad"].contains(word(i + 1)) { i += 1 }
            } else if w == "spur" || w == "track" {
                guard let n = integer(i + 1), cue.trackNumber == nil else { throw invalid }
                cue.trackNumber = n
                i += 1
            } else {
                // A spoken quality can occupy several words. Never interpret the article "a" as A major.
                let qualities = ["moll","dur","major","minor","maj","min","sharp","flat","seven","seventh","sieben","7",
                                 "dominant","diminished","augmented"]
                var end = i
                while end < i + 3 && qualities.contains(word(end + 1)) { end += 1 }
                let afterMarker = ["chord", "chords", "akkorde", "akkordfolge", "into", "dann"].contains(word(i - 1))
                if ["a", "as", "es", "am"].contains(w), end == i, !afterMarker, cue.music.chords.isEmpty,
                   !(words.count == 1 || raw[i] == "Am" || (raw.indices.contains(i + 1) &&
                     VoiceComposition.chordSymbol(raw[i + 1]) != nil)) { continue }
                guard let chord = VoiceComposition.chordSymbol(raw[i...end].joined(separator: " ")) else {
                    if w.range(of: #"^[a-h](?:[#b♯♭]|is|es)?(?:m|maj|min|sus|dim|aug)?[0-9]"#,
                               options: .regularExpression) != nil { throw invalid }
                    continue
                }
                i = end
                var count = 1
                if let length = integer(i + 1), ["bars","bar","takte","takt"].contains(word(i + 2)) {
                    guard (1...32).contains(length) else { throw invalid }
                    count = length
                    i += 2
                }
                guard cue.music.chords.count + count <= 32 else { throw invalid }
                cue.music.chords.append(contentsOf: repeatElement(chord, count: count))
            }
        }
        if !cue.music.chords.isEmpty { cue.music.parts.insert(.chords) }
        cue.music.bars = bars ?? (cue.music.chords.isEmpty ? 4 : cue.music.chords.count)
        guard hasHum || !cue.music.parts.isEmpty || !cue.scene.isEmpty || cue.music.bpm != nil else { throw invalid }
        return cue
    }
}
