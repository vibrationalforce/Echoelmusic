import Foundation

/// The score as a MusicXML file for notation programs: every part with its bars, voices, ties,
/// triplets, accidentals and transposition, the tempo map, the markers as rehearsal marks and where
/// each part sits in the room. It writes what `Score` read and decides nothing about rhythm itself.
///
/// Version 3.0 is the profile older programs open; 4.0 adds the song's swing for playback, which has
/// no element before it. Everything else is the same in both.
public enum MusicXMLExport {
    public enum Version: String, CaseIterable, Sendable { case v3 = "3.0", v4 = "4.0" }

    typealias XML = DAWprojectExport.XML

    public static func data(for score: Score, of project: Project, version: Version = .v4, checkpoint: () throws -> Void = {}) rethrows -> Data {
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"no\"?>\n"
        out += "<!DOCTYPE score-partwise PUBLIC \"-//Recordare//DTD MusicXML \(version.rawValue) Partwise//EN\" \"http://www.musicxml.org/dtds/partwise.dtd\">\n"
        out += "<score-partwise version=\"\(version.rawValue)\">\n"
        XML("work", [], [XML("work-title", text: score.title)]).write(into: &out, indent: 1)
        XML("identification", [], [XML("encoding", [], [
            XML("software", text: "Echoelmusic"),
            // Bars and beams are fully written; which way a stem points is the reading program's to set.
            XML("supports", [("element", "accidental"), ("type", "yes")]),
            XML("supports", [("element", "beam"), ("type", "yes")]),
            XML("supports", [("element", "stem"), ("type", "no")]),
        ])]).write(into: &out, indent: 1)

        let instruments = project.tracks.filter { $0.kind == .instrument }
        var channels: [TrackID: UInt8] = [:]
        for (track, channel) in zip(instruments, MIDIFile.channels(for: instruments)) { channels[track.id] = channel }
        XML("part-list", [], score.parts.enumerated().map { index, part in
            scorePart(part, id: "P\(index + 1)", channel: channels[part.track] ?? 0,
                      position: project.track(part.track).map { project.spatialPosition(of: $0, at: 0) })
        }).write(into: &out, indent: 1)

        let above = directions(in: score, of: project, version: version)
        for (index, part) in score.parts.enumerated() {
            let id = "P\(index + 1)"
            out += "  <part id=\"\(id)\">\n"
            let voices = voiceNumbers(of: part)
            for bar in score.bars {
                try checkpoint()
                var content: [XML] = []
                if let attributes = attributes(of: part, at: bar, context: project.context) { content.append(attributes) }
                if index == 0 { content += above[bar.index] ?? [] }
                var isFirst = true
                for (staff, one) in part.staves.enumerated() {
                    for voice in one.bars[bar.index] {
                        if !isFirst { content.append(XML("backup", [], [XML("duration", text: "\(bar.length)")])) }
                        isFirst = false
                        for item in voice.items {
                            content += notes(item, part: part, id: id, voice: voices[staff] + voice.index,
                                             staff: part.staves.count > 1 ? staff + 1 : nil)
                        }
                    }
                }
                if bar.index == score.bars.count - 1 {
                    content.append(XML("barline", [("location", "right")], [XML("bar-style", text: "light-heavy")]))
                }
                XML("measure", [("number", "\(bar.index + 1)")], content).write(into: &out, indent: 2)
            }
            out += "  </part>\n"
        }
        out += "</score-partwise>\n"
        return Data(out.utf8)
    }

