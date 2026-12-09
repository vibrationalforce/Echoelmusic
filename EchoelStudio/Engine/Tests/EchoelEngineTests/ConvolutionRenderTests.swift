import EchoelCore
import EchoelDSP
@testable import EchoelEngine
import EchoelKernels
import Foundation
import XCTest

final class ConvolutionRenderTests: XCTestCase {
    func testDenseStereoAgainstTimeDomainAtIrregularBlockSizesAndTail() throws {
        let rate = 48_000.0
        let left = (0..<853).map { Float(cos(Double($0) * 0.13)) * 0.013 }
        let right = (0..<853).map { Float(sin(Double($0) * 0.07)) * 0.022 }
        let filter = try XCTUnwrap(ImpulseConvolution(response: XCTUnwrap(SampleBuffer(left: left, right: right, sampleRate: rate)), outputRate: rate))
        let signal = (0..<1103).map { Float(cos(Double($0) * 0.021)) * 0.12 }
        let length = signal.count + left.count + ImpulseConvolution.latencyFrames + 32
        var l = signal + [Float](repeating: 0, count: length - signal.count)
        var r = l.map { -$0 }
        let steps = [1, 17, 256, 115, 513]
        var start = 0, step = 0
        while start < length {
            let count = min(steps[step % steps.count], length - start)
            l.withUnsafeMutableBufferPointer { a in
                r.withUnsafeMutableBufferPointer { b in
                    guard let left = a.baseAddress, let right = b.baseAddress else { return XCTFail("empty channel") }
                    filter.process(frames: count, left: left + start, right: right + start)
                }
            }
            start += count
            step += 1
        }
        var expectedL = [Double](repeating: 0, count: length), expectedR = expectedL
        for i in signal.indices {
            for j in left.indices {
                let n = ImpulseConvolution.latencyFrames + i + j
                expectedL[n] += Double(signal[i]) * Double(left[j])
                expectedR[n] -= Double(signal[i]) * Double(right[j])
            }
        }
        for i in 0..<length {
            XCTAssertEqual(Double(l[i]), expectedL[i], accuracy: 0.000001)
            XCTAssertEqual(Double(r[i]), expectedR[i], accuracy: 0.000001)
        }
    }

    func testMonoResponseAtAnotherRateKeepsTapTimeAndDCGain() throws {
        for rate in [24_000.0, 44_100.0, 96_000.0] {
            let sourceRate = 48_000.0
            var response = [Float](repeating: 0, count: 1024)
            response[500] = 0.75
            let buffer = try XCTUnwrap(SampleBuffer(samples: response, sampleRate: sourceRate))
            let kernel = try XCTUnwrap(ImpulseConvolution(response: buffer, outputRate: rate))
            var l = [Float](repeating: 0, count: 4096)
            l[0] = 1
            var r = l.map { -$0 }
            let count = l.count
            kernel.process(frames: count, left: &l, right: &r)
            let peak = try XCTUnwrap(l.indices.max { l[$0] < l[$1] })
            let expected = ImpulseConvolution.latencyFrames + Int((500 * rate / sourceRate).rounded())
            XCTAssertEqual(peak, expected)
            XCTAssertEqual(l.reduce(0, +), 0.75, accuracy: 1e-5)
            XCTAssertEqual(r, l.map { -$0 })
        }
    }

