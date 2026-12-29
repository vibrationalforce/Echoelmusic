import Foundation
import XCTest
@testable import EchoelCore

final class ReelCampaignTests: XCTestCase {
    let bar: Tick = 3_840

    private func song(bars: Tick = 20) -> Project {
        let clip = Clip(name: "Keys", length: bars * bar, notes: [Note(pitch: 60, start: 0, length: 240)])
        let track = Track(name: "Keys", kind: .instrument, clips: [clip], placements: [Placement(clip: clip.id, start: 0)])
        let file = MediaFile(name: "Pier", path: "Media/pier.mp4", frameCount: 384_000, sampleRate: 48_000, kind: .video)
        let camera = Track(name: "Camera", kind: .video,
                           regions: [AudioRegion(media: file.id, start: 0, length: file.frameCount)])
        return Project(tempo: 150, tracks: [track, camera], media: [file])
    }

    func testReviewedReelsKeepTheVoxelMaterialOnlyOnVoxelVersions() throws {
        let copper = FieldVoxelMaterial(surface: .copper, mixPercent: 60)
        var settings = ReelCampaign.Settings()
        settings.look = .voxel
        settings.material = copper
        let variations = try ReelCampaign(in: song(), playhead: 0, settings: settings)
        settings.compareHooks = true
        settings.hooks = ["A", "B", "C"]
        let comparison = try ReelCampaign(in: song(), playhead: 0, settings: settings)
        settings.material = .init(surface: .jade)
        let expected = FieldLookChoice(primary: .voxel, material: copper)
        XCTAssertEqual(variations.versions.first?.choice, expected)
        for version in variations.versions.dropFirst() { XCTAssertEqual(version.choice, version.look.choice) }
        XCTAssertEqual(comparison.versions.map(\.choice), [expected, expected, expected])
        XCTAssertEqual(expected.listening, [.voxel])
    }

    func testVisualDefaultsNeverIncludeFootageAndSupportThreeLengths() throws {
        let source = song()
        for bars in [4, 8, 16] {
            var settings = ReelCampaign.Settings()
            settings.bars = bars
            let draft = try ReelCampaign(in: source, playhead: bar + 150, settings: settings)
            XCTAssertEqual(draft.clip.firstBar, 2)
            XCTAssertEqual(draft.clip.lastBar, Int64(bars + 1))
            XCTAssertEqual(draft.clip.seconds, Double(bars) * 1.6, accuracy: 1e-8)
            XCTAssertEqual(draft.versions.map(\.label), ["A", "B", "C"])
            XCTAssertEqual(Set(draft.versions.map(\.look)).count, 3)
            XCTAssertTrue(draft.versions.allSatisfy { $0.shots.isEmpty && $0.look.choice.allowsVideoOverlay })
        }
    }

    func testTwoOpeningsChangeOnlyCopyAndKeepTheLyricsOverTheBanner() throws {
        var song = song()
        song.subtitles = [.init(start: 0, end: bar, text: "Previous"),
                          .init(start: bar, end: 2 * bar, text: "First & last"),
                          .init(start: 8 * bar, end: 9 * bar, text: "Again"),
                          .init(start: 9 * bar, end: 10 * bar, text: "Later")]
        let before = try ProjectCodec.encode(song)
        var settings = ReelCampaign.Settings()
        settings.useVideo = true
        settings.pace = .beat
        settings.hooks = ["  First\nlight  ", ""]
        settings.compareHooks = true
        settings.closing = "Hear the full song"
        let draft = try ReelCampaign(in: song, playhead: bar + 1, settings: settings)
        let a = draft.versions[0], b = draft.versions[1]
        XCTAssertEqual(a.shots.count, 32)
        XCTAssertEqual(a.shots, b.shots)
        XCTAssertEqual(a.look, b.look)
        XCTAssertEqual(a.lettering.lyrics, b.lettering.lyrics)
        XCTAssertEqual(a.lettering.banner(at: 0)?.text, "First light")
        XCTAssertNil(b.lettering.banner(at: 0))
        XCTAssertEqual(a.lettering.text(at: 0)?.text, "First & last")
        XCTAssertEqual(a.lettering.text(at: 12)?.text, "Again")
        XCTAssertEqual(a.lettering.banner(at: 12)?.role, .closing)
        XCTAssertNil(a.lettering.banner(at: draft.clip.seconds))
        XCTAssertNil(a.lettering.text(at: draft.clip.seconds))
        XCTAssertNil(a.lettering.text(at: .nan))
        XCTAssertNil(a.lettering.text(at: -1))
        XCTAssertEqual(draft.clip.cues, 2)
        XCTAssertFalse(draft.srt.contains("Previous"))
        XCTAssertFalse(draft.vtt.contains("Later"))
        XCTAssertTrue(draft.vtt.contains("First &amp; last"))
        XCTAssertEqual(try ProjectCodec.encode(song), before)
    }

