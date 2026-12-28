import AVFoundation
import CoreVideo
import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation
import Metal
import SwiftUI

/// Test-only entry point compiled in a temporary copy of Studio. The shipping app, exporter,
/// compositors and GPU shaders keep their normal owners. No media or sensor permissions are used.
@main struct MediaAcceptanceApp: App {
    @State private var started = false

    var body: some SwiftUI.Scene {
        WindowGroup {
            Text("Media export acceptance").task {
                guard !started else { return }
                started = true
                await Self.run()
            }
        }
    }

    struct Receipt: Codable {
        var grades: [String: ColorGrade] = [:]
        var projectorHandover = false
        var streamStopVerified = false
        var midi2Original: OriginalMIDI2Acceptance.Receipt?
        var metal = false
        var alphaCodecs: [String] = []
        var alphaCodec: String?
        var errors: [String: String] = [:]
        var error: String?
    }

    @MainActor private static func run() async {
        guard let id = ProcessInfo.processInfo.environment["ECHOEL_MEDIA_RUN"], UUID(uuidString: id) != nil else { return }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
        var receipt = Receipt()
        do { try await FilmDirectorAcceptance.run(in: root) }
        catch { receipt.errors["FilmDirector"] = error.localizedDescription }
        do { try await DocumentExportAcceptance.recovery(in: root) }
        catch { receipt.errors["document-recovery"] = error.localizedDescription }
        do { try await DocumentExportAcceptance.immersive(in: root) }
        catch { receipt.errors["ST14-export"] = error.localizedDescription }
        do { try await DocumentExportAcceptance.stereoSnapshot(in: root) }
        catch { receipt.errors["stereo-movie-snapshot"] = error.localizedDescription }
        do { try await DocumentExportAcceptance.stems(in: root) }
        catch { receipt.errors["MU10-export"] = error.localizedDescription }
        do { try await NoteAndImpulseAcceptance.tunedClip(in: root) }
        catch { receipt.errors["MU01-MU07-MU10-MU12-tuned-clip"] = error.localizedDescription }
        do { try await NoteAndImpulseAcceptance.replaceImpulse(in: root) }
        catch { receipt.errors["MU24-replace-IR"] = error.localizedDescription }
        do { receipt.midi2Original = try await OriginalMIDI2Acceptance.run(in: root) }
        catch { receipt.errors["MU06-original"] = error.localizedDescription }
        do { try await StreamStopAcceptance.run(); receipt.streamStopVerified = true }
        catch { receipt.errors["AV10-stop"] = error.localizedDescription }
        do {
            guard checkReceiverHandover() else {
                throw NSError(domain: "MediaAcceptance.ReceiverHandover", code: 1)
            }
            receipt.projectorHandover = checkProjectorHandover()
            guard receipt.projectorHandover else {
                throw NSError(domain: "MediaAcceptance.ProjectorHandover", code: 1)
            }
            try await export(in: root, receipt: &receipt)
        } catch { receipt.error = error.localizedDescription }
        try? JSONEncoder().encode(receipt).write(to: root.appendingPathComponent("done.json"), options: .atomic)
    }

    /// Disposable simulator only. No socket, hardware or real body source is opened.
    @MainActor private static func checkReceiverHandover() -> Bool {
        let routes = ConnectionsController()
        guard routes.enabled.isEmpty, !routes.consent.sharesBody else { return false }
        let first = routes.receiverRevision
        let port = routes.target(.osc).port
        routes.setSharesBody(true, for: first)
        routes.setPort(port, for: .osc)
        guard routes.consent.sharesBody, routes.receiverRevision == first else { return false }
        routes.setPort(port == 8001 ? 8002 : 8001, for: .osc)
        routes.setPort(port, for: .osc)
        routes.setSharesBody(true, for: first)
        guard !routes.consent.sharesBody else { return false }
        routes.setSharesBody(true, for: routes.receiverRevision)
        guard routes.consent.sharesBody else { return false }
        routes.setStartChannel(routes.startChannel == 1 ? 2 : 1)
        guard !routes.consent.sharesBody else { return false }
        routes.setSharesBody(true, for: routes.receiverRevision)
        routes.setResolution(routes.resolution == .eightBit ? .sixteenBit : .eightBit)
        guard !routes.consent.sharesBody else { return false }
        let previous = routes.receiverRevision
        routes.setSharesBody(true, for: previous)
        routes.setSharesBody(false, for: previous)
        routes.setSharesBody(true, for: previous)
        return !routes.consent.sharesBody && routes.enabled.isEmpty
    }