    func testProcessingOrderAndInvalidResponse() throws {
        let track = TrackID(), before = InsertID(), after = InsertID(), impulse = InsertID(), second = InsertID()
        let file = MediaFile(name: "Early reflections", path: "Media/ir.wav", frameCount: 1, sampleRate: 48_000)
        var project = Project(tempo: 120)
        try Command.addTrack(id: track, name: "Channel", kind: .audio, index: nil).apply(to: &project)
        try Command.addInsert(track: track, id: before, plugin: StandardEffect.compressor.component, index: nil).apply(to: &project)
        for command in ConvolutionInsert.commands(file: file, on: track, id: impulse) { try command.apply(to: &project) }
        try Command.addInsert(track: track, id: second, plugin: ConvolutionInsert.component, index: nil).apply(to: &project)
        try Command.setInsertState(track: track, second, ConvolutionInsert.state(for: file.id)).apply(to: &project)
        try Command.addInsert(track: track, id: after, plugin: StandardEffect.delay.component, index: nil).apply(to: &project)
        let buffer = try XCTUnwrap(SampleBuffer(samples: [1], sampleRate: 48_000))
        let start = try XCTUnwrap(OfflineConvolution(insert: Insert(id: before, plugin: StandardEffect.compressor.component),
                                                    response: buffer, sampleRate: 48_000))
        let end = try XCTUnwrap(OfflineConvolution(insert: Insert(id: after, plugin: StandardEffect.delay.component),
                                                  response: buffer, sampleRate: 48_000))
        let chain = OfflineConvolution.chains(in: project, samples: [file.id: buffer], rate: 48_000, hosted: [track: [start, end]])
        XCTAssertEqual(chain[track]?.compactMap(\.insert), [before, impulse, second, after])
        XCTAssertThrowsError(try Command.setInsertState(track: track, second, Data("no such response".utf8)).apply(to: &project))
        XCTAssertThrowsError(try Command.addMasterInsert(id: InsertID(), plugin: ConvolutionInsert.component, index: nil).apply(to: &project))
        XCTAssertEqual(OfflineRender.unavailableImpulseResponses(in: project, samples: [:]), [file.id])
        let replaced = try XCTUnwrap(SampleBuffer(samples: [1, 0.25], sampleRate: 48_000))
        XCTAssertEqual(OfflineRender.unavailableImpulseResponses(in: project, samples: [file.id: replaced]), [file.id])
        XCTAssertTrue(OfflineRender.unavailableImpulseResponses(in: project, samples: [file.id: buffer]).isEmpty)
        XCTAssertNil(ImpulseConvolution(response: buffer, outputRate: .nan))
        let long = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 0, count: 9_000), sampleRate: 8_000))
        XCTAssertNil(ImpulseConvolution(response: long, outputRate: 48_000))
    }

    @MainActor func testPortableSongRecallAndNativeMixBakeBypassAndUndo() async throws {
        let track = TrackID(), region = RegionID(), insert = InsertID()
        let source = MediaFile(name: "Click", path: "Media/click.wav", frameCount: 1024, sampleRate: 48_000)
        let ir = MediaFile(name: "Room", path: "Media/room.wav", frameCount: 2024, sampleRate: 48_000)
        var seed = Project(tempo: 120)
        try Command.addTrack(id: track, name: "Input", kind: .audio, index: nil).apply(to: &seed)
        try Command.addMedia(source).apply(to: &seed)
        try Command.placeAudio(track: track, id: region, media: source.id, start: 0).apply(to: &seed)
        let store = ProjectStore(project: seed)
        try store.perform(ConvolutionInsert.commands(file: ir, on: track, id: insert), title: "Import room")
        let saved = store.project
        store.undo()
        XCTAssertEqual(store.project, seed)
        store.redo()
        XCTAssertEqual(saved, store.project)
        XCTAssertTrue(saved.audibleMedia.contains(ir.id))
        let restored = try ProjectCodec.decode(ProjectCodec.encode(saved))
        XCTAssertEqual(restored, saved)
        var click = [Float](repeating: 0, count: 1024)
        click[201] = 0.5
        var left = [Float](repeating: 0, count: 2024), right = left
        left[0] = 0.4; left[1200] = -0.2
        right[25] = 0.7; right[2023] = 0.1
        let buffers = [source.id: try XCTUnwrap(SampleBuffer(samples: click, sampleRate: 48_000)),
                       ir.id: try XCTUnwrap(SampleBuffer(left: left, right: right, sampleRate: 48_000))]
        func render(_ project: Project) -> OfflineRender.Result {
            OfflineRender.render(project, sampleRate: 48_000, tailSeconds: 0, ringOutSeconds: 0.1, samples: buffers)
        }
        let dry = render(seed), wet = render(saved), reopened = render(restored)
        XCTAssertEqual(wet.left, reopened.left)
        XCTAssertEqual(wet.right, reopened.right)
        XCTAssertEqual(wet.frameCount, 201 + 2023 + 1)
        XCTAssertEqual(wet.left[201], dry.left[201] * 0.4, accuracy: 1e-6)
        XCTAssertEqual(wet.left[1401], dry.left[201] * -0.2, accuracy: 1e-6)
        XCTAssertEqual(wet.right[226], dry.right[201] * 0.7, accuracy: 1e-6)
        XCTAssertEqual(wet.right[2224], dry.right[201] * 0.1, accuracy: 1e-6)
        try store.perform(.setInsertBypass(track: track, insert, true))
        XCTAssertEqual(render(store.project).left, dry.left)
        XCTAssertFalse(store.project.audibleMedia.contains(ir.id))
        let baked = try XCTUnwrap(RegionBake.render(restored, track: track, region: region, sampleRate: 48_000,
                                                   samples: buffers, effects: []))
        XCTAssertEqual(baked.channelCount, 2)
        XCTAssertEqual(baked.left[201], 0.2, accuracy: 1e-6)
        XCTAssertEqual(baked.right?[2224] ?? 0, 0.05, accuracy: 1e-6)
        try store.perform(.removeMedia(ir.id))
        XCTAssertEqual(store.project.track(track)?.inserts.count, 0)
        XCTAssertNoThrow(try ProjectCodec.decode(ProjectCodec.encode(store.project)))
        store.undo()
        XCTAssertEqual(store.project.track(track)?.inserts.first?.id, insert)
    }
    @MainActor func testReplacingTheCabinetKeepsItsInsertAndUndoRestoresTheRenderedSound() async throws {
        let track = Track(name: "Guitar", kind: .audio)
        let click = MediaFile(name: "Pluck", path: "Media/pluck.wav", frameCount: 256, sampleRate: 48_000)
        let first = MediaFile(name: "Cab A", path: "Media/cab-a.wav", frameCount: 32, sampleRate: 48_000)
        let second = MediaFile(name: "Cab B", path: "Media/cab-b.wav", frameCount: 32, sampleRate: 48_000)
        let store = ProjectStore(project: Project(tracks: [track], media: [click]))
        try store.perform(.placeAudio(track: track.id, id: RegionID(), media: click.id, start: 0))
        try store.perform(ConvolutionInsert.commands(file: first, on: track.id), title: "Cab A")
        let original = store.project
        let insert = try XCTUnwrap(original.track(track.id)?.inserts.first)
        let replace = try XCTUnwrap(ConvolutionInsert.replacement(for: insert, on: track.id, with: second, in: original))
        try store.perform([.addMedia(second), replace], title: "Cab B")
        XCTAssertEqual(store.project.track(track.id)?.inserts.map(\.id), [insert.id])
        XCTAssertNil(ConvolutionInsert.replacement(for: insert, on: track.id, with: first, in: store.project))
        var source = [Float](repeating: 0, count: 256), a = [Float](repeating: 0, count: 32), b = a
        source[80] = 0.5
        a[0] = 0.8
        b[16] = -0.4
        let buffers = [click.id: try XCTUnwrap(SampleBuffer(samples: source, sampleRate: 48_000)),
                       first.id: try XCTUnwrap(SampleBuffer(samples: a, sampleRate: 48_000)),
                       second.id: try XCTUnwrap(SampleBuffer(samples: b, sampleRate: 48_000))]
        func output(_ project: Project) -> [Float] {
            OfflineRender.render(project, sampleRate: 48_000, tailSeconds: 0, ringOutSeconds: 0.1, samples: buffers).left
        }
        let newSound = output(try ProjectCodec.decode(ProjectCodec.encode(store.project)))
        let oldSound = output(original)
        XCTAssertEqual(oldSound[80], Float(0.4 / sqrt(2.0)), accuracy: 0.000001)
        XCTAssertEqual(newSound[80], 0, accuracy: 0.000001)
        XCTAssertEqual(newSound[96], -0.5 * oldSound[80], accuracy: 0.000001)
        store.undo()
        XCTAssertEqual(store.project, original)
        XCTAssertEqual(output(store.project), oldSound)
        store.redo()
        XCTAssertEqual(output(store.project), newSound)
        try store.perform(.setInsertBypass(track: track.id, insert.id, true))
        let bypassed = try XCTUnwrap(store.project.track(track.id)?.inserts.first)
        let restore = try XCTUnwrap(ConvolutionInsert.replacement(for: bypassed, on: track.id, with: first, in: store.project))
        try store.perform(restore)
        XCTAssertEqual(store.project.track(track.id)?.inserts.first?.isBypassed, true)
    }

}
