import EchoelCore
import XCTest
@testable import EchoelEngine

/// Echoel Layers is heard through the engine that plays the song (`OfflineRender`, the export's own
/// path), never through a stand-in: every catalog idea sounds when heard alone, and the preview of
/// a combination is what Add to Arrangement writes, sample for sample.
final class LayersPreviewTests: XCTestCase {
    private let rate = 48_000.0

    func testEveryIdeaSoundsWhenHeardAlone() throws {
        let song = Project()
        for idea in LayerCatalog.ideas {
            var set = LayerSet(in: song, seed: 1)
            set.choose(idea)
            let preview = try set.previewProject([idea.role], from: song, atBar: 1, readable: [], passes: 1)
            let heard = OfflineRender.render(preview, sampleRate: rate, tailSeconds: 0.25, ringOutSeconds: 0)
            XCTAssertGreaterThan(heard.peak, 0.02, idea.id)
            // Most of the two bars at 120 BPM (four seconds) sound, not only the first note.
            XCTAssertGreaterThan(heard.frameCount, Int(3 * rate), idea.id)
            let secondBar = heard.left[Int(2.25 * rate)..<Int(3.75 * rate)]
            XCTAssertGreaterThan(secondBar.map { abs($0) }.max() ?? 0, 0.005, "\(idea.id): silent in the second bar")
        }
    }

    func testThePreviewSoundsAsTheArrangementWillPlayIt() throws {
        // On an empty song the layers added at bar 1 are the whole song: its render and the
        // preview's single pass are the same sound.
        let song = Project()
        for seed: UInt64 in [9, 10, 11] {
            var set = LayerSet(in: song, seed: seed)
            set.recombine(in: song)
            let preview = try set.previewProject(LayerRole.allCases, from: song, atBar: 1, readable: [], passes: 1)
            var added = song
            for command in try set.commands(in: song, atBar: 1, readable: []) { try command.apply(to: &added) }
            let heard = OfflineRender.render(preview, sampleRate: rate, tailSeconds: 0.5, ringOutSeconds: 0)
            let written = OfflineRender.render(added, sampleRate: rate, tailSeconds: 0.5, ringOutSeconds: 0)
            XCTAssertEqual(heard.frameCount, written.frameCount, "seed \(seed)")
            XCTAssertGreaterThan(heard.peak, 0.05, "seed \(seed)")
            var worst: Float = 0
            for index in 0..<Swift.min(heard.frameCount, written.frameCount) {
                worst = Swift.max(worst, abs(heard.left[index] - written.left[index]), abs(heard.right[index] - written.right[index]))
            }
            XCTAssertLessThan(worst, 1e-6, "seed \(seed)")
        }
    }
}
