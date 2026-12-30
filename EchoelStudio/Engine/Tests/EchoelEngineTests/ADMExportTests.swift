import EchoelCore
import EchoelDSP
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import XCTest
@testable import EchoelEngine

/// Export ADM BWF: a BW64 file whose channels are the bed and one object per track, whose `chna`
/// and `axml` describe them, whose object positions are the pans, and whose bytes are the same
/// every time the same song is exported.
final class ADMExportTests: XCTestCase {
    private struct Song {
        var project: Project
        var keys: TrackID
        var lead: TrackID
        var loop: TrackID
        var room: TrackID
        var samples: [MediaID: SampleBuffer]
    }

    /// Two synth tracks, Keys panned left and Lead swept by pan automation; an audio track; a
    /// return fed by Keys.
    private func song() throws -> Song {
        var project = Project(tempo: 120)
        let keys = TrackID(), lead = TrackID(), loop = TrackID(), room = TrackID()
        let bar = MusicalTime.ticksPerBar(project.timeSignature)
        for (track, name, pitch) in [(keys, "Keys", 60), (lead, "Lead", 67)] {
            let clip = ClipID()
            try Command.addTrack(id: track, name: name, kind: .instrument, index: nil).apply(to: &project)
            try Command.createClip(track: track, id: clip, name: name, length: bar).apply(to: &project)
            try Command.addNotes(clip, [Note(pitch: pitch, start: 0, length: 960)]).apply(to: &project)
            try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &project)
        }
        try Command.setPan(.track(keys), pan: -0.5).apply(to: &project)
        try Command.setAutomation(.pan(lead), points: [AutomationPoint(tick: 0, value: 1),
                                                       AutomationPoint(tick: bar, value: -1)]).apply(to: &project)
        let file = MediaFile(name: "Loop", path: "Media/loop.wav", frameCount: 24_000, sampleRate: 48_000)
        try Command.addTrack(id: loop, name: "Loop", kind: .audio, index: nil).apply(to: &project)
        try Command.addMedia(file).apply(to: &project)
        try Command.placeAudio(track: loop, id: RegionID(), media: file.id, start: 0).apply(to: &project)
        try Command.setPan(.track(loop), pan: 0.25).apply(to: &project)
        try Command.addTrack(id: room, name: "Room", kind: .returnTrack, index: nil).apply(to: &project)
        try Command.setSend(track: keys, to: room, db: -6).apply(to: &project)
        let buffer = try XCTUnwrap(SampleBuffer(samples: Array(repeating: 0.25, count: 24_000), sampleRate: 48_000))
        return Song(project: project, keys: keys, lead: lead, loop: loop, room: room, samples: [file.id: buffer])
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ADMExportTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func export(_ s: Song, in folder: URL, named name: String = "song.wav") throws -> (ADMBWF.Layout, Data) {
        let url = folder.appendingPathComponent(name)
        let layout = try XCTUnwrap(ADMExport.export(s.project, title: "Song", samples: s.samples,
                                                    scratch: folder.appendingPathComponent("scratch"), to: url))
        return (layout, try Data(contentsOf: url))
    }

    func testEveryTrackOnTheMasterIsAnObjectAndTheReturnIsTheBed() throws {
        let s = try song()
        let plan = try XCTUnwrap(ADMExport.plan(for: s.project, samples: s.samples))
        XCTAssertEqual(plan.parts.map(\.track), [s.keys, s.lead, s.loop, s.room])
        XCTAssertEqual(plan.parts.map(\.role), [.object(0), .object(1), .object(2), .bed])
        XCTAssertEqual(plan.objectSong.track(s.keys)?.mixer.pan, 0, "an object's place is in the metadata")
        XCTAssertNil(plan.objectSong.automation(for: .pan(s.lead)))
        XCTAssertEqual(plan.song, s.project)
    }

