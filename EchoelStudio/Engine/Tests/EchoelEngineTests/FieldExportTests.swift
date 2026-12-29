import EchoelCore
import EchoelDSP
import XCTest
@testable import EchoelEngine

/// The Field of a video export: each frame's peak from the mix, the meter's hold and fall, the
/// song's tempo map, and the rule the export is built on — the same song gives the same film, and
/// no frame carries a body reading.
final class FieldExportTests: XCTestCase {
    /// Frame n of a 48 kHz mix is samples n·1600 ..< (n + 1)·1600, however the blocks fall.
    func testEachFramesPeakIsTheLoudestSampleOfItsStretch() {
        var left = [Float](repeating: 0, count: 1_600 * 3 + 400)
        var right = left
        left[100] = 0.5
        right[1_599] = -0.8      // frame 0's last sample
        left[1_600] = 0.25       // frame 1's first
        right[3_500] = .nan      // frame 2: a bad sample is silence
        left[3_501] = 0.1
        left[4_900] = 0.9        // frame 3, which the mix ends inside
        var peaks = FieldExport.Peaks(sampleRate: 48_000)
        var start = 0
        for size in [1_000, 777, 3_000, 2_000] where start < left.count {
            let count = Swift.min(size, left.count - start)
            left.withUnsafeBufferPointer { leftSamples in
                right.withUnsafeBufferPointer { rightSamples in
                    guard let leftBase = leftSamples.baseAddress, let rightBase = rightSamples.baseAddress else { return }
                    peaks.add(left: leftBase + start, right: rightBase + start, count: count)
                }
            }
            start += count
        }
        XCTAssertEqual(peaks.peaks, [0.8, 0.25, 0.1])
        XCTAssertEqual(peaks.finished, [0.8, 0.25, 0.1, 0.9], "the mix ends inside frame 3, and it counts")
        XCTAssertEqual(FieldExport.Peaks(sampleRate: 48_000).finished, [], "no mix, no frames")
    }

