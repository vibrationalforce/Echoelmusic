import XCTest
@testable import EchoelCore

final class InstrumentTests: XCTestCase {
    private func project() throws -> (Project, TrackID, TrackID) {
        var project = Project()
        let keys = TrackID(), audio = TrackID()
        try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.addTrack(id: audio, name: "Vox", kind: .audio, index: nil).apply(to: &project)
        return (project, keys, audio)
    }

    func testEveryParameterHasAUniqueKeyAndASaneDefault() {
        let keys = SynthParameter.all.map(\.key)
        XCTAssertEqual(Set(keys).count, keys.count)
        for p in SynthParameter.all {
            XCTAssertTrue(p.accepts(p.defaultValue), p.title)
            XCTAssertTrue(p.key.rawValue.hasPrefix("synth."))
            if p.taper == .exponential { XCTAssertGreaterThan(p.range.lowerBound, 0, p.title) }
            if p.unit == .choice { XCTAssertEqual(p.choices.count, Int(p.range.upperBound - p.range.lowerBound) + 1) }
        }
    }

    func testEveryPresetLoadsAndOnlyUsesKnownValidValues() throws {
        var (project, keys, _) = try project()
        XCTAssertEqual(Set(InstrumentPreset.all.map(\.name)).count, InstrumentPreset.all.count)
        for preset in InstrumentPreset.all {
            for (key, value) in preset.values {
                let parameter = try XCTUnwrap(SynthParameter.named(ParameterKey(rawValue: key)), key)
                XCTAssertTrue(parameter.accepts(value), "\(preset.name) \(key) = \(value)")
            }
            try Command.loadInstrumentPreset(keys, name: preset.name).apply(to: &project)
            XCTAssertEqual(project.track(keys)?.instrument.preset, preset.name)
        }
    }

    /// A preset is the synth's sound. Loading one replaced the whole dictionary, which dropped
    /// another device's values and the ones a later build wrote, though the format keeps them.
    func testAPresetReplacesTheSynthsValuesAndKeepsEveryOtherOne() throws {
        var (project, keys, _) = try project()
        let index = try XCTUnwrap(project.tracks.firstIndex { $0.id == keys })
        project.tracks[index].instrument.values = ["synth.cutoff": 3_000, "synth.future": 1,
                                                    "sampler.root": 48, "granular.grain": 2]
        try Command.loadInstrumentPreset(keys, name: "Pluck").apply(to: &project)
        let pluck = try XCTUnwrap(InstrumentPreset.named("Pluck"))
        let loaded = try XCTUnwrap(project.track(keys)?.instrument.values)
        let synth: [String: Double] = loaded.filter { $0.key.hasPrefix("synth.") }
        XCTAssertEqual(synth, pluck.values, "every synth value is the preset's, a later build's synth key goes too")
        XCTAssertEqual(loaded["sampler.root"], 48)
        XCTAssertEqual(loaded["granular.grain"], 2)

        try Command.loadInstrumentPreset(keys, name: InstrumentPreset.initial.name).apply(to: &project)
        let initial = try XCTUnwrap(project.track(keys)?.instrument.values)
        let expected: [String: Double] = ["sampler.root": 48, "granular.grain": 2]
        XCTAssertEqual(initial, expected, "Init stores no synth value and keeps the rest")
    }

    /// The preset's name says "edited" once a synth value moves from what the preset loaded, and
    /// no longer once it is back.
    func testAPresetReadsEditedOnceAValueMovesAndNotWhenItIsBack() throws {
        var (project, keys, _) = try project()
        let index = try XCTUnwrap(project.tracks.firstIndex { $0.id == keys })
        let cutoff = ParameterAddress(.track(keys), SynthParameter.cutoff.key)
        func set(_ value: Double) throws {
            try XCTUnwrap(Command.setParameter(cutoff, to: value)).apply(to: &project)
        }
        XCTAssertFalse(project.tracks[index].instrument.isEditedFromPreset, "a new track plays Init")
        try set(2_000)
        XCTAssertTrue(project.tracks[index].instrument.isEditedFromPreset)
        try set(SynthParameter.cutoff.defaultValue)
        XCTAssertFalse(project.tracks[index].instrument.isEditedFromPreset, "back at Init's own value")

        try Command.loadInstrumentPreset(keys, name: "Pluck").apply(to: &project)
        XCTAssertFalse(project.tracks[index].instrument.isEditedFromPreset)
        try set(400)
        XCTAssertFalse(project.tracks[index].instrument.isEditedFromPreset, "Pluck's own cutoff")
        try set(401)
        XCTAssertTrue(project.tracks[index].instrument.isEditedFromPreset)

        try Command.loadInstrumentPreset(keys, name: "Pluck").apply(to: &project)
        project.tracks[index].instrument.values["synth.future"] = 1
        XCTAssertFalse(project.tracks[index].instrument.isEditedFromPreset, "a later build's value sounds nothing here")
        project.tracks[index].instrument.preset = "Later"
        try set(401)
        XCTAssertFalse(project.tracks[index].instrument.isEditedFromPreset, "a preset this build does not know")
    }