    /// One external renderer during crossover; a delayed old disconnect must leave its successor visible.
    @MainActor private static func checkProjectorHandover() -> Bool {
        let stage = ExternalFieldStage.shared
        let a = UUID(), b = UUID(), c = UUID()
        let saved = stage.cornerPin
        var count = 0
        defer {
            for id in [a, b, c] { stage.disconnected(id) }
            stage.cornerPin = saved
        }
        let detached = stage.approvalID
        stage.connected(a, width: 1920, height: 1080) {}
        stage.setEnabled(true, for: detached)
        guard !stage.isShowing else { return false }
        let first = stage.approvalID
        stage.setEnabled(true, for: first)
        guard stage.isShowing else { return false }
        stage.connected(b, width: 1920, height: 1080) { count += 1 }
        stage.setEnabled(true, for: first)
        guard !stage.isShowing else { return false }
        let second = stage.approvalID
        stage.setEnabled(true, for: second)
        stage.disconnected(a)
        guard stage.activeOutput == b, stage.isShowing else { return false }
        var pin = saved
        pin.topLeft = .init(horizontal: saved.topLeft.horizontal == 0 ? 0.1 : 0)
        let previous = count
        stage.cornerPin = pin
        guard count == previous + 1 else { return false }
        stage.connected(c, width: 640, height: 480) {}
        guard !stage.isShowing else { return false }
        stage.setEnabled(true, for: stage.approvalID)
        guard stage.isShowing else { return false }
        stage.disconnected(c)
        guard stage.activeOutput == b, count == previous + 2, !stage.isShowing else { return false }
        // The output ID is B again. A delayed tap from B's first menu must fail.
        stage.setEnabled(true, for: second)
        guard !stage.isShowing else { return false }
        let returned = stage.approvalID
        stage.setEnabled(true, for: returned)
        guard stage.isShowing else { return false }
        stage.setEnabled(false, for: returned)
        stage.setEnabled(true, for: returned)
        guard !stage.isShowing else { return false }
        stage.setEnabled(true, for: stage.approvalID)
        guard stage.isShowing else { return false }
        stage.connected(b, width: 1920, height: 1080) {}
        guard !stage.isShowing else { return false }
        stage.disconnected(b)
        stage.setEnabled(true, for: stage.approvalID)
        return !stage.isConnected && !stage.isEnabled
    }