    /// What the arrangement plays and the file cannot hold, one line each; empty when it holds all of it.
    public static func leftOut(of score: Score, in project: Project, version: Version = .v4) -> [String] {
        var lines: [String] = []
        func say(_ count: Int, _ one: String, _ many: String) {
            if count > 0 { lines.append(count == 1 ? one : many.replacingOccurrences(of: "%", with: "\(count)")) }
        }
        let tracks = score.parts.compactMap { project.track($0.track) }
        let bent = tracks.reduce(0) { sum, track in
            sum + PlaybackPlan.placedNotes(of: track).filter { placed in
                (placed.interval.bends ?? []).contains { $0.value != 0x8000_0000 && $0.offset < placed.interval.end - placed.interval.start }
            }.count
        }
        say(bent, "One note is written without its own pitch bend, which stays in the song.",
            "% notes are written without their own pitch bends, which stay in the song.")
        say(score.parts.reduce(0) { $0 + $1.unwritableNotes }, "One note below C0 is not written.", "% notes below C0 are not written.")
        say(tracks.filter { !PlaybackPlan.controls(of: $0).isEmpty }.count,
            "The pedal, wheel and controller moves of one part are not written.", "The pedal, wheel and controller moves of % parts are not written.")
        let moving = tracks.filter { track in
            let addresses = track.spatialObject == nil ? [ParameterAddress.pan(track.id)] : SpatialAxis.allCases.map { ParameterAddress(.track(track.id), $0.key) }
            return addresses.contains { (project.automation(for: $0)?.points.count ?? 0) > 1 }
        }.count
        say(moving, "One part moves in the room; the file holds where it starts.", "% parts move in the room; the file holds where they start.")
        say(tracks.filter { $0.spatialObject.map { $0.position.distance != 1 } ?? false }.count,
            "The distance of one part is not written.", "The distance of % parts is not written.")
        if let end = score.bars.last?.end {
            say(project.markers.filter { $0.tick >= end }.count, "One marker after the last note is not written.", "% markers after the last note are not written.")
        }
        if version == .v3, project.context.swing > 0 { lines.append("MusicXML 3.0 has no swing: the file plays straight.") }
        return lines
    }

    // MARK: - Parts

    private static func scorePart(_ part: Score.Part, id: String, channel: UInt8, position: SpatialPosition?) -> XML {
        var children = [XML("part-name", text: part.name)]
        // A drum part names every drum it plays, each a sound of its own; any other part is one instrument.
        let sounds: [(id: String, name: String, unpitched: Int?)] = part.isPercussion
            ? drums(of: part).map { (instrument(id, $0), PercussionPlace.of($0).name, $0 + 1) }
            : [(id + "-I1", part.name, nil)]
        children += sounds.map { XML("score-instrument", [("id", $0.id)], [XML("instrument-name", text: $0.name)]) }
        for sound in sounds {
            var midi = [XML("midi-channel", text: "\(channel + 1)")]
            if let unpitched = sound.unpitched { midi.append(XML("midi-unpitched", text: "\(unpitched)")) }
            if let position, position.isValid {
                // Echoelmusic and ADM count degrees to the left, MusicXML to the right; up is up in both.
                midi.append(XML("pan", text: number(position.azimuth == 0 ? 0 : -position.azimuth)))
                midi.append(XML("elevation", text: number(position.elevation)))
            }
            children.append(XML("midi-instrument", [("id", sound.id)], midi))
        }
        return XML("score-part", [("id", id)], children)
    }

    private static func instrument(_ part: String, _ pitch: Int) -> String { "\(part)-I\(pitch + 1)" }

    private static func drums(of part: Score.Part) -> [Int] {
        var pitches: Set<Int> = []
        for staff in part.staves { for bar in staff.bars { for voice in bar { for item in voice.items { pitches.formUnion(item.heads.map(\.sounding)) } } } }
        return pitches.sorted()
    }

    /// The first number of each staff's voices. MusicXML counts voices over the whole part, by custom four to a staff.
    private static func voiceNumbers(of part: Score.Part) -> [Int] {
        var next = 1
        return part.staves.map { staff in
            defer { next += Swift.max(4, (staff.bars.flatMap { $0.map(\.index) }.max() ?? 0) + 1) }
            return next
        }
    }

    // MARK: - Bars

