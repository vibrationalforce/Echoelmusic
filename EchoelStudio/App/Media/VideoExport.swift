import AVFoundation
import CoreGraphics
import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation

/// Writing the song as a video (wave W7, C6): the cut list `VideoPlan` lays over the rendered mix,
/// in one of the frames social platforms take, encoded as H.264 or HEVC with AAC sound in an MP4.
/// Every file it reads stays as it is — the export writes one new file and nothing else — and
/// neither the picture nor the mix is cut to the other's length (`VideoExportPlan`).
enum VideoExport {
    /// What shows where no picture is: `Theme.Color.background` (black), as the CGColor a video
    /// composition takes. Computed, so no non-Sendable colour is stored.
    static var ground: CGColor { CGColor(red: 0, green: 0, blue: 0, alpha: 1) }

    struct Options: Hashable, Sendable {
        var shape: VideoExportPlan.Shape = .vertical
        var fit: VideoExportPlan.Fit = .fill
        var codec: VideoExportPlan.Codec = .h264
        /// Opt in per export. The ordinary share remains stereo AAC.
        var immersive = false
        var yawDegrees = 0.0
        var pitchDegrees = 0.0
        var rollDegrees = 0.0
        /// What the mix is brought to on the way (CUT): −14 LUFS, where social platforms play, as the
        /// video export always did; Off writes the mix as it plays.
        var loudness = ExportLoudness.minus14
        /// A short export of these bars; nil exports the whole song.
        var range: ClosedRange<Tick>?
        /// The Field over the picture (W15); Off writes the picture as it is.
        var fieldLayer = FieldLayer()
        /// Local portrait exports. Beat Reels use lettering instead of the score overlay.
        var layerReel: LayerReelPlan.Picture?
        var headphoneSpatial = false
        var reelLook: FieldLookPreset?
        var reelText: ReelTextTrack?

        static func reel(_ clip: MusicClipPlan.Clip, picture: LayerReelPlan.Picture,
                         headphones: Bool, framing: VideoExportPlan.Fit, look: FieldLookPreset?) -> Self {
            var options = Self()
            options.range = clip.range
            options.fit = framing
            options.layerReel = picture
            options.reelLook = look
            options.headphoneSpatial = headphones
            options.loudness = .off
            options.fieldLayer = FieldLayer(blend: .screen, opacity: picture == .field ? 0.42 : 0.24)
            return options
        }
        var stage = AvatarStage()
    }

    /// What the Field Layer draws from (W15): the GPU pass, made on the main thread before the
    /// export starts, and the song and mix the Field of every frame is computed from.
    struct FieldOverPicture: Sendable {
        let pass: FieldLayerPass
        let project: Project
        /// Where the export starts in the song.
        let fromSeconds: Double
        /// The loudest sample of the mix in each frame of the film (`FieldExport.Peaks`).
        let peaks: [Float]
        /// The looks the Field window shows on this device, read when the export started.
        let look: FieldLookChoice
        /// Each frame's partials of the mix (`FieldExport.Peaks`), for a look that listens; empty
        /// for none.
        let partials: [SpectralPeaks]

        func film(options: Options, seconds: Double) -> FieldLayerFilm {
            let count = Int((seconds * Double(FieldExport.framesPerSecond)).rounded(.up)) + 1
            let samples = FieldExport.frames(of: project, fromSeconds: fromSeconds,
                                             count: count, levels: FieldExport.levels(peaks: peaks))
            let shown = FieldExport.film(samples, look: look, partials: partials)
            var avatar: AvatarFilm?
            if options.stage.enabled {
                let endTick = project.tempoMap.position(atSeconds: fromSeconds + seconds)
                let end = FieldFrame.at(tick: endTick, meter: project.meterMap, context: project.context,
                                        level: 0, pulse: nil, hrv: nil, coherence: nil, isPlaying: true)
                avatar = AvatarFilm(stage: options.stage, frames: samples, endBar: end.bars)
            }
            var ink: LayerReelInk?
            if options.layerReel != nil, options.reelText == nil, let range = options.range {
                ink = LayerReelInk(project: project, range: range, peaks: peaks)
            }
            let lettering = options.reelText.map { ReelLettering(track: $0) }
            return FieldLayerFilm(pass: pass, layer: options.fieldLayer, film: shown, ink: ink, lettering: lettering, avatar: avatar)
        }
    }

