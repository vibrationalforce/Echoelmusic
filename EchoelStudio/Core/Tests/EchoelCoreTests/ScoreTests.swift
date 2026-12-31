import XCTest
@testable import EchoelCore

/// The score is read from the song and never written back: note values, ties, triplets, voices, keys.
final class ScoreTests: XCTestCase {
    private func song(_ notes: [Note], bars: Tick = 4, signature: TimeSignature = .common, changes: [TimeSignatureChange] = [],
                      context: MusicalContext = MusicalContext(root: 0, scale: .major), device: InstrumentDevice = .synth) -> Project {
        let clip = Clip(name: "Line", length: bars * 3840, notes: notes)
        var track = Track(name: "Line", kind: .instrument, clips: [clip], placements: [Placement(clip: clip.id, start: 0)])
        track.instrument.device = device
        return Project(name: "Song", timeSignature: signature, tracks: [track], context: context, timeSignatureChanges: changes)
    }

    private func note(_ pitch: Int, _ start: Tick, _ length: Tick) -> Note { Note(pitch: pitch, start: start, length: length) }

    /// A bar of a voice as text: value (. dotted, 3 triplet), ~ tied on, r rest, W a whole bar's rest.
    private func text(_ score: Score, bar: Int = 0, voice: Int = 0, staff: Int = 0) -> String {
        score.parts[0].staves[staff].bars[bar][voice].items.map { item -> String in
            guard let value = item.value else { return "W" }
            let names: [WrittenValue.Kind: String] = [.breve: "0", .whole: "1", .half: "2", .quarter: "4", .eighth: "8", .sixteenth: "16",
                                                  .thirtySecond: "32", .sixtyFourth: "64"]
            var out = (item.isRest ? "r" : "") + (names[value.kind] ?? "?") + (value.dotted ? "." : "")
            if let tuplet = item.tuplet { out = (tuplet.starts ? "[" : "") + out + "t" + (tuplet.ends ? "]" : "") }
            return out + (item.heads.contains(where: \.tiedOn) ? "~" : "")
        }.joined(separator: " ")
    }

