import EchoelCore
import EchoelDSP
import Foundation
import XCTest
@testable import EchoelEngine

/// The stretches between a song's markers, cut at the frames the WAV file's cue points sit at.
final class MarkerSectionsTests: XCTestCase {
    private let bar = MusicalTime.ticksPerBar(.common)

    private func spans(_ sections: [MarkerSections.Section]) -> [[Int]] {
        sections.map { [$0.span.startFrame, $0.span.endFrame] }
    }

    func testSectionsStartAtTheFramesOfTheFilesCuePointsAcrossATempoChange() throws {
        var project = Project(tempo: 120)
        try Command.setTempoChange(at: 4 * bar, bpm: 60).apply(to: &project)
        try Command.addMarker(at: 0, name: "Intro").apply(to: &project)
        try Command.addMarker(at: 4 * bar, name: "Slow").apply(to: &project)
        try Command.addMarker(at: 5 * bar, name: "Later").apply(to: &project)
        let rate = 44_100.0
        let cues = WAVFile.cues(for: project, sampleRate: rate)
        let total = cues[2].frame + 100_000
        let sections = MarkerSections.sections(for: project, sampleRate: rate, frameCount: total)
        XCTAssertEqual(sections.map(\.name), ["Intro", "Slow", "Later"])
        XCTAssertEqual(sections.map(\.span.startFrame), cues.map(\.frame), "one time base with the file's cue points")
        XCTAssertEqual(sections.map(\.span.endFrame), [cues[1].frame, cues[2].frame, total])
        XCTAssertEqual(cues[1].frame, Int((8 * rate).rounded()), "four bars at 120 BPM")
        XCTAssertEqual(cues[2].frame - cues[1].frame, Int((4 * rate).rounded()), "one bar at 60")
    }

    func testTheStretchBeforeAFirstMarkerIsNamedStart() throws {
        var project = Project(tempo: 120)
        try Command.addMarker(at: bar, name: "Verse").apply(to: &project)
        let sections = MarkerSections.sections(for: project, sampleRate: 48_000, frameCount: 480_000)
        XCTAssertEqual(sections.map(\.name), [MarkerSections.startName, "Verse"])
        XCTAssertEqual(spans(sections), [[0, 96_000], [96_000, 480_000]])
    }

    func testAMarkerAtTheStartNeedsNoStartSection() throws {
        var project = Project(tempo: 120)
        try Command.addMarker(at: 0, name: "Intro").apply(to: &project)
        let sections = MarkerSections.sections(for: project, sampleRate: 48_000, frameCount: 48_000)
        XCTAssertEqual(spans(sections), [[0, 48_000]])
        XCTAssertEqual(sections.map(\.name), ["Intro"])
    }

    func testMarkersAtOrBehindTheEndAndNoMarkersGiveNoSection() throws {
        var project = Project(tempo: 120)
        XCTAssertTrue(MarkerSections.sections(for: project, sampleRate: 48_000, frameCount: 48_000).isEmpty, "no markers")
        try Command.addMarker(at: 0, name: "Intro").apply(to: &project)
        try Command.addMarker(at: 8 * bar, name: "Beyond").apply(to: &project)
        let sections = MarkerSections.sections(for: project, sampleRate: 48_000, frameCount: 96_000)
        XCTAssertEqual(sections.map(\.name), ["Intro"], "a marker behind the end is left out")
        XCTAssertEqual(spans(sections), [[0, 96_000]])
        let atEnd = MarkerSections.sections(for: project, sampleRate: 48_000, frameCount: 8 * 96_000)
        XCTAssertEqual(atEnd.map(\.name), ["Intro"], "a marker on the very last frame count is not inside the file")
        XCTAssertTrue(MarkerSections.sections(for: project, sampleRate: 48_000, frameCount: 0).isEmpty)
    }

    func testCuesAtTheSameFrameKeepTheLastAndNoSectionIsEmptyAndTheCountIsBounded() {
        let same = MarkerSections.sections(cues: [WAVCue(frame: 10, name: "A"), WAVCue(frame: 10, name: "B"),
                                                  WAVCue(frame: 0, name: "Z")], frameCount: 100)
        XCTAssertEqual(same.map(\.name), ["Z", "B"], "in order; the same frame leaves the later cue")
        XCTAssertEqual(spans(same), [[0, 10], [10, 100]])
        let many = (0..<2_000).map { WAVCue(frame: $0, name: "M\($0)") }
        let capped = MarkerSections.sections(cues: many, frameCount: 5_000)
        XCTAssertEqual(capped.count, SectionLoudness.maximumSections)
        XCTAssertEqual(capped.last?.span.endFrame, 1_024, "the cap cuts the list, not a section")
    }
}