    private static func attributes(of part: Score.Part, at bar: Score.Bar, context: MusicalContext) -> XML? {
        guard bar.index == 0 || bar.showsSignature else { return nil }
        let isFirst = bar.index == 0
        var children: [XML] = []
        if isFirst {
            children.append(XML("divisions", text: "\(MusicalTime.ticksPerQuarter)"))
            var key = [XML("fifths", text: "\(part.key.fifths)")]
            if let mode = part.key.mode { key.append(XML("mode", text: mode.rawValue)) }
            children.append(XML("key", [], key))
        }
        children.append(XML("time", [], [XML("beats", text: "\(bar.signature.numerator)"), XML("beat-type", text: "\(bar.signature.denominator)")]))
        if isFirst {
            if part.staves.count > 1 { children.append(XML("staves", text: "\(part.staves.count)")) }
            for (index, staff) in part.staves.enumerated() {
                let (sign, line): (String, Int?) = switch staff.clef {
                case .treble: ("G", 2)
                case .bass: ("F", 4)
                case .alto: ("C", 3)
                case .tenor: ("C", 4)
                case .percussion: ("percussion", nil)
                }
                children.append(XML("clef", part.staves.count > 1 ? [("number", "\(index + 1)")] : [],
                                    [XML("sign", text: sign)] + (line.map { [XML("line", text: "\($0)")] } ?? [])))
            }
            if part.transposition != 0 { children.append(transpose(part, context: context)) }
        }
        return XML("attributes", [], children)
    }

    /// From the written to the sounding note, whole octaves apart from the rest.
    private static func transpose(_ part: Score.Part, context: MusicalContext) -> XML {
        let octaves = part.transposition / 12, chromatic = part.transposition % 12
        let usual = [0, 1, 1, 2, 2, 3, 3, 4, 5, 5, 6, 6][abs(chromatic)] * chromatic.signum()
        var diatonic = usual
        // The letters of the two keys decide where a key is read under its other name (C♯ as D♭).
        if let written = part.key.spelling.tonic, let sounding = KeySignature(context).spelling.tonic {
            let letters = written.letter.steps(to: sounding.letter)
            diatonic = [letters - 7, letters, letters + 7].min { abs($0 - usual) < abs($1 - usual) } ?? usual
        }
        return XML("transpose", [], [XML("diatonic", text: "\(diatonic)"), XML("chromatic", text: "\(chromatic)")]
            + (octaves == 0 ? [] : [XML("octave-change", text: "\(octaves)")]))
    }

    /// Tempo, swing and rehearsal marks by bar. Each stands at its bar's start with its distance from it,
    /// so a mark between two notes needs no invented rest.
    private static func directions(in score: Score, of project: Project, version: Version) -> [Int: [XML]] {
        var result: [Int: [XML]] = [:]
        let meter = project.meterMap
        guard let end = score.bars.last?.end else { return result }
        func add(_ tick: Tick, _ make: (Tick) -> XML) {
            guard tick >= 0, tick < end else { return }
            result[Int(meter.bar(at: tick)), default: []].append(make(tick - meter.barStart(at: tick)))
        }
        for marker in project.markers {
            add(marker.tick) { offset in
                XML("direction", [("placement", "above")], [XML("direction-type", [], [XML("rehearsal", text: marker.name)])] + at(offset))
            }
        }
        for step in MIDIFile.tempoSteps(of: project) {
            add(step.tick) { offset in
                let sound = [("tempo", number(step.bpm))]
                guard let written = step.written else { return XML("sound", sound, at(offset, sounds: false)) }
                return XML("direction", [("placement", "above")], [XML("direction-type", [], [XML("metronome", [], [
                    XML("beat-unit", text: "quarter"), XML("per-minute", text: number((written * 100).rounded() / 100)),
                ])])] + at(offset) + [XML("sound", sound)])
            }
        }
        if version == .v4, project.context.swing > 0 {
            let first = Int((50 + project.context.swing * 50 / 3).rounded())
            add(0) { _ in
                XML("sound", [], [XML("swing", [], [XML("first", text: "\(first)"), XML("second", text: "\(100 - first)"), XML("swing-type", text: "16th")])])
            }
        }
        return result
    }

    private static func at(_ offset: Tick, sounds: Bool = true) -> [XML] {
        offset == 0 ? [] : [XML("offset", sounds ? [("sound", "yes")] : [], text: "\(offset)")]
    }

    // MARK: - Notes