    func testEveryBarHoldsExactlyItsTicksAt960PerQuarter() throws {
        XCTAssertEqual(MusicalTime.ticksPerQuarter, 960)
        XCTAssertEqual(WrittenValue(.quarter).ticks, 960)
        // Seeded lines in every signature: whatever is played, each voice fills each bar without a gap or an overlap.
        var seed: UInt64 = 7
        func random(_ range: Range<Int>) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return range.lowerBound + Int((seed >> 33) % UInt64(range.count))
        }
        for signature in [(4, 4), (3, 4), (2, 4), (5, 4), (6, 8), (9, 8), (12, 8), (7, 8), (5, 8), (3, 8), (2, 2), (3, 2), (4, 2), (6, 4), (3, 16), (7, 16), (5, 32), (1, 1)] {
            for round in 0..<12 {
                let step = [1, 60, 120, 160, 240, 320, 480][round % 7]
                let notes = (0..<30).map { _ in
                    note(random(30..<90), Tick(random(0..<(15_360 / step)) * step), Tick(Swift.max(random(1..<16) * step, 1)))
                }
                let score = try Score(song(notes, signature: TimeSignature(signature.0, signature.1)))
                for staff in score.parts[0].staves {
                    XCTAssertEqual(staff.bars.count, score.bars.count)
                    for (bar, voices) in zip(score.bars, staff.bars) {
                        XCTAssertFalse(voices.isEmpty)
                        for voice in voices {
                            var at = bar.start
                            for item in voice.items {
                                XCTAssertEqual(item.start, at, "\(signature) round \(round)")
                                XCTAssertGreaterThan(item.length, 0)
                                if let value = item.value {
                                    XCTAssertEqual(item.tuplet == nil ? value.ticks : value.ticks * 2 / 3, item.length, "\(signature) round \(round)")
                                } else {
                                    XCTAssertEqual(item.length, bar.length)
                                    XCTAssertTrue(item.isRest, "a note without a value in \(signature) round \(round)")
                                }
                                at = item.end
                            }
                            XCTAssertEqual(at, bar.end, "\(signature) round \(round)")
                        }
                    }
                }
            }
        }
    }

    func testEveryNoteIsOnThePageOnceWithItsWholeLength() throws {
        let notes = [note(60, 0, 1200), note(64, 480, 3000), note(67, 480, 3000), note(60, 5000, 77), note(72, 7680, 9999)]
        let score = try Score(song(notes, bars: 5))
        var length: [NoteID: Tick] = [:], starts: [NoteID: Int] = [:]
        for staff in score.parts[0].staves { for bar in staff.bars { for voice in bar { for item in voice.items { for head in item.heads {
            guard let id = head.note else { return XCTFail("a clip's note lost its identity") }
            length[id, default: 0] += item.length
            if !head.tiedFromBefore { starts[id, default: 0] += 1 }
        } } } } }
        XCTAssertEqual(Set(starts.keys), Set(notes.map(\.id)))
        XCTAssertTrue(starts.values.allSatisfy { $0 == 1 })
        XCTAssertEqual(length[notes[0].id], 1200)
        XCTAssertEqual(length[notes[1].id], 3000)
        XCTAssertEqual(score.parts[0].roundedNotes, 2)
    }

    func testANoteIsTiedAcrossAChangeFromFourFourToThreeFour() throws {
        let change = TimeSignatureChange(tick: 3840, signature: TimeSignature(3, 4))
        let score = try Score(song([note(60, 2880, 1920), note(62, 4800, 1920)], bars: 2, changes: [change]))
        XCTAssertEqual(score.bars.map(\.length), [3840, 2880])
        XCTAssertEqual(score.bars.map(\.showsSignature), [true, true])
        XCTAssertEqual(text(score, bar: 0), "r2 r4 4~")
        XCTAssertEqual(text(score, bar: 1), "4 2")
        XCTAssertEqual(score.parts[0].staves[0].bars[1][0].items[0].heads[0].tiedFromBefore, true)
    }

    func testThreeTripletEighthsOf320TicksStandUnderOneBracket() throws {
        let score = try Score(song([note(60, 0, 320), note(62, 320, 320), note(64, 640, 320), note(65, 960, 960)], bars: 1))
        XCTAssertEqual(text(score), "[8t 8t 8t] 4 r2")
        XCTAssertEqual(score.parts[0].roundedNotes, 0)
    }

    func testTripletsOfEverySize() throws {
        XCTAssertEqual(text(try Score(song([note(60, 0, 640), note(60, 640, 640), note(60, 1280, 640)], bars: 1))), "[4t 4t 4t] r2")
        XCTAssertEqual(text(try Score(song([note(60, 0, 1280), note(60, 1280, 1280), note(60, 2560, 1280)], bars: 1))), "[2t 2t 2t]")
        XCTAssertEqual(text(try Score(song((0..<6).map { note(60, Tick($0) * 160, 160) }, bars: 1))),
                       "[16t 16t 16t] [16t 16t 16t] r4 r2")
        XCTAssertEqual(text(try Score(song([note(60, 0, 640), note(60, 640, 320)], bars: 1))), "[4t 8t] r4 r2")
        XCTAssertEqual(text(try Score(song([note(60, 0, 160), note(60, 160, 640), note(60, 800, 160)], bars: 1))), "[16t 4t 16t] r4 r2")
    }

    func testValuesShowTheBeat() throws {
        XCTAssertEqual(text(try Score(song([note(60, 0, 1200)], bars: 1))), "4~ 16 r8. r2".replacingOccurrences(of: "r8.", with: "r16 r8"))
        XCTAssertEqual(text(try Score(song([note(60, 480, 960), note(60, 1440, 480)], bars: 1))), "r8 4 8 r2")
        XCTAssertEqual(text(try Score(song([note(60, 1440, 960)], bars: 1))), "r4 r8 8~ 8 r8 r4")
        XCTAssertEqual(text(try Score(song([note(60, 0, 1440), note(60, 1440, 480)], bars: 1))), "4. 8 r2")
        let six = TimeSignature(6, 8)
        XCTAssertEqual(text(try Score(song([note(60, 0, 1920)], bars: 1, signature: six))), "4.~ 8 r4")
        XCTAssertEqual(text(try Score(song([note(60, 0, 2880)], bars: 1, signature: six))), "2.")
        XCTAssertEqual(text(try Score(song([note(60, 0, 1440)], bars: 1, signature: six))), "4. r4.")
        XCTAssertEqual(text(try Score(song([note(60, 0, 3840)], bars: 1))), "1")
        XCTAssertEqual(text(try Score(song([note(60, 0, 2880)], bars: 1, signature: TimeSignature(3, 4)))), "2.")
    }

    /// Quantising is reading: a loose take reads clean, and the song it is read from stays as it was played.
    func testALooseTakeReadsCleanAndTheSongStaysAsPlayed() throws {
        let played = [note(60, 12, 430), note(62, 497, 400), note(64, 951, 500), note(65, 1455, 440), note(67, 1933, 1870)]
        let project = song(played, bars: 1)
        let score = try Score(project)
        XCTAssertEqual(text(score), "8 8 8 8 2")
        XCTAssertEqual(score.parts[0].roundedNotes, 5)
        XCTAssertEqual(project.tracks[0].clips[0].notes, played)
        let triplets = [note(60, 9, 300), note(62, 331, 290), note(64, 628, 320)]
        XCTAssertEqual(text(try Score(song(triplets, bars: 1))), "[8t 8t 8t] r4 r2")
    }

    /// Two MPE fingers on one pitch are two notes on paper, each in its own voice; a doubled placement is one.
    func testOnePitchFromTwoFingersIsTwoNotes() throws {
        var first = note(60, 0, 1920), second = note(60, 0, 1920)
        first.pitchBends = [Note.PitchBend(offset: 0, value: 0x8100_0000)]
        second.pitchBends = [Note.PitchBend(offset: 0, value: 0x7F00_0000)]
        let score = try Score(song([first, second], bars: 1))
        XCTAssertEqual(score.parts[0].staves[0].bars[0].count, 2)
        XCTAssertEqual([text(score, voice: 0), text(score, voice: 1)], ["2 r2", "2 r2"])
        let late = try Score(song([note(60, 0, 1920), note(60, 480, 480)], bars: 1))
        XCTAssertEqual([text(late, voice: 0), text(late, voice: 1)], ["2 r2", "r8 8 r4 r2"])
        var doubled = song([note(60, 0, 1920)], bars: 1)
        doubled.tracks[0].placements.append(Placement(clip: doubled.tracks[0].clips[0].id, start: 0))
        XCTAssertEqual(try Score(doubled).parts[0].staves[0].bars[0].count, 1)
    }

    /// Written D4 sounds C4 on a B♭ clarinet, and C major is read as D major.
    func testABFlatClarinetReadsD4WhereC4Sounds() throws {
        var project = song([note(60, 0, 960), note(64, 960, 960)], bars: 1)
        try Command.setNotation(project.tracks[0].id, PartNotation(transposition: -2)).apply(to: &project)
        let score = try Score(project)
        let heads = score.parts[0].staves[0].bars[0][0].items.compactMap(\.heads.first)
        XCTAssertEqual(heads.map(\.sounding), [60, 64])
        XCTAssertEqual(heads.map(\.written), [SpelledNote(.d), SpelledNote(.f, 1)])
        XCTAssertEqual(heads.map(\.octave), [4, 4])
        XCTAssertEqual(score.parts[0].key.fifths, 2)
        XCTAssertEqual(heads.map(\.showsAccidental), [false, false])
    }

    @MainActor func testPartSettingsAreOneUndoableEditThatChangesNoSound() throws {
        let store = ProjectStore(project: song([note(60, 0, 960)], bars: 1))
        let track = store.project.tracks[0].id, before = store.project, sound = MIDIFile.data(for: before)
        try store.perform(.setNotation(track, PartNotation(transposition: -2, staves: .bass)))
        XCTAssertEqual(try Score(store.project).parts[0].staves.map(\.clef), [.bass])
        XCTAssertEqual(MIDIFile.data(for: store.project), sound)
        XCTAssertThrowsError(try store.perform(.setNotation(track, PartNotation(transposition: 37))))
        store.undo()
        XCTAssertEqual(store.project, before)
        store.redo()
        XCTAssertEqual(store.project.tracks[0].notation?.transposition, -2)
        let audio = TrackID()
        try store.perform(.addTrack(id: audio, name: "Take", kind: .audio, index: nil))
        XCTAssertThrowsError(try store.perform(.setNotation(audio, PartNotation())), "an audio track has no notes")
    }

    /// Beams as text: ( begins, - goes on, ) ends, > and < are hooks, . no beam; one group of signs per level.
    private func beams(_ notes: [Note], _ signature: TimeSignature = .common) throws -> String {
        try Score(song(notes, bars: 1, signature: signature), finest: .thirtySecond).parts[0].staves[0].bars[0][0].items.map { item in
            item.beams.isEmpty ? "." : item.beams.map { [.begins: "(", .goesOn: "-", .ends: ")", .hooksForward: ">", .hooksBack: "<"][$0] ?? "?" }.joined()
        }.joined(separator: " ")
    }

    func testBeamsShowTheBeat() throws {
        func run(_ lengths: [Tick]) -> [Note] {
            var at: Tick = 0
            return lengths.map { length in defer { at += length }; return note(60 + Int(at / 60) % 12, at, length) }
        }
        XCTAssertEqual(try beams(run(Array(repeating: 480, count: 8))), "( - - ) ( - - )")
        XCTAssertEqual(try beams(run(Array(repeating: 480, count: 6)), TimeSignature(3, 4)), "( - - - - )")
        XCTAssertEqual(try beams(run(Array(repeating: 480, count: 6)), TimeSignature(6, 8)), "( - ) ( - )")
        XCTAssertEqual(try beams(run(Array(repeating: 480, count: 5)), TimeSignature(5, 8)), "( ) ( - )")
        XCTAssertEqual(try beams(run(Array(repeating: 480, count: 7)), TimeSignature(7, 8)), "( ) ( ) ( - )")
        XCTAssertEqual(try beams(run([240, 240, 240, 240, 480, 480, 1920])), "(( -- -- )) ( ) .")
        XCTAssertEqual(try beams(run([720, 240, 240, 720, 1920])), "( )< (> ) .")
        XCTAssertEqual(try beams(run([240, 480, 240, 2880])), "(> - )< .")
        XCTAssertEqual(try beams(run([320, 320, 320, 2880])), "( - ) .")
        // A rest ends a beam, and an eighth on its own has a flag.
        XCTAssertEqual(try beams([note(60, 0, 480), note(60, 960, 480), note(60, 1440, 480)]), ". . ( ) .")
    }

    func testKeySignatures() {
        func fifths(_ root: Int, _ scale: Scale, _ transposition: Int = 0) -> Int {
            KeySignature(MusicalContext(root: root, scale: scale), transposition: transposition).fifths
        }
        XCTAssertEqual([0, 7, 2, 9, 4, 11, 6, 1, 8, 3, 10, 5].map { fifths($0, .major) }, [0, 1, 2, 3, 4, 5, 6, -5, -4, -3, -2, -1])
        XCTAssertEqual([9, 4, 11, 6, 1, 8, 3, 10, 5, 0, 7, 2].map { fifths($0, .minor) }, [0, 1, 2, 3, 4, 5, -6, -5, -4, -3, -2, -1])
        XCTAssertEqual([fifths(2, .dorian), fifths(4, .phrygian), fifths(5, .lydian), fifths(7, .mixolydian), fifths(11, .locrian)], [0, 0, 0, 0, 0])
        XCTAssertEqual([fifths(9, .harmonicMinor), fifths(9, .minorPentatonic), fifths(0, .blues), fifths(5, .chromatic)], [0, 0, -3, 0])
        // Every key every transposition can ask for has a signature a page can print, and its letters agree with it.
        for scale in Scale.allCases { for root in 0..<12 { for transposition in PartNotation.transpositionRange {
            let key = KeySignature(MusicalContext(root: root, scale: scale), transposition: transposition)
            XCTAssertTrue((-7...7).contains(key.fifths))
            guard let mode = key.mode, mode == .major || mode == .minor || mode == scale, let tonic = key.spelling.tonic else { continue }
            for note in KeySpelling(tonic: tonic, scale: mode).notes where mode.intervals.contains((note.pitchClass - tonic.pitchClass + 12) % 12) {
                XCTAssertEqual(key.alteration(of: note.letter), note.accidental, "\(root) \(scale) \(transposition)")
            }
        } } }
    }

    func testAnAccidentalStandsOncePerBarAndIsTakenBack() throws {
        let line = [note(61, 0, 960), note(61, 960, 960), note(60, 1920, 960), note(61, 2880, 1920), note(61, 4800, 960)]
        let score = try Score(song(line, bars: 2))
        let shown = score.parts[0].staves[0].bars.map { $0[0].items.compactMap(\.heads.first).map(\.showsAccidental) }
        // D♭: shown, standing, C natural on its own line needs none; tied over the bar line it is not repeated, struck again it is.
        XCTAssertEqual(shown, [[true, false, false, false], [false, true]])
        let sharp = try Score(song([note(66, 0, 960), note(65, 960, 960)], bars: 1))
        XCTAssertEqual(sharp.parts[0].staves[0].bars[0][0].items.compactMap(\.heads.first).map(\.showsAccidental), [true, true])
    }

    func testClefsFollowTheRangeAndAPianoGetsTwoStaves() throws {
        XCTAssertEqual(try Score(song([note(72, 0, 960)])).parts[0].staves.map(\.clef), [.treble])
        XCTAssertEqual(try Score(song([note(40, 0, 960)])).parts[0].staves.map(\.clef), [.bass])
        let piano = try Score(song([note(40, 0, 1920), note(76, 0, 960), note(77, 960, 960)], bars: 1))
        XCTAssertEqual(piano.parts[0].staves.map(\.clef), [.treble, .bass])
        XCTAssertEqual([text(piano, staff: 0), text(piano, staff: 1)], ["4 4 r2", "2 r2"])
    }

    func testDrumsStandAsStrokesWithTheFeetInTheirOwnVoice() throws {
        let beat = [note(36, 0, 30), note(42, 0, 30), note(42, 480, 30), note(38, 960, 30), note(42, 960, 30), note(42, 1440, 30)]
        let score = try Score(song(beat, bars: 1, device: .drums))
        XCTAssertTrue(score.parts[0].isPercussion)
        XCTAssertEqual(score.parts[0].staves.map(\.clef), [.percussion])
        XCTAssertEqual([text(score, voice: 0), text(score, voice: 1)], ["8 8 8 8 r2", "4 r4 r2"])
        XCTAssertEqual(score.parts[0].roundedNotes, 0)
    }

    func testAPartOnItsOwnHasTheBarsOfTheWholeScore() throws {
        var project = song([note(60, 0, 960)], bars: 1)
        let long = Clip(name: "Long", length: 5 * 3840, notes: [note(50, 4 * 3840, 960)])
        project.tracks.append(Track(name: "Bass", kind: .instrument, clips: [long], placements: [Placement(clip: long.id, start: 0)]))
        XCTAssertEqual(try Score(project, track: project.tracks[0].id).bars.count, 5)
        XCTAssertEqual(try Score(project, track: project.tracks[0].id).parts.count, 1)
        XCTAssertEqual(try Score(project).parts.map(\.name), ["Line", "Bass"])
    }

    func testAnArpeggioIsWrittenOutAndASilentSongIsOneBar() throws {
        var project = song([note(60, 0, 960), note(64, 0, 960)], bars: 1)
        project.tracks[0].arpeggio = Arpeggio(isOn: true)
        let played = MIDIFile.events(of: project.tracks[0], channel: 0, meter: project.meterMap).filter { $0.bytes[0] & 0xF0 == 0x90 }.count
        let heads = try Score(project).parts[0].staves[0].bars[0].flatMap(\.items).flatMap(\.heads).filter { !$0.tiedFromBefore }
        XCTAssertEqual(heads.count, played)
        XCTAssertGreaterThan(played, 2)
        XCTAssertEqual(text(try Score(song([]))), "W")
        XCTAssertThrowsError(try Score(Project())) { XCTAssertEqual($0 as? Score.Failure, .noInstrument) }
    }

    func testAScoreNoProgramCouldOpenIsRefusedAndACancelledOneStops() {
        let last = song([note(60, 0, 30)], signature: TimeSignature(1, 32))
        var far = last
        far.tracks[0].placements = [Placement(clip: last.tracks[0].clips[0].id, start: MusicalTime.maximumTick - 3840)]
        XCTAssertThrowsError(try Score(far)) { XCTAssertEqual($0 as? Score.Failure, .tooLong) }
        XCTAssertThrowsError(try Score(last, checkpoint: { throw CancellationError() })) { XCTAssertTrue($0 is CancellationError) }
    }

    func testANoteBelowEveryWrittenOctaveIsCounted() throws {
        let score = try Score(song([note(5, 0, 960), note(12, 960, 960)], bars: 1))
        XCTAssertEqual(score.parts[0].tooLow, 1)
        XCTAssertEqual(score.parts[0].staves[0].bars[0][0].items.flatMap(\.heads).map(\.octave), [0])
    }

    /// Played 40 ticks early and cut by the clip's end, the downbeat stands in the bar it belongs to.
    func testAStrokeJustBeforeTheLastLineIsOnThePage() throws {
        let line = try Score(song([note(60, 0, 960), note(64, 3_800, 40)], bars: 1))
        XCTAssertEqual(line.bars.count, 2)
        XCTAssertEqual(text(line, bar: 1), "4 r4 r2")
        let kit = try Score(song([note(42, 2_880, 40), note(42, 3_360, 40), note(36, 3_810, 30)], bars: 1, device: .drums))
        XCTAssertEqual(kit.parts[0].staves[0].bars[1].flatMap { $0 }.flatMap(\.items).flatMap(\.heads).map(\.sounding), [36])
        XCTAssertEqual(try Score(song([note(60, 0, 3_841)], bars: 2)).bars.count, 1, "a tick over the line is no bar")
    }

    func testThreeAgainstFourStandsInTwoVoices() throws {
        let left = (0..<3).map { note(48, Tick($0) * 320, 320) }, right = (0..<4).map { note(72, Tick($0) * 240, 240) }
        let score = try Score(song(left + right, bars: 1))
        XCTAssertEqual(score.parts[0].roundedNotes, 0)
        let staves = try Score(song(left + right, bars: 1)).parts[0].staves
        XCTAssertEqual(Set(staves.indices.flatMap { staff in staves[staff].bars[0].indices.map { text(score, voice: $0, staff: staff) } }),
                       ["16 16 16 16 r4 r2", "[8t 8t 8t] r4 r2"])
        let line = [note(60, 0, 160), note(62, 160, 160), note(64, 320, 160), note(65, 480, 240), note(67, 720, 240)]
        XCTAssertEqual(text(try Score(song(line, bars: 1))), "[16t 16t 16t] 16 16 r4 r2")
    }

    func testARunOfThirtySecondsStaysBesideALooseNote() throws {
        let run = (0..<8).map { note(60 + $0, Tick($0) * 120, 120) }
        let score = try Score(song(run + [note(36, 7, 953)], bars: 1))
        XCTAssertEqual(score.parts[0].roundedNotes, 1)
        XCTAssertEqual(text(score), "32 32 32 32 32 32 32 32 r4 r2")
        let hats = (0..<8).map { note(42, Tick($0) * 120, 30) }
        let kit = try Score(song(hats + [note(38, 485, 30)], bars: 1, device: .drums))
        XCTAssertEqual(kit.parts[0].staves[0].bars[0].flatMap(\.items).flatMap(\.heads).filter { $0.sounding == 42 }.count, 8)
        XCTAssertEqual(kit.missing, [])
    }

    func testWhatIsNotOnThePageIsSaid() throws {
        let kit = try Score(song([note(42, 5, 30), note(42, 38, 30)], bars: 1, device: .drums))
        XCTAssertEqual(kit.missing, ["One drum stroke falls together with another and is not written. Choose a shorter note."])
        var baritone = song([note(108, 0, 960), note(10, 960, 960), note(60, 1_920, 960)], bars: 1)
        baritone.tracks[0].notation = PartNotation(transposition: -21)
        XCTAssertEqual(try Score(baritone).missing, ["One note above G9 is not written."])
        XCTAssertEqual(try Score(song([note(10, 0, 960)], bars: 1)).missing, ["One note below C0 is not written."])
    }

    /// Whatever is played, straight, in triplets, loose or all at once: every bar is full, every item
    /// has a value, and every note stands on the page once or is counted.
    func testNoNoteIsLostWhateverIsPlayed() throws {
        var seed: UInt64 = 20_261_231
        func random(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % count
        }
        let signatures = [TimeSignature.common, TimeSignature(3, 4), TimeSignature(6, 8), TimeSignature(7, 8), TimeSignature(5, 16), TimeSignature(2, 2)]
        for round in 0..<600 {
            let grids: [Tick] = [[240], [320], [120], [160], [240, 320], [240, 160], [1]][random(7)]
            let notes = (0..<(1 + random(14))).map { _ -> Note in
                let grid = grids[random(grids.count)]
                let slots = Int(7_680 / grid)
                let start = Tick(random(slots)) * grid
                return note(36 + random(48), start, Swift.max(20, Swift.min(Tick(1 + random(6)) * Swift.max(grid, 90), 7_680 - start)))
            }
            let drums = round % 4 == 0
            let score = try Score(song(notes, bars: 2, signature: signatures[random(signatures.count)], device: drums ? .drums : .synth))
            var heads = 0
            for staff in score.parts[0].staves {
                for (bar, voices) in zip(score.bars, staff.bars) {
                    for voice in voices {
                        XCTAssertEqual(voice.items.reduce(0) { $0 + $1.length }, bar.length, "round \(round)")
                        XCTAssertTrue(voice.items.allSatisfy { $0.value != nil || ($0.isRest && $0.length == bar.length) }, "round \(round) \(notes.map { [$0.start, $0.length] })")
                        heads += voice.items.flatMap(\.heads).filter { !$0.tiedFromBefore }.count
                    }
                }
            }
            let copies = notes.count - Set(notes.map { "\($0.pitch) \($0.start) \($0.length)" }).count
            XCTAssertEqual(heads + score.parts[0].mergedStrokes + copies, notes.count, "round \(round)")
        }
    }
}
