import EchoelCore
import EchoelDSP
import Foundation
import XCTest
@testable import EchoelEngine

final class ArrangementBridgeRenderTests: XCTestCase {
    func testPullbackRendersSelectedTrackAtMinus24DBAndLeavesOtherStemExact() throws {
        let sampleRate = 48_000
        let framesPerBar = 76_800 // 4/4 at 150 BPM
        let frames = framesPerBar * 4
        var project = Project(tempo: 150)
        let texture = TrackID(), anchor = TrackID()
        var samples: [MediaID: SampleBuffer] = [:]
        for (track, name, frequency) in [(texture, "Texture", 440.0), (anchor, "Anchor", 55.0)] {
            let file = MediaFile(name: name, path: "Media/\(name).wav", frameCount: frames, sampleRate: 48_000)
            let phaseStep = 2 * Double.pi * frequency / Double(sampleRate)
            let tone = (0..<frames).map { 0.125 * Float(sin(Double($0) * phaseStep)) }
            samples[file.id] = try XCTUnwrap(SampleBuffer(samples: tone, sampleRate: 48_000))
            try Command.addTrack(id: track, name: name, kind: .audio, index: nil).apply(to: &project)
            try Command.addMedia(file).apply(to: &project)
            try Command.placeAudio(track: track, id: RegionID(), media: file.id, start: 0).apply(to: &project)
        }
        let dry = project
        try ArrangementBridge.command(in: project, track: texture, cue: 3_840, bars: 2,
                                      style: .pullback).apply(to: &project)
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(project))
        func render(_ p: Project, _ id: TrackID) -> OfflineRender.Result {
            OfflineRender.render(p, samples: samples, isolating: id, frameCount: frames)
        }
        let a = render(dry, texture), b = render(reopened, texture)
        XCTAssertEqual(b.frameCount, frames)
        let center = (framesPerBar * 2)..<(framesPerBar * 2 + 4_800)
        func power(_ data: ArraySlice<Float>) -> Double {
            data.reduce(0) { $0 + Double($1) * Double($1) }
        }
        XCTAssertGreaterThan(power(a.left[center]), 10)
        XCTAssertEqual(10 * log10(power(b.left[center]) / power(a.left[center])), -24, accuracy: 0.015)
        XCTAssertTrue(a.left.prefix(framesPerBar).elementsEqual(b.left.prefix(framesPerBar)))
        XCTAssertTrue(a.left.suffix(framesPerBar - 4_800).elementsEqual(b.left.suffix(framesPerBar - 4_800)))
        let dryAnchor = render(dry, anchor), wetAnchor = render(reopened, anchor)
        XCTAssertGreaterThan(dryAnchor.peak, 0.01)
        XCTAssertTrue(dryAnchor.left.elementsEqual(wetAnchor.left))
        XCTAssertTrue(dryAnchor.right.elementsEqual(wetAnchor.right))
    }
}