    func testTheFileHasTheBedAndOneChannelPerObject() throws {
        let s = try song()
        let (layout, data) = try export(s, in: try folder())
        XCTAssertEqual(layout.channelCount, 5)
        let file = try XCTUnwrap(RIFFChunks(data))
        XCTAssertEqual(file.form, "RIFF")
        XCTAssertEqual(file.ids, ["JUNK", "fmt ", "chna", "axml", "data"])
        let format = try XCTUnwrap(file.chunk("fmt "))
        XCTAssertEqual(format.le16(0), 1, "integer PCM")
        XCTAssertEqual(format.le16(2), 5, "channels")
        XCTAssertEqual(format.le32(4), 48_000, "the song's rate")
        XCTAssertEqual(format.le16(14), 24, "bits")
        let chna = try XCTUnwrap(file.chunk("chna"))
        XCTAssertEqual(chna.le16(0), 5)
        XCTAssertEqual(chna.le16(2), 5)
        XCTAssertEqual(chna, ADMBWF.chna(layout))
        XCTAssertEqual(try XCTUnwrap(file.chunk("axml")), ADMBWF.axml(layout))
        let samples = try XCTUnwrap(file.chunk("data"))
        XCTAssertEqual(samples.count % (5 * 3), 0)
        XCTAssertEqual(samples.count / 15, Int(Double(layout.duration) / 100_000 * 48_000 + 0.5))
    }

    func testTheObjectPositionIsThePan() throws {
        let s = try song()
        let (layout, _) = try export(s, in: try folder())
        XCTAssertEqual(layout.objects.map(\.name), ["Keys", "Lead", "Loop"])
        XCTAssertEqual(layout.objects[0].blocks.count, 1)
        XCTAssertEqual(layout.objects[0].blocks[0].azimuth, ADMObject.track(index: 1, pan: -0.5, level: 1).azimuth)
        XCTAssertEqual(layout.objects[0].blocks[0].azimuth, 45)
        XCTAssertEqual(layout.objects[2].blocks.map(\.azimuth), [-22.5])
    }

    func testAutomatedPanWritesBlocks() throws {
        let s = try song()
        let (layout, _) = try export(s, in: try folder())
        let blocks = layout.objects[1].blocks
        XCTAssertGreaterThan(blocks.count, 2)
        XCTAssertEqual(blocks.first?.azimuth, -90, "pan +1 is hard right")
        XCTAssertEqual(blocks.last?.azimuth, 90)
        XCTAssertEqual(blocks.reduce(0) { $0 + $1.duration }, layout.duration)
        XCTAssertTrue(ADMBWF.xml(layout).contains("AB_00031002_00000003"), "the moving object's third block")
    }

    func testTheObjectChannelIsTheTrackAtItsOwnLevel() throws {
        // A mono audio track: its object carries the file's samples at full level, whatever the pan.
        let s = try song()
        let (layout, data) = try export(s, in: try folder())
        let samples = try XCTUnwrap(try XCTUnwrap(RIFFChunks(data)).chunk("data"))
        let channel = layout.channel(ofObject: 2) - 1
        let frame = 10_000
        let value = samples.le24((frame * 5 + channel) * 3)
        XCTAssertEqual(Double(value) / 8_388_607, 0.25, accuracy: 0.002)
    }

    /// The song clock moves an export (`lfo.1`), but an object's place is metadata only: a route on
    /// its pan does not reach the object's samples, which stay at the track's own level.
    func testARouteOnAnObjectsPanLeavesItsSamplesAlone() throws {
        var s = try song()
        try Command.setModRoute(ModulationRoute(source: .lfo1, target: .pan(s.loop), depth: 1, polarity: .bipolar))
            .apply(to: &s.project)
        let plan = try XCTUnwrap(ADMExport.plan(for: s.project, samples: s.samples))
        XCTAssertFalse(plan.objectSong.modRoutes.contains { $0.target == .pan(s.loop) })
        let (layout, data) = try export(s, in: try folder())
        let samples = try XCTUnwrap(try XCTUnwrap(RIFFChunks(data)).chunk("data"))
        let channel = layout.channel(ofObject: 2) - 1
        let value = samples.le24((10_000 * 5 + channel) * 3)
        XCTAssertEqual(Double(value) / 8_388_607, 0.25, accuracy: 0.002, "a fifth of a bar in, the LFO would pan it right")
    }