    /// The level falls 20 dB a second after a peak, as on the master meter, through the square root.
    func testTheLevelHoldsAndFallsLikeTheMeter() {
        var peaks = [Float](repeating: 0, count: 61)
        peaks[0] = 1
        let levels = FieldExport.levels(peaks: peaks)
        XCTAssertEqual(levels[0], 1, accuracy: 1e-12)
        XCTAssertEqual(levels[30], 0.1.squareRoot(), accuracy: 1e-9, "a tenth after one second")
        XCTAssertEqual(levels[60], 0.01.squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(FieldExport.levels(peaks: [.nan, .infinity, -0.25]), [0, 0, 0.5],
                       "a sample that is no number is silence; a negative peak counts by its size")
    }

    /// At 120 BPM in 4/4 a beat is half a second and a bar two.
    /// The film's bar phase counts the bars of the meter: two bars of 4/4 at 120 BPM take 4 s, a
    /// bar of 7/8 then 1.75 s — its bar line at 5.75 s is a phase of 0, and half way 0.5.
    func testTheFramesBarPhaseFollowsTheMeter() throws {
        var project = Project(tempo: 120)
        try Command.setTimeSignatureChange(at: 2 * MusicalTime.ticksPerBar(.common), TimeSignature(7, 8)).apply(to: &project)
        XCTAssertEqual(FieldExport.frames(of: project, fromSeconds: 4.875, count: 1, levels: [])[0].barPhase, 0.5, accuracy: 1e-9)
        XCTAssertEqual(FieldExport.frames(of: project, fromSeconds: 5.75, count: 1, levels: [])[0].barPhase, 0, accuracy: 1e-9,
                       "the 7/8 bar line, where 4/4 would be at three quarters of a bar")
    }

    func testTheFramesFollowTheSongsTempoMap() {
        let project = Project(tempo: 120, timeSignature: .common, context: MusicalContext(root: 9))
        let frames = FieldExport.frames(of: project, fromSeconds: 0, count: 61, levels: [0.5])
        XCTAssertEqual(frames.count, 61)
        XCTAssertEqual(frames[0].level, 0.5)
        XCTAssertEqual(frames[1].level, 0, "past the mix the level is silence")
        XCTAssertEqual(frames[7].beatPhase, 7.0 / 15, accuracy: 1e-9, "7/30 s is 0.47 of a beat")
        XCTAssertEqual(frames[22].beatPhase, 7.0 / 15, accuracy: 1e-9, "22/30 s: the second beat, as far in")
        XCTAssertEqual(frames[22].barPhase, 22.0 / 60, accuracy: 1e-9)
        XCTAssertEqual(frames[0].tonicHz, 440, accuracy: 1e-9, "A at the song's concert pitch")
        XCTAssertTrue(frames.allSatisfy(\.isPlaying))
        let later = FieldExport.frames(of: project, fromSeconds: 2.1, count: 2, levels: [])
        XCTAssertEqual(later[0].barPhase, 0.05, accuracy: 1e-9, "a short export starts where its bars start")
        XCTAssertEqual(later[0].beatPhase, 0.2, accuracy: 1e-9)
        XCTAssertTrue(FieldExport.frames(of: project, fromSeconds: .nan, count: -3, levels: []).isEmpty)
    }

    /// The rule the export is built on: its Field comes from the song and the mix alone. Two
    /// exports of one song are the same film, frame for frame, and no frame carries a body reading
    /// — a pulse measured while the musician exports changes nothing.
    func testTwoExportsOfOneSongAreTheSameFilm() {
        let project = Project(tempo: 97, tempoChanges: [TempoChange(tick: 7_680, bpm: 132)], timeSignature: .common)
        let peaks = (0..<900).map { (index: Int) -> Float in Float(index % 17) / 17 }
        let levels = FieldExport.levels(peaks: peaks)
        let frames = FieldExport.frames(of: project, fromSeconds: 1.5, count: 900, levels: levels)
        let first = FieldExport.motion(frames)
        let second = FieldExport.motion(FieldExport.frames(of: project, fromSeconds: 1.5, count: 900, levels: levels))
        XCTAssertEqual(first.count, 900)
        XCTAssertEqual(first, second)
        XCTAssertTrue(frames.allSatisfy { $0.pulse == nil && $0.hrv == nil && $0.coherence == nil && $0.breath == nil })
        XCTAssertTrue(first.allSatisfy { !$0.hasPulse && !$0.hasCoherence && $0.pulsePhase == 0 })
        XCTAssertGreaterThan(first.map(\.beatLight).max() ?? 0, 0.3, "full detail, never still: the beat ring shows")
        XCTAssertGreaterThan(Set(first.map(\.fieldPhase)).count, 100, "and the field drifts with the bars")
    }

    /// The film's looks are the ones chosen, from the song's key and bars, the same in two exports
    /// — and its Field is the motion alone, unchanged by them.
    func testAFilmDrawsTheChosenLooksFromTheSongAndTheSameTwice() {
        var project = Project(tempo: 97, tempoChanges: [TempoChange(tick: 7_680, bpm: 132)], timeSignature: .common)
        project.context = MusicalContext(root: 9, scale: .minor)
        let levels = FieldExport.levels(peaks: (0..<900).map { (index: Int) -> Float in Float(index % 17) / 17 })
        let frames = FieldExport.frames(of: project, fromSeconds: 2.1, count: 900, levels: levels)
        let choice = FieldLookChoice(primary: .moire, partner: .weave, mix: 0.4)
        let film = FieldExport.film(frames, look: choice)
        XCTAssertEqual(film, FieldExport.film(FieldExport.frames(of: project, fromSeconds: 2.1, count: 900, levels: levels),
                                              look: choice))
        XCTAssertEqual(film.map(\.field), FieldExport.motion(frames))
        guard let first = film.first, let last = film.last, let lastFrame = frames.last else { return XCTFail("a film") }
        XCTAssertEqual(first.look.primary, .moire)
        XCTAssertEqual(first.look.partner, .weave)
        XCTAssertEqual(first.look.mix, 0.4, accuracy: 1e-12)
        XCTAssertEqual(first.look.weaveSeed, BarWeave.seed(keyMask: BarWeave.keyMask(project.context)))
        XCTAssertEqual(first.look.weavePosition, frames[0].bars + 1, accuracy: 1e-9)
        XCTAssertEqual(last.look.weavePosition, lastFrame.bars + 1, accuracy: 0.05, "the weave keeps up with the bars")
        XCTAssertGreaterThan(Set(film.map(\.look.moirePhase)).count, 100, "the moiré drifts")
    }

    /// Each frame's partials are the live analyzer's window ending with the frame, whatever blocks
    /// the mix is read in — and asking for them leaves the peaks as they were.
    func testEachFramesPartialsAreTheWindowEndingWithItWhateverTheBlocks() {
        let rate = 48_000.0
        let count = 48_000
        var left = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let hertz = index < count / 2 ? 440.0 : 1_760.0
            left[index] = Float(0.5 * sin(2 * Double.pi * hertz * Double(index) / rate))
        }
        left[12_345] = .nan
        let right = left
        func read(_ blocks: [Int], partials: Bool) -> FieldExport.Peaks {
            var peaks = FieldExport.Peaks(sampleRate: rate, partials: partials)
            var start = 0, turn = 0
            while start < count {
                let take = Swift.min(blocks[turn % blocks.count], count - start)
                left.withUnsafeBufferPointer { l in
                    right.withUnsafeBufferPointer { r in
                        guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                        peaks.add(left: lp + start, right: rp + start, count: take)
                    }
                }
                start += take
                turn += 1
            }
            return peaks
        }
        let whole = read([count], partials: true)
        let pieces = read([1_000, 777, 3_000, 2_000], partials: true)
        XCTAssertEqual(pieces.finishedPartials, whole.finishedPartials, "the blocks change nothing")
        XCTAssertEqual(whole.finishedPartials.count, whole.finished.count)
        XCTAssertEqual(read([4_096], partials: false).finished, whole.finished, "the peaks as they were")
        XCTAssertEqual(read([4_096], partials: false).finishedPartials, [])
        // A real offline analysis feeds the same voxel bands for any mix block layout.
        let choice = FieldLookChoice(primary: .voxel, material: .init(surface: .jade, mixPercent: 70))
        let frames = FieldExport.frames(of: Project(tempo: 120), fromSeconds: 0,
                                         count: whole.finished.count, levels: FieldExport.levels(peaks: whole.finished))
        let voxels = FieldExport.film(frames, look: choice, partials: whole.finishedPartials)
        XCTAssertEqual(voxels, FieldExport.film(frames, look: choice, partials: pieces.finishedPartials))
        XCTAssertTrue(voxels.allSatisfy { $0.look.voxel.accent == 0 })
        XCTAssertGreaterThan(voxels[10].look.voxel.levels[5], voxels[10].look.voxel.levels[7])
        XCTAssertGreaterThan(voxels[25].look.voxel.levels[7], voxels[25].look.voxel.levels[5])
        XCTAssertNotEqual(voxels[10].look.voxel.finish,
                          FieldExport.film(frames, look: FieldLookPreset.voxel.choice)[10].look.voxel.finish)

        // The live analyzer, pushed the same mono to the end of frame 10, hears the same.
        let reference = SpectrumAnalyzer(sampleRate: rate)
        let mono = (0..<(11 * 1_600)).map { (index: Int) -> Float in 0.5 * (left[index] + right[index]) }
        mono.withUnsafeBufferPointer { m in if let base = m.baseAddress { reference.push(base, count: m.count) } }
        let tenth = whole.finishedPartials[10]
        XCTAssertEqual(tenth, reference.analyze())
        XCTAssertEqual(tenth.frequencies[0], 440, accuracy: 1.5)
        XCTAssertEqual(whole.finishedPartials[25].frequencies[0], 1_760, accuracy: 2)

        // A stretch from inside the mix hears the analyzer's window before it first: its first
        // frame hears what a film from the start heard at that place.
        var inside = FieldExport.Peaks(sampleRate: rate, partials: true)
        let start = 16_000
        XCTAssertEqual(inside.hearingBefore, 4_096)
        left.withUnsafeBufferPointer { l in
            right.withUnsafeBufferPointer { r in
                guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                inside.hearBefore(left: lp + start - 4_096, right: rp + start - 4_096, count: 4_096)
                inside.add(left: lp + start, right: rp + start, count: 1_600)
            }
        }
        XCTAssertEqual(inside.finishedPartials.first, whole.finishedPartials[10], "frame 10 of the whole, frame 0 of the stretch")
        XCTAssertEqual(FieldExport.Peaks(sampleRate: rate).hearingBefore, 0)
    }