    private static func notes(_ item: Score.Item, part: Score.Part, id: String, voice: Int, staff: Int?) -> [XML] {
        func note(_ head: Score.Head?, isFirst: Bool) -> XML {
            var children: [XML] = []
            if !isFirst { children.append(XML("chord")) }
            var attributes: [(String, String)] = []
            if let head {
                let step = XML(part.isPercussion ? "display-step" : "step", text: ["C", "D", "E", "F", "G", "A", "B"][head.written.letter.rawValue])
                let octave = XML(part.isPercussion ? "display-octave" : "octave", text: "\(head.octave)")
                let alter = head.written.accidental == 0 ? [] : [XML("alter", text: "\(head.written.accidental)")]
                children.append(XML(part.isPercussion ? "unpitched" : "pitch", [], [step] + (part.isPercussion ? [] : alter) + [octave]))
                // How hard it is played, as a share of the format's forte, 90.
                attributes.append(("dynamics", number((Double(head.velocity) / 90 * 10_000).rounded() / 100)))
            } else {
                children.append(XML("rest", item.value == nil ? [("measure", "yes")] : []))
            }
            children.append(XML("duration", text: "\(item.length)"))
            if let head {
                if head.tiedFromBefore { children.append(XML("tie", [("type", "stop")])) }
                if head.tiedOn { children.append(XML("tie", [("type", "start")])) }
                children.append(XML("instrument", [("id", part.isPercussion ? instrument(id, head.sounding) : id + "-I1")]))
            }
            children.append(XML("voice", text: "\(voice)"))
            if let value = item.value {
                children.append(XML("type", text: name(of: value.kind)))
                if value.dotted { children.append(XML("dot")) }
            }
            if let head, head.showsAccidental, let sign = accidental(head.written.accidental) { children.append(XML("accidental", text: sign)) }
            if let tuplet = item.tuplet {
                children.append(XML("time-modification", [], [XML("actual-notes", text: "\(tuplet.actual)"), XML("normal-notes", text: "\(tuplet.normal)"),
                                                             XML("normal-type", text: name(of: tuplet.value.kind))]))
            }
            if let head, part.isPercussion, let mark = notehead(PercussionPlace.of(head.sounding).mark) { children.append(XML("notehead", text: mark)) }
            if let staff { children.append(XML("staff", text: "\(staff)")) }
            if isFirst {
                for (level, beam) in item.beams.enumerated() {
                    let text = switch beam {
                    case .begins: "begin"
                    case .goesOn: "continue"
                    case .ends: "end"
                    case .hooksForward: "forward hook"
                    case .hooksBack: "backward hook"
                    }
                    children.append(XML("beam", [("number", "\(level + 1)")], text: text))
                }
            }
            var notations: [XML] = []
            if let head {
                if head.tiedFromBefore { notations.append(XML("tied", [("type", "stop")])) }
                if head.tiedOn { notations.append(XML("tied", [("type", "start")])) }
            }
            if isFirst, let tuplet = item.tuplet {
                if tuplet.starts { notations.append(XML("tuplet", [("type", "start"), ("number", "1"), ("bracket", "yes")])) }
                if tuplet.ends { notations.append(XML("tuplet", [("type", "stop"), ("number", "1")])) }
            }
            if !notations.isEmpty { children.append(XML("notations", [], notations)) }
            return XML("note", attributes, children)
        }
        if item.isRest { return [note(nil, isFirst: true)] }
        return item.heads.enumerated().map { note($0.element, isFirst: $0.offset == 0) }
    }

    private static func name(of kind: WrittenValue.Kind) -> String {
        switch kind {
        case .breve: "breve"
        case .whole: "whole"
        case .half: "half"
        case .quarter: "quarter"
        case .eighth: "eighth"
        case .sixteenth: "16th"
        case .thirtySecond: "32nd"
        case .sixtyFourth: "64th"
        }
    }

    private static func accidental(_ alteration: Int) -> String? {
        switch alteration {
        case 0: "natural"
        case 1: "sharp"
        case -1: "flat"
        case 2: "double-sharp"
        case -2: "flat-flat"
        default: nil
        }
    }

    private static func notehead(_ mark: PercussionPlace.Mark) -> String? {
        switch mark {
        case .normal: nil
        case .cross: "x"
        case .circledCross: "circle-x"
        case .diamond: "diamond"
        case .triangle: "triangle"
        }
    }

    /// Without a trailing `.0`, so 120 reads as a page writes it.
    private static func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        return value == value.rounded() && abs(value) < 1e15 ? "\(Int64(value))" : "\(value)"
    }
}