    func testOptInKeepsAnAntiphaseStereoTrackAndPreservesLegacyMaps() throws {
        var s = try song()
        let media = try XCTUnwrap(s.samples.keys.first)
        let a = [Float](repeating: 0.25, count: 24_000)
        s.samples[media] = try XCTUnwrap(SampleBuffer(left: a, right: a.map { -$0 }, sampleRate: 48_000))
        try Command.setSpatialPosition(track: s.loop, position: .init(azimuth: 179, elevation: 22, distance: 0.6))
            .apply(to: &s.project)
        let place = try folder()
        let (old, monoBytes) = try export(s, in: place)
        let url = place.appendingPathComponent("paired.wav")
        let layout = try XCTUnwrap(ADMExport.export(s.project, title: "Song", samples: s.samples,
                                                     stereoObjectTracks: [s.loop],
                                                     scratch: place.appendingPathComponent("paired"), to: url))
        XCTAssertEqual(old.channelCount, 5)
        XCTAssertEqual(layout.channelCount, 6)
        XCTAssertEqual(layout.objects.map(\.name), ["Keys", "Lead", "Loop L", "Loop R"])
        XCTAssertTrue(layout.hasBed)
        XCTAssertEqual(layout.objects[2].blocks.first?.azimuth, 180)
        XCTAssertEqual(layout.objects[3].blocks.first?.azimuth, 178)
        XCTAssertEqual(layout.objects[2].blocks.first?.elevation, 22)
        XCTAssertEqual(layout.objects[3].blocks.first?.distance, 0.6)
        XCTAssertEqual(layout.objects[2].number, old.objects[2].number)
        XCTAssertEqual(layout.objects[0], old.objects[0])
        XCTAssertEqual(layout.objects[1], old.objects[1])

        // Independently decode signed PCM, track-index rows and XML references, without
        // regenerating the output through the writer under test.
        let mono = try XCTUnwrap(RIFFChunks(monoBytes))
        let file = try XCTUnwrap(RIFFChunks(Data(contentsOf: url)))
        func data(_ f: RIFFChunks, _ id: String) throws -> Data { try XCTUnwrap(f.chunk(id)) }
        let monoPCM = [UInt8](try data(mono, "data"))
        let stereoPCM = [UInt8](try data(file, "data"))
        XCTAssertEqual(try data(file, "fmt ").le16(2), 6)
        XCTAssertEqual(monoPCM.count / 15, stereoPCM.count / 18)
        func sample(_ bytes: [UInt8], width: Int, at: Int, channel: Int) -> Int32 {
            let i = (at * width + channel) * 3
            let raw = Int32(bytes[i]) | Int32(bytes[i + 1]) << 8 | Int32(bytes[i + 2]) << 16
            return raw & 0x80_0000 != 0 ? raw - 0x100_0000 : raw
        }
        let frame = 10_000
        XCTAssertEqual(sample(monoPCM, width: 5, at: frame, channel: 4), 0)
        let splitL = sample(stereoPCM, width: 6, at: frame, channel: 4)
        let splitR = sample(stereoPCM, width: 6, at: frame, channel: 5)
        XCTAssertEqual(Double(splitL) / 8_388_607, Double(0.25) * 0.5.squareRoot(), accuracy: 0.002)
        XCTAssertEqual(splitL, -splitR)
        for i in [750, 2_500, 10_000, 20_000, 35_000] {
            for c in 0..<4 {
                XCTAssertEqual(sample(monoPCM, width: 5, at: i, channel: c),
                               sample(stereoPCM, width: 6, at: i, channel: c), "same bed or unselected object")
            }
        }
        let oldCHNA = try data(mono, "chna")
        let chna = try data(file, "chna")
        XCTAssertEqual(chna.le16(0), 6)
        XCTAssertEqual(chna.le16(2), 6)
        XCTAssertEqual(chna.count, 4 + 40 * 6)
        XCTAssertEqual(chna[4..<204], oldCHNA[4..<204], "original channel rows are byte-for-byte unchanged")
        XCTAssertEqual(chna.le16(204), 6)
        let uid = String(decoding: chna[206..<218], as: UTF8.self)
        XCTAssertEqual(uid, "ATU_00000006")
        let x = try references(in: data(file, "axml"))
        let base = try references(in: data(mono, "axml"))
        XCTAssertEqual(x["Loop L"]?.id, base["Loop"]?.id)
        XCTAssertEqual(x["Loop L"]?.uids, ["ATU_00000005"])
        XCTAssertEqual(x["Loop R"]?.uids, [uid])
        XCTAssertNotEqual(x["Loop L"]?.id, x["Loop R"]?.id)
        XCTAssertEqual(x["Keys"]?.id, base["Keys"]?.id)
        XCTAssertEqual(x["Lead"]?.uids, base["Lead"]?.uids)
        XCTAssertEqual(x["Bed"]?.uids, ["ATU_00000001", "ATU_00000002"])
    }

