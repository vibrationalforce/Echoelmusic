import EchoelCore
import EchoelDSP
import EchoelEngine
import XCTest

final class VideoPadAudioTests: XCTestCase {
    /// 2 x 1 s at 48 kHz. A quiet alternating sequence makes the slide filter measurable.
    private func player(video: Bool = true, note: Note? = nil, reverse: Bool = false,
                        twoTracks: Bool = false, stereo: Bool = false, controls: [ControlChange] = []) throws -> EngineCore {
        var song = Project(tempo: 120)
        let track = TrackID(), audioID = MediaID()
        let movie = MediaFile(name: "Take", path: "Media/Take.mov", frameCount: 96_000,
                              sampleRate: 48_000, kind: .video)
        let audio = MediaFile(id: audioID, name: "Chops", path: VideoPadPlan.path(source: movie.id, audio: audioID),
                              frameCount: 96_000, sampleRate: 48_000)
        try Command.addTrack(id: track, name: "Performance", kind: .instrument, index: nil).apply(to: &song)
        try Command.setInstrumentDevice(track, .sampler).apply(to: &song)
        if video { try Command.addMedia(movie).apply(to: &song) }
        try Command.addMedia(audio).apply(to: &song)
        try Command.setInstrumentSample(track, audioID).apply(to: &song)
        let slices = [SampleSlice(start: 0), SampleSlice(start: 48_000, reverse: reverse)]
        try Command.setSamplerSlices(track, slices).apply(to: &song)
        if let note {
            let clip = ClipID()
            try Command.createClip(track: track, id: clip, name: "Phrase", length: 3_840).apply(to: &song)
            try Command.addNotes(clip, [note]).apply(to: &song)
            if !controls.isEmpty { try Command.setControls(clip, controls).apply(to: &song) }
            try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &song)
        }
        let samples: [Float] = (0..<96_000).map { $0.isMultiple(of: 2) ? 0.125 : -0.125 }
        let buffer = try XCTUnwrap(stereo
            ? SampleBuffer(left: samples, right: samples.map { -0.5 * $0 }, sampleRate: 48_000)
            : SampleBuffer(samples: samples, sampleRate: 48_000))
        var slots = [track: 0]
        if twoTracks {
            let other = TrackID()
            try Command.addTrack(id: other, name: "Second", kind: .instrument, index: nil).apply(to: &song)
            try Command.setInstrumentDevice(other, .sampler).apply(to: &song)
            try Command.setInstrumentSample(other, audioID).apply(to: &song)
            try Command.setSamplerSlices(other, slices).apply(to: &song)
            slots[other] = 1
        }
        let core = EngineCore(sampleRate: 48_000, slotCapacity: slots.count)
        core.publish(EngineSnapshot(plan: PlaybackPlan(compiling: song), project: song, slots: slots,
                                    sampleRate: 48_000, generation: 1, samples: [audioID: buffer]))
        _ = render(core, 64)
        return core
    }

    private func render(_ core: EngineCore, _ frames: Int) -> [Float] {
        pair(core, frames).left
    }

    private func pair(_ core: EngineCore, _ frames: Int) -> (left: [Float], right: [Float]) {
        var left = [Float](repeating: 0, count: frames)
        var right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let a = l.baseAddress, let b = r.baseAddress else { return }
                core.render(frameCount: frames, left: a, right: b)
            }
        }
        XCTAssertTrue(left.allSatisfy(\.isFinite))
        XCTAssertTrue(right.allSatisfy(\.isFinite))
        return (left, right)
    }

    func testStereoVideoMaintainsSideInformationThroughExpressionWithoutASecondClock() throws {
        for video in [true, false] {
            let core = try player(video: video, reverse: true, stereo: true)
            core.playLive(slot: 0, status: 0xD1, 120, 0)
            core.playLive(slot: 0, status: 0xB1, 74, 15)
            core.playLive(slot: 0, status: 0xE1, 0, 48) // −12 semitones
            core.playLive(slot: 0, status: 0x91, 37, 100)
            let (left, right) = pair(core, 2_048)
            XCTAssertTrue(left.contains { abs($0) > 0.0001 })
            for i in left.indices {
                XCTAssertEqual(right[i], left[i] * (video ? -0.5 : 1), accuracy: 0.000001)
            }
            if video { XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, 95_999 - 1_024) }
            else { XCTAssertNil(core.videoPadPosition(slot: 0)) }
        }
    }

    func testLoopKeepsLiveMemberBendEvenBeforeANoteAndBesideRecordedControls() throws {
        // At 120 BPM this loop wraps every 6000 frames. Neither a wheel in
        // the clip nor the release of its pad may reset the live channel.
        let core = try player(note: Note(pitch: 37, start: 5, length: 10),
                              controls: [.init(kind: .pitchBend, start: 1, value: 12_288)])
        core.setLoop(0..<240)
        core.play()
        core.playLive(slot: 0, status: 0xE1, 0, 80)
        _ = render(core, 6_050)
        XCTAssertEqual(core.wrapCount, 1)
        core.playLive(slot: 0, status: 0x91, 36, 100)
        _ = render(core, 50)
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, 100)
        _ = render(core, 1_000)
        core.playLive(slot: 0, status: 0x91, 36, 100)
        _ = render(core, 4_950)
        XCTAssertEqual(core.wrapCount, 2)
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, 9_900)
        core.playLive(slot: 0, status: 0xE1, 0, 64)
        _ = render(core, 50)
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, 9_950)
    }

    func testPreStrikeBendAndReverseUseActualSourceFrameAndResetOnDisconnect() throws {
        let core = try player(reverse: true)
        core.playLive(slot: 0, status: 0xE1, 0, 80, source: 2) // 10240 = +12 st
        core.playLive(slot: 0, status: 0x91, 37, 100, source: 2)
        _ = render(core, 256)
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.index, 1)
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, 95_999 - 512)
        core.playLive(slot: 0, status: 0xE1, 0, 0, source: 1)
        core.playLive(slot: 0, status: 0xE2, 0, 0, source: 2)
        _ = render(core, 256)
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, 95_999 - 1_024)
        core.resetVideoPadSource(source: 2)
        _ = render(core, 256)
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, 95_999 - 1_280)
        core.playLive(slot: 0, status: 0xB0, 120, 0)
        _ = render(core, 256)
        XCTAssertNil(core.videoPadPosition(slot: 0))
        XCTAssertNil(core.videoPadPosition(slot: 1))
        XCTAssertNil(core.videoPadPosition(slot: -1))
    }

    func testMemberPressurePolyPressureAndSlideAffectOnlyMatchingVoices() throws {
        func level(_ status: UInt8, _ a: UInt8, _ b: UInt8) throws -> Float {
            let core = try player()
            core.playLive(slot: 0, status: 0x91, 36, 100)
            core.playLive(slot: 0, status: status, a, b)
            return render(core, 3_072).suffix(128).reduce(Float(0)) { $0 + abs($1) }
        }
        let neutral = try level(0xD1, 0, 0)
        XCTAssertGreaterThan(neutral, 0)
        XCTAssertEqual(try level(0xD2, 127, 0), neutral)
        XCTAssertEqual(try level(0xA1, 37, 127), neutral)
        XCTAssertGreaterThan(try level(0xD1, 127, 0), neutral * 1.3)
        XCTAssertGreaterThan(try level(0xA1, 36, 127), neutral * 1.3)
        XCTAssertLessThan(try level(0xB1, 74, 0), neutral * 0.15)
        XCTAssertGreaterThan(try level(0xB1, 74, 127), neutral * 1.2)
    }

    func testAddressedExpressionHonoursOwnerAndNeverFollowsAReusedPad() throws {
        let core = try player()
        core.playLive(slot: 0, status: 0x92, 36, 100, noteOwner: 13, source: 2)
        core.applyLiveNoteExpression(.pitchBend(0xA000_0000), slot: 0, pitch: 36, owner: 11)
        _ = render(core, 256)
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, 256)
        core.applyLiveNoteExpression(.pitchBend(0xA000_0000), slot: 0, pitch: 36, owner: 13)
        _ = render(core, 256)
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, 768)
        core.applyLiveNoteExpression(.reset, slot: 0, pitch: 36, owner: 13)
        _ = render(core, 256)
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, 1_024)
        core.playLive(slot: 0, status: 0x92, 36, 100, noteOwner: 15, source: 2)
        core.applyLiveNoteExpression(.pitchBend(0xA000_0000), slot: 0, pitch: 36, owner: 13)
        _ = render(core, 256)
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, 256)
    }

    func testMasterAndMemberBendsSumAndResetIndependently() throws {
        let core = try player()
        core.playLive(slot: 0, status: 0xE0, 0, 96) // +1 semitone
        core.playLive(slot: 0, status: 0xE1, 0, 80) // +12 semitones
        core.playLive(slot: 0, status: 0x91, 36, 100)
        _ = render(core, 512)
        let at = try XCTUnwrap(core.videoPadPosition(slot: 0)).frame
        XCTAssertEqual(at, 1_084)
        core.playLive(slot: 0, status: 0xB0, 121, 0)
        _ = render(core, 512)
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, at + 1_024)
        core.playLive(slot: 0, status: 0xB1, 121, 0)
        _ = render(core, 512)
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, at + 1_536)
    }

    func testPortResetReachesBothSamplersInOrderAndLeavesOtherPortsIntact() throws {
        let core = try player(twoTracks: true)
        for slot in 0...1 {
            core.playLive(slot: slot, status: 0xE1, 0, 80, source: 2)
            core.playLive(slot: slot, status: 0xE1, 0, 80, source: 3)
        }
        // No held key on either track. Reconnect and strike before the next audio callback.
        core.resetVideoPadSource(source: 2)
        for slot in 0...1 { core.playLive(slot: slot, status: 0x91, 36, 100, source: 2) }
        _ = render(core, 256)
        for slot in 0...1 { XCTAssertEqual(core.videoPadPosition(slot: slot)?.frame, 256) }
        for slot in 0...1 { core.playLive(slot: slot, status: 0x91, 37, 100, source: 3) }
        _ = render(core, 256)
        for slot in 0...1 { XCTAssertEqual(core.videoPadPosition(slot: slot)?.frame, 48_512) }
    }

    func testRecordedDisconnectClearsOnlyItsPortAndIsInvisibleOnNormalClips() throws {
        func at(_ frame: Int64) -> LoopRecording.Moment { .init(sample: frame, played: frame) }
        let events: [LoopRecording.Event] = [
            .init(moment: at(0), status: 0xE1, data1: 0, data2: 80, source: 2),
            .init(moment: at(0), status: 0xE1, data1: 0, data2: 80, source: 3),
            .init(moment: at(0), status: 0xE0, data1: 0, data2: 96, source: 2),
            .init(moment: at(0), status: 0xB0, data1: 74, data2: 32, source: 3),
            .init(moment: at(0), status: 0x91, data1: 36, data2: 96, source: 2),
            .init(moment: at(2_400), status: 0, data1: 0, data2: 0, noteControl: .videoPadDisconnect, source: 2),
            .init(moment: at(4_800), status: 0x91, data1: 37, data2: 96, source: 2),
            .init(moment: at(4_800), status: 0x91, data1: 38, data2: 96, source: 3)
        ]
        func pass(_ pads: Bool) throws -> LoopRecording.MIDIPass {
            try XCTUnwrap(LoopRecording.midiPasses(events, from: at(0), to: at(12_000), wraps: [],
                loop: nil, latency: 0, time: TimeConversion(bpm: 120, sampleRate: 48_000),
                meter: Project(tempo: 120).meterMap, videoPads: pads).first)
        }
        let take = try pass(true)
        XCTAssertEqual(take.notes.first?.pitchBends,
                       [Note.PitchBend(offset: 0, value: 0xA000_0000), Note.PitchBend(offset: 96, value: 0x8000_0000)])
        XCTAssertNil(take.notes.first(where: { $0.pitch == 37 })?.pitchBends)
        XCTAssertEqual(take.notes.last?.pitchBends, [Note.PitchBend(offset: 0, value: 0xA000_0000)])
        XCTAssertEqual(take.controls.map(\.value), [12_288, 32, 8_192])
        let old = try pass(false)
        XCTAssertNil(old.notes.first?.pitchBends)
        XCTAssertEqual(old.controls.map(\.value), [10_240, 10_240, 12_288, 32])
    }

    func testChannelModesWriteNeutralMasterWheelAndSlideAtTheResetTick() throws {
        func at(_ frame: Int64) -> LoopRecording.Moment { .init(sample: frame, played: frame) }
        for mode: UInt8 in [120, 121, 123] {
            let events: [LoopRecording.Event] = [
                .init(moment: at(0), status: 0xE0, data1: 0, data2: 96),
                .init(moment: at(0), status: 0xB0, data1: 74, data2: 18),
                .init(moment: at(0), status: 0x91, data1: 36, data2: 96),
                .init(moment: at(1_200), status: 0xB1, data1: 121, data2: 0), // member only
                .init(moment: at(2_400), status: 0xB0, data1: mode, data2: 0),
                .init(moment: at(4_800), status: 0x91, data1: 37, data2: 96)
            ]
            let take = try XCTUnwrap(LoopRecording.midiPasses(events, from: at(0), to: at(12_000), wraps: [],
                loop: nil, latency: 0, time: TimeConversion(bpm: 120, sampleRate: 48_000),
                meter: Project(tempo: 120).meterMap, videoPads: true).first)
            XCTAssertEqual(take.controls.map(\.value), [12_288, 18, 8_192, 64])
            XCTAssertEqual(take.controls.suffix(2).map(\.kind), [.pitchBend, .controller(number: 74)])
            XCTAssertEqual(take.controls.suffix(2).map(\.start), [96, 96])
            XCTAssertEqual(take.notes.first?.length, mode == 121 ? 480 : 96)
            XCTAssertNil(take.notes.last?.pitchBends)
        }
    }

    func testMissingVideoLeavesConventionalSamplerUnchanged() throws {
        let ordinary = try player(video: false)
        let plain = try player(video: false)
        ordinary.playLive(slot: 0, status: 0xE1, 0, 80)
        ordinary.playLive(slot: 0, status: 0xB1, 74, 0)
        ordinary.playLive(slot: 0, status: 0xD1, 127, 0)
        for core in [plain, ordinary] { core.playLive(slot: 0, status: 0x91, 36, 100) }
        XCTAssertEqual(render(ordinary, 256), render(plain, 256))
        ordinary.resetVideoPadSource(source: 0)
        XCTAssertEqual(render(ordinary, 256), render(plain, 256))
        XCTAssertNil(ordinary.videoPadPosition(slot: 0))
    }

    func testLiveDuplicateFinalReleaseAndSequencedNoteHaveSeparateVoiceOwnership() throws {
        let note = Note(pitch: 36, start: 0, length: 1_920,
                        pitchBends: [.init(offset: 0, value: 0xA000_0000)])
        let core = try player(note: note)
        core.play()
        _ = render(core, 512)
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, 1_024)
        core.playLive(slot: 0, status: 0x91, 36, 64, source: 1)
        _ = render(core, 512)
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, 512)
        // The last physical holder can be on a different member and port.
        core.playLive(slot: 0, status: 0x82, 36, 0, source: 2)
        for _ in 0..<4 { _ = render(core, 4_096) }
        XCTAssertEqual(core.videoPadPosition(slot: 0)?.frame, 2 * (1_024 + 4 * 4_096))
    }

    func testTakeBendsStayWithTheMemberAndNeverBecomeGlobalOrAffectOrdinaryTakes() throws {
        func at(_ frame: Int64) -> LoopRecording.Moment { .init(sample: frame, played: frame) }
        let events: [LoopRecording.Event] = [
            .init(moment: at(0), status: 0xE1, data1: 0, data2: 80),
            .init(moment: at(0), status: 0x91, data1: 36, data2: 96),
            .init(moment: at(0), status: 0x91, data1: 37, data2: 96, source: 1),
            .init(moment: at(2_400), status: 0xB1, data1: 74, data2: 7),
            .init(moment: at(4_800), status: 0xE1, data1: 0, data2: 64),
            .init(moment: at(7_200), status: 0xB0, data1: 74, data2: 42)
        ]
        func pass(_ pads: Bool) throws -> LoopRecording.MIDIPass {
            try XCTUnwrap(LoopRecording.midiPasses(events, from: at(0), to: at(12_000), wraps: [],
                loop: nil, latency: 0, time: TimeConversion(bpm: 120, sampleRate: 48_000),
                meter: Project(tempo: 120).meterMap, videoPads: pads).first)
        }
        let take = try pass(true)
        XCTAssertEqual(take.notes.first?.pitchBends,
                       [Note.PitchBend(offset: 0, value: 0xA000_0000), Note.PitchBend(offset: 192, value: 0x8000_0000)])
        XCTAssertNil(take.notes.last?.pitchBends)
        XCTAssertEqual(take.controls.map(\.value), [42])
        let old = try pass(false)
        XCTAssertNil(old.notes.first?.pitchBends)
        XCTAssertEqual(old.controls.map(\.value), [10_240, 7, 8_192, 42])
    }
}