    @MainActor private static func export(in root: URL, receipt: inout Receipt) async throws {
        let length = 96_000
        let rate = 48_000.0
        let source = root.appendingPathComponent("source.mp4")
        let target = root.appendingPathComponent("target.mp4")
        let video = MediaFile(name: "Chart", path: "Media/chart.mp4", frameCount: length, sampleRate: rate, kind: .video)
        let audio = MediaFile(name: "Cues", path: "Media/cues.wav", frameCount: length, sampleRate: rate)
        let region = AudioRegion(media: video.id, start: 0, length: length)
        let picture = Track(name: "Picture", kind: .video, regions: [region])
        let sound = Track(name: "Cues", kind: .audio, regions: [.init(media: audio.id, start: 0, length: length)])
        let song = Project(name: "Apple codec reference", tempo: 120, tracks: [picture, sound], media: [video, audio])
        let store = ProjectStore(project: song)
        var left = [Float](repeating: 0, count: length), right = left
        for frame in [12, 36] {
            for i in 0..<480 {
                let t = Double(i) / 480
                let click = Float(0.7 * sin(t * 2 * .pi * 10) * sin(t * .pi))
                if frame == 12 { left[frame * 1_600 + i] = click }
                else { right[frame * 1_600 + i] = click }
            }
        }
        guard let sample = SampleBuffer(left: left, right: right, sampleRate: rate) else { throw CocoaError(.fileWriteUnknown) }
        let mix = OfflineRender.render(song, sampleRate: rate, samples: [audio.id: sample], frameCount: length)
        let wav = root.appendingPathComponent("song.wav")
        try WAVFile.data(left: mix.left, right: mix.right, sampleRate: rate).write(to: wav)
        guard let prepared = try VideoExport.preparedMix(wav, from: 0, to: 2, loudness: .off, into: root) else {
            throw VideoExport.ExportError.unreadableMix
        }
        let parts = VideoExportPlan.program(of: song, from: 0, to: 2)
        guard parts.count == 1 else { throw VideoExport.ExportError.noPicture }
        let pixels = await ColorFrames.pixels(of: source, fromSeconds: 0, seconds: 2)
        let reference = await ColorFrames.pixels(of: target, fromSeconds: 0, seconds: 2)
        guard !pixels.isEmpty, !reference.isEmpty else { throw VideoExport.ExportError.unreadablePicture }
        let enhanced = ColorGrade.autoEnhanced(pixels), matched = ColorGrade.matched(pixels, to: reference)
        guard !enhanced.isNeutral, !matched.isNeutral else { throw CocoaError(.fileReadCorruptFile) }

        @MainActor func movie(_ name: String, codec: VideoExportPlan.Codec = .h264, layer: VideoExport.FieldOverPicture? = nil) async throws {
            let current = store.project.track(picture.id)?.regions.first?.grade ?? .neutral
            var options = VideoExport.Options()
            options.shape = .square; options.fit = .fit; options.codec = codec; options.loudness = .off
            if layer != nil { options.fieldLayer = FieldLayer(blend: .screen, opacity: 0.35) }
            try await VideoExport.write(segments: parts, files: [video.id: source], grades: [region.id: current],
                                        mix: prepared.url, duration: 2, options: options, field: layer,
                                        to: root.appendingPathComponent(name + ".mp4"))
        }
        // A cancelled export cannot replace an existing file or report a codec failure.
        let cancelled = root.appendingPathComponent("cancelled.mp4")
        let prior = Data([1, 2, 3])
        try prior.write(to: cancelled)
        let stopped = await Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                try await VideoExport.write(segments: parts, files: [video.id: source], mix: nil,
                                            duration: 2, options: .init(), field: nil, to: cancelled)
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }.value
        guard stopped, try Data(contentsOf: cancelled) == prior else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.removeItem(at: cancelled)
        // The two-second source is readable but ends three frames before this cut does.
        // An immersive export must reject it before the black tail can hide the shortage.
        var immersive = VideoExport.Options()
        immersive.immersive = true
        immersive.loudness = .off
        let overrun = VideoPlan.Segment(region: region.id, media: video.id, fileSeconds: 0.5,
                                        songSeconds: 0, duration: 1.6)
        let truncated = root.appendingPathComponent("truncated-source.mp4")
        do {
            try await VideoExport.write(segments: [overrun], files: [video.id: source], mix: nil, duration: 2,
                                        options: immersive, field: nil, immersiveFrames: 60, to: truncated)
            throw NSError(domain: "MediaAcceptance.TruncatedVideo", code: 1)
        } catch VideoExport.ExportError.incompletePicture {
            guard !FileManager.default.fileExists(atPath: truncated.path) else {
                throw NSError(domain: "MediaAcceptance.TruncatedVideo", code: 2)
            }
        }
        var tiny: CVPixelBuffer?
        var cells = VideoFlashCells()
        guard CVPixelBufferCreate(nil, 2, 2, kCVPixelFormatType_32BGRA, nil, &tiny) == kCVReturnSuccess,
              let tiny, !VideoExport.measure(tiny, into: &cells) else { throw CocoaError(.fileReadCorruptFile) }
        try await movie("neutral")
        for (name, grade) in [("exposure", ColorGrade(exposure: 1)), ("auto", enhanced), ("matched", matched)] {
            try store.perform(.setRegionGrade(track: picture.id, region.id, grade: grade))
            do { try await movie(name) } catch { receipt.errors[name] = error.localizedDescription }
            receipt.grades[name] = grade
            store.undo()
        }
        guard store.project == song else { throw CocoaError(.fileReadCorruptFile) }
        try await movie("restored")