    func testStereoPlanKeepsOneScratchFilePerPartAndRefusesAnInvalidChoiceOrIncompleteScratch() throws {
        let s = try song()
        for excluded in [TrackID(), s.room] {
            XCTAssertThrowsError(try ADMExport.plan(for: s.project, samples: s.samples,
                                                      stereoObjectTracks: [excluded])) {
                XCTAssertEqual($0 as? ADMExport.ExportError, .invalidStereoObjectSelection)
            }
        }
        let plan = try XCTUnwrap(ADMExport.plan(for: s.project, samples: s.samples,
                                                 stereoObjectTracks: [s.keys, s.loop]))
        XCTAssertEqual(plan.parts.map(\.track), [s.keys, s.lead, s.loop, s.room])
        XCTAssertEqual(plan.parts.compactMap(\.rightObject), [3, 4])
        let layout = ADMExport.layout(plan, title: "Song", frameCount: 2, sampleRate: 48_000)
        XCTAssertEqual(layout.channelCount, 7)
        let place = try folder()
        let output = place.appendingPathComponent("no-partial.wav")
        let parts = try plan.parts.indices.map { index -> URL in
            let part = place.appendingPathComponent("\(index).f32")
            try Data(repeating: 0, count: index == 2 ? 8 : 16).write(to: part)
            return part
        }
        XCTAssertThrowsError(try ADMExport.assemble(plan, layout: layout, partFiles: parts,
                                                     frameCount: 2, to: output)) {
            XCTAssertEqual($0 as? ADMExport.ExportError, .incompleteStereoStem)
        }
        XCTAssertThrowsError(try IAMFExport.assemble(plan, title: "Song", partFiles: parts,
                                                      frameCount: 2, to: output))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testStereoSplitRetainsAutomatedCenterAndTiming() throws {
        let s = try song()
        let legacy = try XCTUnwrap(ADMExport.plan(for: s.project, samples: s.samples))
        let paired = try XCTUnwrap(ADMExport.plan(for: s.project, samples: s.samples,
                                                   stereoObjectTracks: [s.lead]))
        let base = ADMExport.layout(legacy, title: "Song", frameCount: 108_000, sampleRate: 48_000).objects[1].blocks
        let actual = ADMExport.layout(paired, title: "Song", frameCount: 108_000, sampleRate: 48_000).objects
        XCTAssertGreaterThan(base.count, 2)
        XCTAssertEqual(actual[1].blocks.count, base.count)
        XCTAssertEqual(actual[3].blocks.count, base.count)
        for i in base.indices {
            let left = actual[1].blocks[i], right = actual[3].blocks[i], point = base[i]
            XCTAssertEqual(left.start, point.start)
            XCTAssertEqual(right.duration, point.duration)
            XCTAssertEqual(left.jumps, point.jumps)
            XCTAssertEqual(right.jumps, point.jumps)
            XCTAssertEqual((left.azimuth + right.azimuth) / 2, point.azimuth, accuracy: 1e-5)
        }
    }

    private func references(in raw: Data) throws -> [String: ADMObjectReferences.Object] {
        let parser = XMLParser(data: raw)
        let reader = ADMObjectReferences()
        parser.delegate = reader
        XCTAssertTrue(parser.parse(), "the ADM XML is well-formed")
        return reader.objects
    }

    func testTheSameSongGivesTheSameBytes() throws {
        let s = try song()
        let place = try folder()
        let (_, first) = try export(s, in: place, named: "a.wav")
        let (_, second) = try export(s, in: place, named: "b.wav")
        XCTAssertEqual(first, second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: place.appendingPathComponent("scratch/part-0.f32").path),
                       "the scratch files are gone")
    }