    func testAParameterChangeIsStoredAndReadThroughItsAddress() throws {
        var (project, keys, _) = try project()
        let address = ParameterAddress(.track(keys), SynthParameter.cutoff.key)
        XCTAssertEqual(project.value(of: address), SynthParameter.cutoff.defaultValue)
        let command = try XCTUnwrap(Command.setParameter(address, to: 2_000))
        try command.apply(to: &project)
        XCTAssertEqual(project.value(of: address), 2_000)
        XCTAssertEqual(project.track(keys)?.instrument.value(.cutoff), 2_000)
    }

    func testInvalidChangesAreRefused() throws {
        var (project, keys, audio) = try project()
        let bad: [Command] = [
            .setInstrumentParameter(keys, key: "synth.cutoff", value: 5),
            .setInstrumentParameter(keys, key: "synth.cutoff", value: .nan),
            .setInstrumentParameter(keys, key: "synth.waveform", value: 1.5),
            .setInstrumentParameter(keys, key: "synth.nope", value: 1),
            .setInstrumentParameter(audio, key: "synth.cutoff", value: 1_000),
            .loadInstrumentPreset(keys, name: "Nope"),
            .loadInstrumentPreset(audio, name: "Pluck"),
            .setInstrumentDevice(audio, .drums),
            .setInstrumentDevice(TrackID(), .drums),
        ]
        let before = project
        for command in bad { XCTAssertThrowsError(try command.apply(to: &project), "\(command)") }
        XCTAssertEqual(project, before)
    }

    func testAudioTracksListNoSynthParameters() throws {
        let (project, _, audio) = try project()
        XCTAssertNil(project.value(of: ParameterAddress(.track(audio), SynthParameter.cutoff.key)))
        XCTAssertFalse(project.parameters.contains { $0.address.owner == .track(audio) && $0.address.key == SynthParameter.cutoff.key })
    }

    func testExponentialAndSteppedTapersRoundTrip() throws {
        let (project, keys, _) = try project()
        let cutoff = try XCTUnwrap(project.descriptor(for: ParameterAddress(.track(keys), SynthParameter.cutoff.key)))
        XCTAssertEqual(cutoff.value(forNormalized: 0), 20, accuracy: 1e-9)
        XCTAssertEqual(cutoff.value(forNormalized: 1), 18_000, accuracy: 1e-6)
        XCTAssertEqual(cutoff.normalized(cutoff.value(forNormalized: 0.37)), 0.37, accuracy: 1e-9)
        let wave = try XCTUnwrap(project.descriptor(for: ParameterAddress(.track(keys), SynthParameter.waveform.key)))
        XCTAssertEqual(wave.value(forNormalized: 0.4), 1)
        XCTAssertEqual(wave.choices, ["Sine", "Saw", "Square", "Triangle"])
    }