    /// A look that listens hears the mix's partials in a film: the plate takes the figure they
    /// choose and lights, the dish's lattice shows, the aurora's pitch follows; without partials it
    /// is the silent look, and a film of the rings is the same with or without them.
    func testALookThatListensIsFilmedFromTheMixsPartials() {
        let frames = FieldExport.frames(of: Project(tempo: 120), fromSeconds: 0, count: 120, levels: [])
        let tone = Array(repeating: SpectralPeaks([(frequency: 440, amplitude: 0.5)]), count: 120)
        let plate = FieldExport.film(frames, look: FieldLookChoice(primary: .chladni), partials: tone)
        XCTAssertTrue(plate.allSatisfy { $0.plate != nil }, "the plate is stepped while it shows")
        XCTAssertGreaterThan(plate.last?.plate?.light ?? 0, 0, "and lights")
        var fresh = ChladniMotion()
        let chosen = fresh.step(towards: ChladniPlate.modes(frequencies: tone[0].frequencies, amplitudes: tone[0].amplitudes,
                                                            count: tone[0].count),
                                after: 1.0 / 30, still: false)
        XCTAssertEqual(plate.last?.plate?.to, chosen.to, "the figure the partials choose")
        let dish = FieldExport.film(frames, look: FieldLookChoice(primary: .dish), partials: tone)
        XCTAssertEqual(dish.last?.look.primary, .dish)
        XCTAssertNil(dish.last?.plate)
        XCTAssertGreaterThan(dish.last?.look.dishStrength ?? 0, 0)
        let silentDish = FieldExport.film(frames, look: FieldLookChoice(primary: .dish))
        XCTAssertEqual(silentDish.last?.look.dishStrength ?? 1, 0, accuracy: 1e-12, "a silent dish is a mirror")
        let aurora = FieldExport.film(frames, look: FieldLookChoice(primary: .moire, partner: .aurora, mix: 0.5), partials: tone)
        XCTAssertEqual(aurora.last?.look.soundHz ?? 0, 440, accuracy: 1)
        let rings = FieldExport.film(frames, look: FieldLookChoice(), partials: tone)
        XCTAssertEqual(rings.map(\.look.onScreen), FieldExport.film(frames, look: FieldLookChoice()).map(\.look.onScreen))
        XCTAssertTrue(rings.allSatisfy { $0.plate == nil })
        XCTAssertEqual(plate, FieldExport.film(frames, look: FieldLookChoice(primary: .chladni), partials: tone))
        XCTAssertEqual(plate.map(\.field), FieldExport.motion(frames))
    }