    func testAFilePastTheRIFFLimitIsRF64() throws {
        let url = try folder().appendingPathComponent("big.wav")
        let writer = try BW64Writer(url: url, sampleRate: 48_000, channels: 3, chna: Data([1, 2, 3]), axml: Data("<a/>".utf8),
                                    riffLimit: 100)
        let block = [Float](repeating: 0.5, count: 3 * 64)
        try block.withUnsafeBufferPointer { try writer.append(interleaved: $0, frames: 64) }
        try writer.finish()
        let data = try Data(contentsOf: url)
        let file = try XCTUnwrap(RIFFChunks(data))
        XCTAssertEqual(file.form, "RF64")
        XCTAssertEqual(file.ids.first, "ds64")
        let ds64 = try XCTUnwrap(file.chunk("ds64"))
        XCTAssertEqual(ds64.le64(0), UInt64(data.count - 8), "RIFF size")
        XCTAssertEqual(ds64.le64(8), 64 * 3 * 3, "data size")
        XCTAssertEqual(ds64.le64(16), 64, "frames")
        XCTAssertEqual(file.chunk("chna"), Data([1, 2, 3]))
        XCTAssertEqual(file.chunk("data")?.count, 64 * 3 * 3)
    }

    func testAnEmptySongExportsNothing() throws {
        let place = try folder()
        XCTAssertNil(try ADMExport.export(Project(tempo: 120), title: "Empty", scratch: place, to: place.appendingPathComponent("x.wav")))
    }
}


private final class ADMObjectReferences: NSObject, XMLParserDelegate {
    struct Object {
        let id: String
        var uids: [String] = []
    }

    private(set) var objects: [String: Object] = [:]
    private var currentName: String?
    private var uidText: String?

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes values: [String: String]) {
        if name == "audioObject", let id = values["audioObjectID"], let title = values["audioObjectName"] {
            currentName = title
            objects[title] = Object(id: id)
        } else if name == "audioTrackUIDRef", currentName != nil {
            uidText = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if uidText != nil { uidText?.append(string) }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        if name == "audioTrackUIDRef", let currentName, let uidText {
            objects[currentName]?.uids.append(uidText.trimmingCharacters(in: .whitespacesAndNewlines))
            self.uidText = nil
        } else if name == "audioObject" {
            currentName = nil
        }
    }
}

/// The chunks of a RIFF, RF64 or BW64 file; a `data` chunk sized 0xFFFFFFFF takes its size from `ds64`.
struct RIFFChunks {
    let form: String
    private(set) var ids: [String] = []
    private var bodies: [String: Data] = [:]

    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 12 else { return nil }
        form = String(decoding: bytes[0..<4], as: UTF8.self)
        var offset = 12
        var dataSize64: UInt64?
        while offset + 8 <= bytes.count {
            let id = String(decoding: bytes[offset..<(offset + 4)], as: UTF8.self)
            var size = Int(Data(bytes[(offset + 4)..<(offset + 8)]).le32(0))
            if id == "data", size == Int(UInt32.max), let big = dataSize64 { size = Int(big) }
            let start = offset + 8
            guard start + size <= bytes.count else { return nil }
            let body = Data(bytes[start..<(start + size)])
            if id == "ds64" { dataSize64 = body.le64(8) }
            ids.append(id)
            bodies[id] = body
            offset = start + size + size % 2
        }
    }

    func chunk(_ id: String) -> Data? { bodies[id] }
}

extension Data {
    fileprivate func le16(_ at: Int) -> UInt16 {
        let b = [UInt8](self)
        return UInt16(b[at]) | UInt16(b[at + 1]) << 8
    }

    fileprivate func le32(_ at: Int) -> UInt32 {
        let b = [UInt8](self)
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[at + $1]) << UInt32(8 * $1) }
    }

    fileprivate func le64(_ at: Int) -> UInt64 {
        let b = [UInt8](self)
        return (0..<8).reduce(UInt64(0)) { $0 | UInt64(b[at + $1]) << UInt64(8 * $1) }
    }

    fileprivate func le24(_ at: Int) -> Int32 {
        let b = [UInt8](self)
        let raw = Int32(b[at]) | Int32(b[at + 1]) << 8 | Int32(b[at + 2]) << 16
        return raw & 0x80_0000 != 0 ? raw - 0x100_0000 : raw
    }
}
