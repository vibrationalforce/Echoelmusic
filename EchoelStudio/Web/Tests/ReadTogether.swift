import Foundation
import EchoelCore

// Independent consumer of the project exported by together.py. Compile
// against the existing SwiftPM library without changing the product target.
for directory in CommandLine.arguments.dropFirst() {
    let path = URL(fileURLWithPath: directory).appendingPathComponent("project.json")
    let project = try ProjectCodec.decode(Data(contentsOf: path))
    precondition(project.tempo == 150 && project.tracks.count == 3)
    let tracks = project.tracks
    precondition(tracks[0].mixer.isMuted && !tracks[1].mixer.isMuted)
    precondition(tracks[0].clips[0].notes.map { $0.pitch }.sorted() == [60, 64])
    precondition(tracks[1].regions[0].media == project.media[0].id)
    precondition(tracks[2].clips[0].notes[0].start == 15120)
    let encoded = try ProjectCodec.encode(project)
    let reopened = try ProjectCodec.decode(encoded)
    precondition(reopened == project)
    print("EchoelCore accepted and reopened", directory)
}