    func testASongWithoutInstrumentSettingsStillOpens() throws {
        let (project, keys, _) = try project()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: try ProjectCodec.encode(project)) as? [String: Any])
        var tracks = try XCTUnwrap(json["tracks"] as? [[String: Any]])
        for i in tracks.indices { tracks[i].removeValue(forKey: "instrument") }
        json["tracks"] = tracks
        let old = try ProjectCodec.decode(JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(old.track(keys)?.instrument, InstrumentSettings())
    }

    func testTheDeviceSwitchesAndAPresetKeepsIt() throws {
        var (project, keys, _) = try project()
        XCTAssertEqual(project.track(keys)?.instrument.device, .synth)
        try Command.setInstrumentParameter(keys, key: "synth.cutoff", value: 3_000).apply(to: &project)
        try Command.setInstrumentDevice(keys, .drums).apply(to: &project)
        XCTAssertEqual(project.track(keys)?.instrument.device, .drums)
        XCTAssertEqual(project.track(keys)?.instrument.value(.cutoff), 3_000, "switching keeps the synth sound")
        try Command.loadInstrumentPreset(keys, name: "Pluck").apply(to: &project)
        XCTAssertEqual(project.track(keys)?.instrument.device, .drums)
    }

    func testASongFromBeforeDevicesIsASynthTrack() throws {
        let json = #"{"preset":"Init","values":{"synth.cutoff":1200}}"#
        let settings = try JSONDecoder().decode(InstrumentSettings.self, from: Data(json.utf8))
        XCTAssertEqual(settings.device, .synth)
        XCTAssertEqual(settings.value(.cutoff), 1_200)
        let again = try JSONDecoder().decode(InstrumentSettings.self,
                                              from: JSONEncoder().encode(InstrumentSettings(device: .drums)))
        XCTAssertEqual(again.device, .drums)
    }

    func testAnInstrumentFromALaterBuildIsKeptAndCanBeReplaced() throws {
        var (project, keys, _) = try project()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: try ProjectCodec.encode(project)) as? [String: Any])
        var tracks = try XCTUnwrap(json["tracks"] as? [[String: Any]])
        var instrument = try XCTUnwrap(tracks[0]["instrument"] as? [String: Any])
        instrument["device"] = "granular"
        tracks[0]["instrument"] = instrument
        json["tracks"] = tracks
        project = try ProjectCodec.decode(JSONSerialization.data(withJSONObject: json))

        XCTAssertEqual(project.track(keys)?.instrument.device, .unrecognized, "the song opens")
        XCTAssertEqual(project.track(keys)?.instrument.unrecognizedDevice, "granular")
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: try ProjectCodec.encode(project)) as? [String: Any])
        let savedInstrument = try XCTUnwrap(((saved["tracks"] as? [[String: Any]])?[0])?["instrument"] as? [String: Any])
        XCTAssertEqual(savedInstrument["device"] as? String, "granular", "saving here does not lose it")

        XCTAssertThrowsError(try Command.setInstrumentDevice(keys, .unrecognized).apply(to: &project))
        try Command.setInstrumentDevice(keys, .sampler).apply(to: &project)
        XCTAssertEqual(project.track(keys)?.instrument.device, .sampler)
        XCTAssertNil(project.track(keys)?.instrument.unrecognizedDevice, "choosing an instrument replaces the unknown one")
    }
}

extension InstrumentTests {
    func testAcousticPadRoundTripAndOneUndoForBothAxes() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let track = TrackID()
            try store.perform(.addTrack(id: track, name: "Duo", kind: .instrument, index: nil))
            for (name, x, y) in [("Nylon String", 0.0, 0.0), ("Steel String", 0, 1),
                                 ("Marimba", 1, 0), ("Glockenspiel", 1, 1)] {
                try store.perform(.loadInstrumentPreset(track, name: name))
                let instrument = try XCTUnwrap(store.project.track(track)?.instrument)
                XCTAssertEqual(instrument.value(.engine), Double(SynthParameter.acousticEngineIndex))
                XCTAssertEqual(instrument.value(.morphX), x)
                XCTAssertEqual(instrument.value(.morphY), y)
                XCTAssertTrue(GenesisLandscape.sounds.contains { $0.title == name })
            }
            let before = store.project
            let x = ParameterAddress(.track(track), SynthParameter.morphX.key)
            let y = ParameterAddress(.track(track), SynthParameter.morphY.key)
            for value in [0.1, 0.25, 0.75] {
                try store.perform([try XCTUnwrap(Command.setParameter(x, to: value)),
                                   try XCTUnwrap(Command.setParameter(y, to: 1 - value))],
                                  title: "Acoustic Morph XY", coalescingKey: "pad")
            }
            store.endGesture()
            let opened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            XCTAssertEqual(opened.value(of: x), 0.75)
            XCTAssertEqual(opened.value(of: y), 0.25)
            store.undo()
            XCTAssertEqual(store.project, before)
            store.redo()
            XCTAssertEqual(store.project, opened)
        }
    }
}