    enum ExportError: LocalizedError {
        case noPicture
        case needsStitchedPanorama
        case unreadableMix
        case cannotEncode
        case noFieldLayer
        case fieldLayerStopped
        /// The footage could not be read through once to check it for flashing (2026-11-19).
        case unreadablePicture
        case incompletePicture
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .needsStitchedPanorama: "360° export needs stitched 2:1 equirectangular footage in every video region."
            case .noPicture: "There is no video in that stretch of the song. Choose bars that hold a video region."
            case .unreadableMix: "The mix could not be read back for the video. Export again."
            case .cannotEncode: "This device cannot encode the video in that format. Choose H.264."
            case .noFieldLayer: "This device cannot draw the Field layer. Export with Field Layer set to Off."
            case .fieldLayerStopped: "The Field could not be drawn into the video. Keep Echoelmusic open while it exports, and export again."
            case .unreadablePicture: "The video could not be checked for flashing before it was written. Keep Echoelmusic open while it exports, and export again."
            case .incompletePicture: "A video file no longer covers its selected clip. Restore the original or shorten the clip before exporting."
            case .failed(let reason): "The video could not be written (\(reason)). Check the free space and export again."
            }
        }
    }

    // MARK: - The mix

    /// The mix from `from` to `to` seconds as a new WAV in `folder`, brought to `loudness` (CUT) —
    /// at Off copied as it is — and the loudest sample of each frame of the film, read in the
    /// measuring pass before any gain: the level the Field Layer shows, as the meter read it while
    /// the song played. With `partials`, each frame's partials too, from the same pass
    /// (`FieldExport.Peaks`), for the looks that listen. Nil when the stretch holds none of the mix.
    static func preparedMix(_ source: URL, from: Double, to: Double, loudness: ExportLoudness, partials: Bool = false,
                            into folder: URL) throws
        -> (url: URL, loudness: MixLoudness.Report, peaks: [Float], partials: [SpectralPeaks])? {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: source)
        } catch {
            throw ExportError.unreadableMix
        }
        let rate = file.processingFormat.sampleRate
        guard rate > 0, from.isFinite, to.isFinite else { return nil }
        let first = AVAudioFramePosition(Swift.max(0, (from * rate).rounded()))
        let last = Swift.min(file.length, AVAudioFramePosition(Swift.max(0, (to * rate).rounded())))
        guard last > first else { return nil }
        var meter = LoudnessMeter(sampleRate: rate)
        var framePeaks = FieldExport.Peaks(sampleRate: rate, partials: partials)
        do {
            // A stretch from inside the song: the analyzer first hears the mix up to it.
            let before = Swift.max(0, first - AVAudioFramePosition(framePeaks.hearingBefore))
            if before < first {
                try MixLoudness.forEachBlock(of: file, from: before, to: first) { left, right, count in
                    framePeaks.hearBefore(left: left, right: right, count: count)
                }
            }
            try MixLoudness.forEachBlock(of: file, from: first, to: last) { left, right, count in
                meter.process(left: left, right: right, count: count)
                framePeaks.add(left: left, right: right, count: count)
            }
        } catch {
            try Task.checkCancellation()
            throw ExportError.unreadableMix
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        let writer = try WAVWriter(url: url, sampleRate: rate)
        let report: MixLoudness.Report
        do {
            report = try MixLoudness.write(file, from: first, to: last, measured: LoudnessNormalizer.Measurement(meter),
                                           loudness: loudness, into: writer)
            try writer.finish()
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        return (url, report, framePeaks.finished, framePeaks.finishedPartials)
    }

    // MARK: - The picture

    /// One stretch of the picture track: a part of a file placed in the frame, or black.
    private struct Shot {
        let range: CMTimeRange
        /// How the part is placed (its own orientation, then fill or fit) and the file's size;
        /// nil for black.
        let placing: (transform: CGAffineTransform, natural: CGSize)?
        /// The part's colour correction (COLOR); nil for black and for a part shown as it is.
        var grade: ColorGrade?
    }

    /// Lays `segments` (seconds of the export) from `files` into one picture track, the `mix` under
    /// it, and writes an MP4 to `url`. Each part is scaled into the frame by `options.fit`; gaps
    /// and the time past the last part are black. `duration` is how long the export runs at least.
    /// With `options.fieldLayer` showing, `field` draws the Field over every frame (W15) through
    /// `FieldLayerCompositor`; Off, the built-in compositor writes the picture as it always did —
    /// unless a part has a colour correction in `grades` (COLOR): then every frame is drawn by
    /// `ColorGradeCompositor`, the drawing the video window shows it with.
    static func write(segments: [VideoPlan.Segment], files: [MediaID: URL], grades: [RegionID: ColorGrade] = [:],
                      mix: URL?, duration: Double, options: Options, field: FieldOverPicture?,
                      immersiveFrames: Int? = nil, requireCompletePicture: Bool = false, to url: URL) async throws {
        if options.stage.enabled {
            guard options.stage.isValid, options.layerReel == nil, options.reelText == nil,
                  field != nil, mix != nil, requireCompletePicture,
                  duration.isFinite, duration > 0, duration <= MusicClipTiming.maximumSeconds,
                  !options.immersive, options.shape != .spherical, options.codec == .h264 else {
                throw ExportError.cannotEncode
            }
        }
        if options.immersive != (immersiveFrames != nil) { throw IAMFMovie.Failure.video }
        if immersiveFrames != nil {
            guard mix == nil, options.codec == .h264, options.shape != .spherical,
                  options.range == nil else { throw IAMFMovie.Failure.video }
        }
        try Task.checkCancellation()
        if let picture = options.layerReel {
            guard requireCompletePicture, options.shape == .vertical, options.codec == .h264,
                  options.loudness == .off, options.range != nil, !options.immersive,
                  duration > 0, duration <= MusicClipTiming.maximumSeconds, options.fieldLayer.isVisible,
                  let field, let mix else { throw ExportError.cannotEncode }
            if picture == .field {
                guard segments.isEmpty else { throw ExportError.cannotEncode }
                try await LayerReelWriter.write(film: field.film(options: options, seconds: duration),
                                                mix: mix, duration: duration, shape: options.shape, to: url)
                return
            }
        }
        let timescale: CMTimeScale = 48_000
        func moment(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: timescale) }
        let composition = AVMutableComposition()
        guard let picture = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ExportError.cannotEncode
        }
        let frame = CGSize(width: options.shape.width, height: options.shape.height)
        var shots: [Shot] = []
        var cursor = CMTime.zero
        func black(until end: CMTime) {
            guard CMTimeCompare(end, cursor) > 0 else { return }
            shots.append(Shot(range: CMTimeRange(start: cursor, end: end), placing: nil))
            cursor = end
        }
        let strictPicture = requireCompletePicture || immersiveFrames != nil
        for segment in segments {
            try Task.checkCancellation()
            guard let fileURL = files[segment.media] else {
                if options.shape == .spherical || strictPicture { throw ExportError.unreadablePicture }
                continue
            }
            let asset = AVURLAsset(url: fileURL, options: !strictPicture ? nil
                                    : [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let source = try? await asset.loadTracks(withMediaType: .video).first,
                  let loaded = try? await source.load(.naturalSize, .preferredTransform, .timeRange) else {
                if options.shape == .spherical || strictPicture { throw ExportError.unreadablePicture }
                continue
            }
            let (natural, transform, available) = loaded
            if options.shape == .spherical {
                let upright = CGRect(origin: .zero, size: natural).applying(transform).standardized
                guard upright.height > 0, abs(upright.width - 2 * upright.height) < 0.5 else {
                    throw ExportError.needsStitchedPanorama
                }
            }
            let requestedStart = moment(segment.fileSeconds)
            let requestedEnd = CMTimeAdd(requestedStart, moment(segment.duration))
            let sourceEnd = CMTimeRangeGetEnd(available)
            var from = requestedStart
            var placementTime = moment(segment.songSeconds)
            if strictPicture {
                // Compare on the edit clock. Use the exact native bounds for insertion so
                // a fractional source frame never extends the read past the actual track.
                func sample(_ time: CMTime) -> Int64? {
                    let scaled = CMTimeConvertScale(time, timescale: timescale, method: .roundHalfAwayFromZero)
                    return scaled.isNumeric && scaled.epoch == 0 ? scaled.value : nil
                }
                guard let first = sample(available.start), let last = sample(sourceEnd),
                      let startTick = sample(requestedStart), let endTick = sample(requestedEnd),
                      placementTime.isNumeric, CMTimeCompare(placementTime, .zero) >= 0,
                      VideoExportPlan.coversImmersiveCut(requestedStart: startTick, requestedEnd: endTick,
                                                        sourceStart: first, sourceEnd: last) else {
                    throw ExportError.incompletePicture
                }
                // If the track begins slightly late, leave the same gap on the song clock.
                from = CMTimeMaximum(requestedStart, available.start)
                placementTime = CMTimeAdd(placementTime, CMTimeSubtract(from, requestedStart))
            }
            let end = CMTimeMinimum(sourceEnd, requestedEnd)
            guard CMTimeCompare(end, from) > 0 else {
                if strictPicture { throw ExportError.unreadablePicture }
                continue
            }
            let length = CMTimeSubtract(end, from)
            let at = CMTimeMaximum(placementTime, cursor)
            do {
                try picture.insertTimeRange(CMTimeRange(start: from, duration: length), of: source, at: at)
            } catch {
                if strictPicture { throw ExportError.unreadablePicture }
                continue
            }
            black(until: at)
            shots.append(Shot(range: CMTimeRange(start: at, duration: length),
                              placing: (placement(natural: natural, transform: transform, in: frame, fit: options.fit), natural),
                              grade: grades[segment.region].flatMap { $0.held.isNeutral ? nil : $0.held }))
            cursor = CMTimeAdd(at, length)
        }
        guard !shots.isEmpty else { throw ExportError.noPicture }

        var total = CMTimeMaximum(cursor, moment(Swift.max(0, duration)))
        if let mix, let sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let asset = AVURLAsset(url: mix)
            guard let source = try? await asset.loadTracks(withMediaType: .audio).first,
                  let range = try? await source.load(.timeRange) else { throw ExportError.unreadableMix }
            do {
                try sound.insertTimeRange(range, of: source, at: .zero)
            } catch {
                throw ExportError.unreadableMix
            }
            total = CMTimeMaximum(total, range.duration)
        }
        // The picture runs as long as the export: black after its last part, never a cut sound.
        // A trailing empty edit is not a source of AVAssetReader frames. For the
        // silent IAMF picture, read only the validated edit and draw the planned
        // tail on the writer clock. A short source was already refused above.
        let footageEnd = cursor
        if immersiveFrames == nil, CMTimeCompare(total, cursor) > 0 {
            picture.insertEmptyTimeRange(CMTimeRange(start: cursor, end: total))
            black(until: total)
        }

        let layered = (options.fieldLayer.isVisible || options.stage.enabled) ? field : nil
        // The film's flash limit (2026-11-19): every frame of the footage measured small, in order,
        // before the film is written; a frame that flashes is drawn darker, as the video window
        // shows it. Footage that never flashes leaves the film as it was.
        try Task.checkCancellation()
        let measured = try flashGains(of: composition, end: (immersiveFrames == nil ? total : footageEnd).seconds, picture: picture, shots: shots, frame: frame,
                                      blended: layered != nil)
        let flash = measured.dims ? measured : nil

        let video = AVMutableVideoComposition()
        video.renderSize = frame
        video.frameDuration = CMTime(value: 1, timescale: CMTimeScale(FieldExport.framesPerSecond))
        var tailField: FieldLayerFilm?
        if let layered {
            // Every frame's Field, computed before the first is drawn, from the song and the mix only.
            let film = layered.film(options: options, seconds: CMTimeGetSeconds(total))
            tailField = film
            video.customVideoCompositorClass = FieldLayerCompositor.self
            video.instructions = shots.map { shot in
                let placed = shot.placing.flatMap {
                    FieldLayerPlacement(placing: $0.transform, sourceWidth: Double($0.natural.width),
                                        sourceHeight: Double($0.natural.height))
                }
                return FieldLayerInstruction(timeRange: shot.range, track: placed == nil ? nil : picture.trackID,
                                             placement: placed, film: film, grade: placed == nil ? nil : shot.grade,
                                             flash: flash)
            }
        } else if flash != nil || shots.contains(where: { $0.grade != nil }) {
            video.customVideoCompositorClass = ColorGradeCompositor.self
            video.instructions = shots.map { shot in
                ColorGradeInstruction(timeRange: shot.range, track: shot.placing == nil ? nil : picture.trackID,
                                      placing: shot.placing?.transform ?? .identity,
                                      grade: ColorGradeSource(shot.grade ?? .neutral), flash: flash)
            }
        } else {
            video.instructions = shots.map { shot in
                let instruction = AVMutableVideoCompositionInstruction()
                instruction.timeRange = shot.range
                instruction.backgroundColor = VideoExport.ground
                if let placing = shot.placing {
                    let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: picture)
                    layer.setTransform(placing.transform, at: shot.range.start)
                    instruction.layerInstructions = [layer]
                }
                return instruction
            }
        }

        if let immersiveFrames {
            try await ImmersivePicture.prepare(composition: composition, videoComposition: video,
                                                footageEnd: footageEnd, tailField: tailField, flash: flash,
                                                frameCount: immersiveFrames, width: options.shape.width,
                                                height: options.shape.height, to: url)
            return
        }

        let preset = options.codec == .hevc ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPresetHighestQuality
        guard let session = AVAssetExportSession(asset: composition, presetName: preset) else { throw ExportError.cannotEncode }
        session.videoComposition = video
        session.shouldOptimizeForNetworkUse = options.shape != .spherical
        try Task.checkCancellation()
        try? FileManager.default.removeItem(at: url)
        do {
            try await session.export(to: url, as: .mp4)
            try Task.checkCancellation()
            if options.shape == .spherical { try SphericalVideoMetadata.markNewExport(at: url) }
        } catch {
            try? FileManager.default.removeItem(at: url)
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            // A frame the GPU could not draw stops the whole export: most often the app was left
            // while it ran, and iOS allows no GPU work in the background.
            if layered != nil, (error as? AVError)?.code == .videoCompositorFailed { throw ExportError.fieldLayerStopped }
            throw ExportError.failed(error.localizedDescription)
        }
    }

    /// Reads the film's footage once, each frame drawn as the export draws it (placed, graded) but
    /// at `VideoFlashCells.pixelsPerSide` a side, and counts it with the flash limit. Every frame
    /// adds one gain. A timestamp gap holds the previous frame. An unreadable sample stops export.
    private static func flashGains(of composition: AVComposition, end: Double, picture: AVCompositionTrack, shots: [Shot],
                                   frame: CGSize, blended: Bool) throws -> ExportFlashGains {
        var gains = ExportFlashGains(framesPerSecond: FieldExport.framesPerSecond, blended: blended)
        guard frame.width > 0, frame.height > 0 else { return gains }
        let side = CGFloat(VideoFlashCells.pixelsPerSide)
        let small = CGAffineTransform(scaleX: side / frame.width, y: side / frame.height)
        let measuring = AVMutableVideoComposition()
        measuring.renderSize = CGSize(width: side, height: side)
        measuring.frameDuration = CMTime(value: 1, timescale: CMTimeScale(FieldExport.framesPerSecond))
        measuring.customVideoCompositorClass = ColorGradeCompositor.self
        measuring.instructions = shots.map { shot in
            ColorGradeInstruction(timeRange: shot.range, track: shot.placing == nil ? nil : picture.trackID,
                                  placing: (shot.placing?.transform ?? .identity).concatenating(small),
                                  grade: ColorGradeSource(shot.grade ?? .neutral), downsamples: true)
        }
        guard let reader = try? AVAssetReader(asset: composition) else { throw ExportError.unreadablePicture }
        let output = AVAssetReaderVideoCompositionOutput(
            videoTracks: [picture], videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.videoComposition = measuring
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw ExportError.unreadablePicture }
        reader.add(output)
        guard reader.startReading() else { throw ExportError.unreadablePicture }
        var cells = VideoFlashCells()
        let rate = Double(FieldExport.framesPerSecond)
        defer { if reader.status == .reading { reader.cancelReading() } }
        guard end.isFinite, end > 0 else { throw ExportError.unreadablePicture }
        var reading = true
        while reading {
            try Task.checkCancellation()
            // Each frame's decoder leftovers go with it, as in every reader loop of the app.
            try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else {
                    reading = false
                    return
                }
                // The frame's place in the film is its own time, not the count of frames read: a
                // skipped frame is counted as the one before it, a repeated one only once.
                let seconds = CMSampleBufferGetOutputPresentationTimeStamp(sample).seconds
                guard seconds.isFinite, seconds >= 0, seconds <= end,
                      let index = Int(exactly: (seconds * rate).rounded()) else {
                    throw ExportError.unreadablePicture
                }
                guard index >= gains.gains.count else { return }
                while gains.gains.count < index {
                    try Task.checkCancellation()
                    gains.add(cells)
                }
                guard let buffer = CMSampleBufferGetImageBuffer(sample), measure(buffer, into: &cells) else {
                    throw ExportError.unreadablePicture
                }
                gains.add(cells)
            }
        }
        try Task.checkCancellation()
        guard reader.status == .completed, !gains.gains.isEmpty else {
            throw ExportError.unreadablePicture
        }
        return gains
    }

    /// A failed read must never masquerade as an unchanged frame.
    static func measure(_ buffer: CVPixelBuffer, into cells: inout VideoFlashCells) -> Bool {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytes = UnsafeRawBufferPointer(start: base, count: CVPixelBufferGetDataSize(buffer))
        return cells.measure(bgra: bytes, width: CVPixelBufferGetWidth(buffer), height: height, bytesPerRow: rowBytes)
    }

    /// The transform that turns a source picture upright and places it in `frame` — the export's,
    /// and the video window's when it draws the Field layer itself (W15), so both place alike.
    static func placement(natural: CGSize, transform: CGAffineTransform, in frame: CGSize,
                          fit: VideoExportPlan.Fit) -> CGAffineTransform {
        let upright = CGRect(origin: .zero, size: natural).applying(transform)
        guard let place = VideoExportPlan.placement(sourceWidth: abs(upright.width), sourceHeight: abs(upright.height),
                                                    targetWidth: frame.width, targetHeight: frame.height, fit: fit) else {
            return transform
        }
        return transform
            .concatenating(CGAffineTransform(translationX: -upright.minX, y: -upright.minY))
            .concatenating(CGAffineTransform(scaleX: place.scale, y: place.scale))
            .concatenating(CGAffineTransform(translationX: place.x, y: place.y))
    }
}
