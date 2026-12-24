import Foundation
import EchoelCore

// Print the actual edit decisions and sidecars for an independent media renderer.
@main
struct MusicClipReference {
    struct Edit: Encodable {
        let fileStart, songStart, seconds: Double
        let width, height: Int
        let srt, vtt: String
    }

    static func main() throws {
        let request = #"{"kind":"echoel.reel.v1","seconds":15,"frame":"9:16","variants":3}"#
        let brief = try MusicClipPlan.Brief.read(Data(request.utf8))
        var song = Project(name: "Three drops", tempo: 150)
        let track = TrackID()
        let video = MediaFile(name: "Camera", path: "Media/camera.mov", frameCount: 48 * 48_000,
                              sampleRate: 48_000, kind: .video)
        let bar: Tick = 3_840
        try Command.addTrack(id: track, name: "Picture", kind: .video, index: nil).apply(to: &song)
        try Command.addMedia(video).apply(to: &song)
        try Command.placeVideo(track: track, id: RegionID(), media: video.id, start: bar).apply(to: &song)
        for i in 0..<3 {
            let at = (Tick(i) * 10 + 2) * bar
            try Command.addMarker(at: at, name: "Drop \(i)").apply(to: &song)
            let cue = SubtitleCue(start: at, end: at + 960, text: "Take \(i)")
            try Command.placeSubtitles([cue]).apply(to: &song)
        }
        let clips = try MusicClipPlan.propose(in: song, brief: brief, playhead: 0)
        let edits = clips.map { clip -> Edit in
            let span = VideoExportPlan.seconds(of: clip.range, in: song)
            let segments = VideoExportPlan.program(of: song, from: span.from, to: span.to)
            precondition(segments.count == 1 && segments[0].songSeconds == 0)
            precondition(abs(segments[0].duration - clip.seconds) < 1e-8)
            return Edit(fileStart: segments[0].fileSeconds, songStart: span.from, seconds: clip.seconds,
                        width: brief.frame.width, height: brief.frame.height,
                        srt: Subtitles.srt(for: song, within: clip.range),
                        vtt: Subtitles.vtt(for: song, within: clip.range))
        }
        FileHandle.standardOutput.write(try JSONEncoder().encode(edits))
    }
}
