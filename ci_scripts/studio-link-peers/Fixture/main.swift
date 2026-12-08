import EchoelCore
import Foundation

let quarter = MusicalTime.ticksPerQuarter
let clip = Clip(name: "Peer diagnostic", length: 8 * quarter,
                notes: [Note(pitch: 60, start: 0, length: quarter),
                        Note(pitch: 64, start: 6 * quarter, length: quarter)])
let track = Track(name: "Test keys", kind: .instrument, clips: [clip],
                  placements: [Placement(clip: clip.id, start: 0)])
let project = Project(name: "Link peer fixture", tempo: 150,
                      tempoChanges: [TempoChange(tick: 6 * quarter, bpm: 100)], tracks: [track])
let file = URL(fileURLWithPath: CommandLine.arguments[1])
try MIDIFile.data(for: project).write(to: file)
let imported = try MIDIFileImport.read(Data(contentsOf: file))
guard let initial = imported.tempo, let change = imported.tempoChanges.first,
      imported.tempoChanges.count == 1, change.tick == 6 * quarter else {
    throw CocoaError(.fileReadCorruptFile)
}
print(initial, change.bpm)
