import Foundation

/// A native REAPER session built around the WAVs from Export Stems. Each WAV already contains
/// the track's processing and starts at song zero. Separate muted MIDI tracks remain editable.
public enum REAPERStemProject {
    public static func text(for project: Project, stemFiles: [(track: TrackID, fileName: String)],
                            frameCount: Int, sampleRate: Int) -> String {
        let rate = sampleRate > 0 ? sampleRate : 48_000
        let duration = Double(max(0, frameCount)) / Double(rate)
        let tempo = project.tempoMap
        let meter = project.meterMap
        let instruments = project.tracks.filter { $0.kind == .instrument }
        let guides = zip(instruments, MIDIFile.channels(for: instruments)).map { track, channel in
            (track.name, MIDIFile.events(of: track, channel: channel, meter: meter).dropFirst())
        }
        // REAPER defines a tempo ramp in clock time; Studio defines it in musical ticks.
        // Integrate each interval instead. Every played event, bar-signature change and marker
        // lands on its original time even inside a ramp. The grid also follows sixteenths, up to 4,096 subdivisions per ramp.
        var ticks = Set(tempo.segments.map(\.startTick))
        let signatures = Dictionary(uniqueKeysWithValues: meter.segments.map { ($0.startTick, $0.signature) })
        ticks.formUnion(signatures.keys)
        for (segment, next) in zip(tempo.segments, tempo.segments.dropFirst()) where segment.isRamp {
            let step = max(MIDIFile.rampStep, (next.startTick - segment.startTick + 4_095) / 4_096)
            var tick = segment.startTick
            while next.startTick - tick > step {
                tick += step
                ticks.insert(tick)
            }
        }
        if tempo.hasRamps {
            ticks.formUnion(project.allMarkers.lazy.map(\.tick).filter { tempo.isRamp(at: $0) })
            for (_, events) in guides {
                ticks.formUnion(events.lazy.map(\.tick).filter { tempo.isRamp(at: $0) })
            }
        }
        let sorted = ticks.sorted()
        let initial = meter.signature(at: 0)
        var output = "<REAPER_PROJECT 0.1 \"Echoelmusic\"\n"
        output += "  TEMPO \(tempo.bpm(at: 0)) \(initial.numerator) \(initial.denominator)\n"
        output += "  PANLAW 1\n"
        output += "  SAMPLERATE \(rate) 1 0\n"
        output += "  <TEMPOENVEX\n    ACT 1 -1\n"
        for (index, tick) in sorted.enumerated() {
            let seconds = tempo.seconds(at: tick)
            var bpm = tempo.bpm(at: tick)
            if tempo.isRamp(at: tick), index + 1 < sorted.count {
                let next = sorted[index + 1]
                bpm = Double(next - tick) * 60 / (Double(MusicalTime.ticksPerQuarter) * (tempo.seconds(at: next) - seconds))
            }
            // The flag after the packed meter makes REAPER apply the time signature.
            let signature = signatures[tick].map { " \(($0.denominator << 16) | $0.numerator) 0 1" } ?? ""
            output += "    PT \(seconds) \(bpm) 1\(signature)\n"
        }
        output += "  >\n"
        for (index, marker) in project.allMarkers.enumerated() {
            output += "  MARKER \(index + 1) \(tempo.seconds(at: marker.tick)) \(quoted(marker.name)) 0\n"
        }
        for stem in stemFiles {
            let name = quoted(project.track(stem.track)?.name ?? stem.fileName)
            output += """
              <TRACK
                NAME \(name)
                BEAT 0
                <ITEM
                  POSITION 0
                  LENGTH \(duration)
                  LOOP 0
                  FADEIN 1 0
                  FADEOUT 1 0
                  NAME \(name)
                  <SOURCE WAVE
                    FILE \(quoted(stem.fileName))
                  >
                >
              >

            """
        }
        for (name, events) in guides where !events.isEmpty {
            // A muted instrument can extend beyond all rendered stems and still be editable.
            let length = max(duration, tempo.seconds(at: events.last?.tick ?? 0))
            output += """
              <TRACK
                NAME \(quoted(name + " (MIDI)"))
                BEAT 1
                MUTESOLO 1 0 0
                <ITEM
                  POSITION 0
                  LENGTH \(length)
                  LOOP 0
                  NAME \(quoted(name))
                  <SOURCE MIDI
                    HASDATA 1 \(MIDIFile.division) QN

            """
            var previous: Tick = 0
            for event in events {
                output += "        E \(event.tick - previous)"
                for byte in event.bytes { output += " " + hex[Int(byte)] }
                output += "\n"
                previous = event.tick
            }
            // Native MIDI items reserve the last raw event as their source-end sentinel.
            // Without it REAPER hides the last real note-off, controller or bend reset.
            output += "        E 0 b0 7b 00\n      >\n    >\n  >\n"
        }
        return output + ">\n"
    }

    private static let hex = (0...255).map { String(format: "%02x", $0) }

    // WDL's tokenizer accepts three quoting delimiters. When all occur in one label the
    // native writer substitutes an apostrophe for the backtick. Exported WAV names are
    // already safe file names; display labels and markers may contain arbitrary song text.
    private static func quoted(_ value: String) -> String {
        let label = value.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }.joined()
        for quote in ["\"", "'", "`"] where !label.contains(quote) { return quote + label + quote }
        return "`" + label.replacingOccurrences(of: "`", with: "'") + "`"
    }
}