        var panorama = VideoExport.Options()
        panorama.shape = .spherical
        panorama.fit = .fit
        panorama.codec = .h264
        do {
            try await VideoExport.write(segments: parts, files: [video.id: root.appendingPathComponent("panorama.mp4")],
                                        mix: prepared.url, duration: 2, options: panorama, field: nil,
                                        to: root.appendingPathComponent("sphere.mp4"))
        } catch { receipt.errors["Q19-export"] = error.localizedDescription }
        do {
            try await VideoExport.write(segments: parts, files: [video.id: source], mix: nil, duration: 2,
                                        options: panorama, field: nil, to: root.appendingPathComponent("invalid-sphere.mp4"))
            receipt.errors["Q19-input"] = "The planar 3:2 source was accepted as a stitched panorama."
        } catch VideoExport.ExportError.needsStitchedPanorama {
            // The picture is an ordinary chart. Rejection is the required user-visible result.
        } catch { receipt.errors["Q19-input"] = error.localizedDescription }

        receipt.metal = MTLCreateSystemDefaultDevice() != nil
        guard receipt.metal else { return }
        do { try await DocumentExportAcceptance.layerReel(in: root) }
        catch { receipt.errors["LayerReel"] = error.localizedDescription }
        guard let pass = FieldLayerPass.make() else { throw VideoExport.ExportError.noFieldLayer }
        let look = FieldLookChoice(primary: .rings)
        let layer = VideoExport.FieldOverPicture(pass: pass, project: song, fromSeconds: 0, peaks: prepared.peaks,
                                                look: look, partials: prepared.partials)
        for codec in [VideoExportPlan.Codec.h264, .hevc] {
            let name = "field-" + codec.rawValue
            do { try await movie(name, codec: codec, layer: layer) }
            catch { receipt.errors[name] = error.localizedDescription }
        }

        let width = 320, height = 240
        let film = FieldExport.film(FieldExport.frames(of: song, fromSeconds: 0, count: 60,
                                                     levels: FieldExport.levels(peaks: prepared.peaks)), look: look)
        let codecs = FieldAlphaExport.codecs(width: width, height: height)
        receipt.alphaCodecs = codecs.map(\.title)
        guard !codecs.isEmpty else { return }
        var lastFailure: Error = FieldAlphaExport.ExportError.noEncoder
        for codec in codecs {
            do {
                try await FieldAlphaExport.write(film: film, pass: pass, codec: codec, width: width, height: height,
                                                 to: root.appendingPathComponent("field-alpha.mov"))
                receipt.alphaCodec = codec.title
                try referenceFrames(film, pass: pass, width: width, height: height, in: root)
                return
            } catch FieldAlphaExport.ExportError.stopped { throw FieldAlphaExport.ExportError.stopped }
            catch { lastFailure = error }
        }
        throw lastFailure
    }

    /// The opaque Field before alpha conversion, by the same GPU draw used by Studio. The host
    /// independently checks decoded straight alpha and the result of compositing over two colors.
    private static func referenceFrames(_ film: [FieldExport.Shown], pass: FieldLayerPass,
                                        width: Int, height: Int, in root: URL) throws {
        let renderer = FieldLayerFilm(pass: pass, layer: FieldLayer(blend: .add, opacity: 1), film: film)
        let attrs: [String: Any] = [kCVPixelBufferMetalCompatibilityKey as String: true,
                                   kCVPixelBufferIOSurfacePropertiesKey as String: [String: Int]()]
        var pixel: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pixel) == kCVReturnSuccess,
              let pixel else { throw FieldAlphaExport.ExportError.stopped }
        for frame in [2, 12, 24, 36, 58] {
            guard renderer.draw(nil, placement: nil, at: Double(frame) / 30, into: pixel),
                  CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess else { throw FieldAlphaExport.ExportError.stopped }
            defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
            guard let base = CVPixelBufferGetBaseAddress(pixel) else { throw FieldAlphaExport.ExportError.stopped }
            var data = Data(capacity: width * height * 4)
            for y in 0..<height {
                data.append(base.advanced(by: y * CVPixelBufferGetBytesPerRow(pixel)).assumingMemoryBound(to: UInt8.self),
                            count: width * 4)
            }
            try data.write(to: root.appendingPathComponent("opaque-\(frame).bgra"))
        }
    }
}