    func testPastedLyricsAndSidecarsShareTheChangingBarClockAndBlankLines() throws {
        var p = song()
        p.timeSignatureChanges = [.init(tick: bar * 2, signature: TimeSignature(3, 4))]
        p.tempoChanges = [.init(tick: bar * 2, bpm: 75)]
        p.subtitles = [.init(start: 0, end: bar * 3, text: "Private")]
        var settings = ReelCampaign.Settings()
        settings.lyrics = .bars("Äther\r\n\r\nÜber <Wasser>\n")
        settings.bars = 4
        let draft = try ReelCampaign(in: p, playhead: bar, settings: settings)
        let text = draft.versions[0].lettering
        XCTAssertEqual(text.lyrics.count, 2)
        XCTAssertEqual(text.text(at: 0)?.text, "Äther")
        XCTAssertNil(text.text(at: text.lyrics[0].end))
        XCTAssertNil(text.text(at: 3.99))
        XCTAssertEqual(text.lyrics[1].start, 4, accuracy: 1e-8)
        XCTAssertEqual(text.text(at: 4.01)?.text, "Über <Wasser>")
        XCTAssertTrue(draft.srt.contains("00:00:04,000 --> 00:00:06,400"))
        XCTAssertTrue(draft.vtt.contains("Über &lt;Wasser&gt;"))
        XCTAssertFalse(draft.srt.contains("Private"))
        XCTAssertTrue(draft.source == p)
    }

    func testMutedMissingOrShortMaterialNeverSubstitutesOrPads() throws {
        var p = song()
        var settings = ReelCampaign.Settings()
        settings.useVideo = true
        p.tracks[1].mixer.isMuted = true
        XCTAssertThrowsError(try ReelCampaign(in: p, playhead: 0, settings: settings))
        settings.useVideo = false
        p.tracks[0].mixer.isMuted = true
        XCTAssertThrowsError(try ReelCampaign(in: p, playhead: 0, settings: settings))
        XCTAssertThrowsError(try ReelCampaign(in: song(bars: 7), playhead: 0, settings: settings))
        XCTAssertThrowsError(try ReelCampaign(in: song(), playhead: .max, settings: settings))
    }

    func testLyricsNeverLeakAcrossCutsOrWhenOff() throws {
        var p = song()
        p.subtitles = [.init(start: bar - 1, end: bar + 100, text: "Outside")]
        var settings = ReelCampaign.Settings()
        XCTAssertThrowsError(try ReelCampaign(in: p, playhead: bar, settings: settings))
        settings.lyrics = .off
        let noWords = try ReelCampaign(in: p, playhead: bar, settings: settings)
        XCTAssertTrue(noWords.srt.isEmpty)
        XCTAssertEqual(noWords.vtt, "WEBVTT\n\n")
        XCTAssertTrue(noWords.versions.allSatisfy { $0.lettering.lyrics.isEmpty })
        p.subtitles = [.init(start: bar + 1, end: bar + 2, text: "Too short")]
        settings.lyrics = .subtitles
        XCTAssertThrowsError(try ReelCampaign(in: p, playhead: bar, settings: settings))
    }

    func testLyricsSwitchOnTheSameFrameAsTheCutAtEveryBarOffset() throws {
        let p = song(bars: 64)
        var s = ReelCampaign.Settings()
        s.useVideo = true
        s.hooks = ["Start"]
        s.closing = "End"
        s.lyrics = .bars("one\ntwo\nthree\nfour\nfive\nsix\nseven\neight")
        for start: Tick in 0..<32 {
            let cut = try ReelCampaign(in: p, playhead: start * bar, settings: s)
            let a = try XCTUnwrap(cut.versions.first)
            XCTAssertEqual(a.shots.count, 8)
            for (i, line) in a.lettering.lyrics.enumerated() {
                let frame = Double(48 * i) / 30
                XCTAssertEqual(a.shots[i].songSeconds, frame)
                XCTAssertEqual(a.lettering.text(at: frame), line)
                XCTAssertNotEqual(a.lettering.text(at: frame - 1.0 / 30), line)
            }
            XCTAssertNil(a.lettering.banner(at: 48.0 / 30))
            XCTAssertEqual(a.lettering.banner(at: 336.0 / 30)?.role, .closing)
            XCTAssertNil(a.lettering.banner(at: cut.clip.seconds))
        }
    }

    func testGuardrailsForInputAndMeaningfulComparisons() {
        let p = song()
        var s = ReelCampaign.Settings()
        for hooks in [[], ["A", "B", "C", "D"], [String(repeating: "m", count: 73)], ["e" + String(repeating: "\u{301}", count: 300)]] {
            s.hooks = hooks
            XCTAssertThrowsError(try ReelCampaign(in: p, playhead: 0, settings: s))
        }
        s.hooks = [" Night ", "Night"]
        s.compareHooks = true
        XCTAssertThrowsError(try ReelCampaign(in: p, playhead: 0, settings: s))
        s.compareHooks = false
        s.bars = 4
        for lines in ["", "   \n", "A\n\n\n\nB", String(repeating: "a", count: 85)] {
            s.lyrics = .bars(lines)
            XCTAssertThrowsError(try ReelCampaign(in: p, playhead: 0, settings: s))
        }
        s.lyrics = .off
        s.look = .colourClouds
        XCTAssertThrowsError(try ReelCampaign(in: p, playhead: 0, settings: s))
    }
}