    func testTheFrameAtATimeIsTheNearestOfTheFilm() {
        XCTAssertEqual(FieldExport.index(at: 0, count: 90), 0)
        XCTAssertEqual(FieldExport.index(at: 1.0 / 30, count: 90), 1)
        XCTAssertEqual(FieldExport.index(at: 2.999 / 30, count: 90), 3, "a time a hair early is still its frame")
        XCTAssertEqual(FieldExport.index(at: 1_000, count: 90), 89, "past the film: its last frame")
        XCTAssertEqual(FieldExport.index(at: .nan, count: 90), 0)
        XCTAssertEqual(FieldExport.index(at: -1, count: 90), 0)
        XCTAssertEqual(FieldExport.index(at: 5, count: 0), 0)
    }

    /// What the video window previews: the song as it plays, without the body.
    func testWithoutBodyKeepsTheSongAndDropsTheBody() {
        let live = FieldFrame(beatPhase: 0.25, barPhase: 0.5, tonicHz: 330, level: 0.4, pulse: 0.5, hrv: 0.3,
                              coherence: 0.7, breath: 0.6, isPlaying: true)
        let frozen = live.withoutBody
        XCTAssertNil(frozen.pulse)
        XCTAssertNil(frozen.hrv)
        XCTAssertNil(frozen.coherence)
        XCTAssertNil(frozen.breath)
        XCTAssertEqual(frozen.beatPhase, live.beatPhase)
        XCTAssertEqual(frozen.barPhase, live.barPhase)
        XCTAssertEqual(frozen.tonicHz, live.tonicHz)
        XCTAssertEqual(frozen.level, live.level)
        XCTAssertTrue(frozen.isPlaying)
    }
}
