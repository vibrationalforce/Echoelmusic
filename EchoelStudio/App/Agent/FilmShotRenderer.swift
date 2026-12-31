import AVFoundation
import CoreGraphics
import CoreVideo
import EchoelCore
import Foundation
import ImageIO
import Metal

/// Draws an ordered, silent, 24 fps animatic. A local imported or generated still takes precedence
/// over a voxel shot or procedural illustration. The caller adds narration, captions and music.
enum FilmShotRenderer {
    private static let width = 1280
    private static let height = 720
    private static let fps = Int32(FilmStoryboard.Shot.framesPerSecond)
    private static let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    enum RenderError: LocalizedError {
        case invalidBoard, invalidDestination, unreadableStill(Int), voxelUnavailable, encoder(String)

        var errorDescription: String? {
            switch self {
            case .invalidBoard: "An image refers to a shot outside this storyboard."
            case .invalidDestination: "Choose a local MP4 file."
            case .unreadableStill(let index): "Shot \(index + 1) needs a readable local image."
            case .voxelUnavailable: "The Field renderer is unavailable. Use a still or return to an illustrated shot."
            case .encoder(let reason): "The shot movie could not be written. \(reason)"
            }
        }
    }

    @MainActor
    static func render(_ shots: [FilmStoryboard.Shot], to outputURL: URL, stills: [Int: URL] = [:]) async throws {
        let screenID = StudioIdleTimer.beginPictureExport()
        defer { StudioIdleTimer.update(nil, for: screenID) }
        try await write(shots, to: outputURL, stills: stills)
    }

    private static func write(_ shots: [FilmStoryboard.Shot], to outputURL: URL, stills: [Int: URL]) async throws {
        try Task.checkCancellation()
        try FilmStoryboard(title: "Shots", continuity: "", shots: shots).validate()
        guard stills.keys.allSatisfy(shots.indices.contains) else { throw RenderError.invalidBoard }
        guard isLocal(outputURL), outputURL.pathExtension.lowercased() == "mp4", !outputURL.hasDirectoryPath else {
            throw RenderError.invalidDestination
        }
        if let still = stills.first(where: { !isLocal($0.value) || $0.value.standardizedFileURL == outputURL.standardizedFileURL }) {
            throw RenderError.unreadableStill(still.key)
        }
        guard let space = CGColorSpace(name: CGColorSpace.itur_709) else { throw RenderError.encoder("Rec. 709 is unavailable.") }
        let needsVoxels = shots.indices.contains { shots[$0].voxelMaterial != nil && stills[$0] == nil }
        let pass: FieldLayerPass?
        if needsVoxels {
            guard let made = await FieldLayerPass.make() else { throw RenderError.voxelUnavailable }
            pass = made
            try Task.checkCancellation()
        } else { pass = nil }
        var flash = needsVoxels ? MusicClipCheck.FinalPicture() : nil
        let fm = FileManager.default
        let staged = outputURL.deletingLastPathComponent().appendingPathComponent("echoel-shot-\(UUID().uuidString).mp4")
        defer { try? fm.removeItem(at: staged) }
        let writer = try AVAssetWriter(outputURL: staged, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 4_000_000,
                                              AVVideoExpectedSourceFrameRateKey: Int(fps),
                                              AVVideoAllowFrameReorderingKey: false,
                                              AVVideoMaxKeyFrameIntervalKey: Int(fps)]
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw RenderError.encoder("The H.264 encoder is unavailable.")
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferCGImageCompatibilityKey as String: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            kCVPixelBufferMetalCompatibilityKey as String: needsVoxels,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()
        ])
        guard writer.canAdd(input) else { throw RenderError.encoder("A video track could not be created.") }
        writer.add(input)
        guard writer.startWriting() else { throw failure(writer) }
        writer.startSession(atSourceTime: .zero)
        do {
            guard let pool = adaptor.pixelBufferPool else { throw RenderError.encoder("A frame pool is unavailable.") }
            let poolLimit = [kCVPixelBufferPoolAllocationThresholdKey as String: 8] as CFDictionary
            var index: Int64 = 0
            for (ordinal, shot) in shots.enumerated() {
                try Task.checkCancellation()
                let seed = shot.visualSeed
                let image: CGImage? = try autoreleasepool {
                    if let url = stills[ordinal] { return try loadStill(url, index: ordinal) }
                    if shot.voxelMaterial != nil { return nil }
                    return try illustration(for: shot.visual, seed: seed, space: space)
                }
                let frames = shot.durationSeconds * Int(fps)
                for frame in 0..<frames {
                    try Task.checkCancellation()
                    let deadline = ContinuousClock.now + .seconds(30)
                    var appended = false
                    while !appended {
                        try Task.checkCancellation()
                        guard writer.status == .writing else { throw failure(writer) }
                        if input.isReadyForMoreMediaData {
                            appended = try autoreleasepool {
                                var pixel: CVPixelBuffer?
                                let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil, pool, poolLimit, &pixel)
                                if status == kCVReturnWouldExceedAllocationThreshold { return false }
                                guard status == kCVReturnSuccess, let pixel else { throw RenderError.encoder("A frame could not be allocated.") }
                                tagPicture(pixel)
                                if let image {
                                    let progress = Double(frame) / Double(max(1, frames - 1))
                                    try draw(image, into: pixel, progress: progress, seed: seed, space: space)
                                } else {
                                    guard let pass, let look = shot.voxelFrame(at: frame) else { throw RenderError.voxelUnavailable }
                                    try drawVoxel(look, with: pass, into: pixel)
                                }
                                try flash?.check(pixel, at: Double(index) / Double(fps))
                                guard adaptor.append(pixel, withPresentationTime: CMTime(value: index, timescale: fps)) else {
                                    throw failure(writer)
                                }
                                return true
                            }
                        }
                        if !appended {
                            guard ContinuousClock.now < deadline else { throw RenderError.encoder("The encoder stopped accepting frames.") }
                            try await Task.sleep(for: .milliseconds(5))
                        }
                    }
                    index += 1
                }
            }
            try flash?.checkRepeat(after: Double(index) / Double(fps))
            writer.endSession(atSourceTime: CMTime(value: index, timescale: fps))
            input.markAsFinished()
            await writer.finishWriting()
            try Task.checkCancellation()
            guard writer.status == .completed else { throw failure(writer) }
            if fm.fileExists(atPath: outputURL.path) {
                _ = try fm.replaceItemAt(outputURL, withItemAt: staged)
            } else {
                try fm.moveItem(at: staged, to: outputURL)
            }
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
    }

    private static func isLocal(_ url: URL) -> Bool {
        url.isFileURL && (url.host == nil || url.host == "" || url.host?.lowercased() == "localhost")
    }

    private static func failure(_ writer: AVAssetWriter) -> RenderError {
        .encoder(writer.error?.localizedDescription ?? "The video encoder stopped.")
    }

    private static func loadStill(_ url: URL, index: Int) throws -> CGImage {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, let bytes = info.fileSize, bytes > 0, bytes <= 128 * 1_024 * 1_024,
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let wide = props[kCGImagePropertyPixelWidth] as? NSNumber,
              let tall = props[kCGImagePropertyPixelHeight] as? NSNumber,
              (1...32_768).contains(wide.intValue), (1...32_768).contains(tall.intValue),
              Int64(wide.intValue) * Int64(tall.intValue) <= 250_000_000 else { throw RenderError.unreadableStill(index) }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 1920]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              image.width > 0, image.height > 0 else { throw RenderError.unreadableStill(index) }
        return image
    }

    private static func tagPicture(_ pixel: CVPixelBuffer) {
        CVBufferSetAttachment(pixel, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixel, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(pixel, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
    }

    /// The Field shader draws a whole frame from the saved scene. Wait for its texture before
    /// measuring the picture or handing the buffer to H.264. No live sensors or audio are read.
    private static func drawVoxel(_ look: FieldLookMotion.Shown, with pass: FieldLayerPass, into pixel: CVPixelBuffer) throws {
        guard let surface = pass.texture(pixel), let target = CVMetalTextureGetTexture(surface),
              let buffer = pass.queue.makeCommandBuffer(),
              pass.encode(field: FieldMotion.Shown(), look: look, plate: nil, over: nil, placement: nil,
                          layer: FieldLayer(blend: .normal, opacity: 1), into: target, on: buffer)
        else { throw RenderError.voxelUnavailable }
        buffer.commit()
        withExtendedLifetime(surface) { buffer.waitUntilCompleted() }
        pass.flush()
        guard buffer.status == .completed else { throw RenderError.voxelUnavailable }
    }

    /// Treat the still as a full-bleed camera plate. Smoothstep gives both ends zero velocity.
    private static func draw(_ image: CGImage, into pixel: CVPixelBuffer, progress: Double,
                             seed: UInt64, space: CGColorSpace) throws {
        guard CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess else { throw RenderError.encoder("A frame could not be locked.") }
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        guard let address = CVPixelBufferGetBaseAddress(pixel),
              let context = CGContext(data: address, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(pixel), space: space,
                                      bitmapInfo: bitmapInfo) else { throw RenderError.encoder("A drawing surface could not be created.") }
        let w = CGFloat(width), h = CGFloat(height)
        let t = CGFloat(progress * progress * (3 - 2 * progress))
        let phase = seed & 1 == 0 ? t : 1 - t
        let scale = max(w / CGFloat(image.width), h / CGFloat(image.height)) * (1.025 + 0.075 * phase)
        let iw = CGFloat(image.width) * scale, ih = CGFloat(image.height) * scale
        let panX = seed & 2 == 0 ? t : 1 - t
        let panY = seed & 4 == 0 ? t : 1 - t
        let rect = CGRect(x: -(iw - w) * (0.42 + 0.16 * panX), y: -(ih - h) * (0.43 + 0.14 * panY), width: iw, height: ih)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.interpolationQuality = .medium
        context.draw(image, in: rect)
    }

    private struct Ink {
        let r: CGFloat, g: CGFloat, b: CGFloat
        func color(_ alpha: CGFloat = 1) -> CGColor { CGColor(red: r, green: g, blue: b, alpha: alpha) }
        func mixed(with other: Ink, by t: CGFloat) -> Ink {
            Ink(r: r + (other.r-r)*t, g: g + (other.g-g)*t, b: b + (other.b-b)*t)
        }
    }

    private struct Generator {
        var seed: UInt64
        mutating func unit() -> CGFloat {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return CGFloat(seed >> 11) / 9_007_199_254_740_992
        }
    }

    private enum Scene: Equatable {
        case coast, city, forest, mountain, orbit, abstract
        init(_ visual: String) {
            let words = visual.lowercased()
            func has(_ keys: [String]) -> Bool { keys.contains { words.contains($0) } }
            if has(["ocean","coast","sea","shore","beach","water","meer","küste","strand","wasser","welle"]) { self = .coast }
            else if has(["city","urban","skyline","building","street","stadt","straße","gebäude","haus"]) { self = .city }
            else if has(["forest","tree","pine","wald","bäume","baum","tanne"]) { self = .forest }
            else if has(["mountain","ridge","peak","desert","dune","berg","gipfel","wüste","düne"]) { self = .mountain }
            else if has(["space","planet","orbit","star","cosmic","weltraum","stern","galax","kosmos"]) { self = .orbit }
            else { self = .abstract }
        }
    }

    /// Prepaints each vector plate once. Camera motion samples that image for the shot's frames.
    private static func illustration(for visual: String, seed: UInt64, space: CGColorSpace) throws -> CGImage {
        guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: space, bitmapInfo: bitmapInfo) else {
            throw RenderError.encoder("The illustration surface could not be created.")
        }
        var random = Generator(seed: seed)
        let scene = Scene(visual)
        let night = Ink(r: 0.055, g: 0.075, b: 0.14)
        let colors = [Ink(r: 0.85, g: 0.43, b: 0.33), Ink(r: 0.26, g: 0.62, b: 0.65),
                      Ink(r: 0.66, g: 0.46, b: 0.73), Ink(r: 0.88, g: 0.64, b: 0.31)]
        let accent = colors[Int(seed % UInt64(colors.count))]
        let light = accent.mixed(with: Ink(r: 0.99, g: 0.92, b: 0.75), by: 0.55)
        let dark = night.mixed(with: accent, by: 0.22)
        func gradient(_ from: Ink, _ to: Ink, low: CGFloat, high: CGFloat) {
            if let ramp = CGGradient(colorsSpace: space, colors: [from.color(), to.color()] as CFArray, locations: nil) {
                c.drawLinearGradient(ramp, start: CGPoint(x: 0, y: low), end: CGPoint(x: 0, y: high),
                                     options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
        }
        let sky = scene == .orbit ? dark : light
        gradient(sky, night, low: 160, high: 820)
        let sun = CGPoint(x: 330 + 620 * random.unit(), y: 390 + 150 * random.unit())
        let radius = 42 + 42 * random.unit()
        c.setFillColor(light.color(scene == .orbit ? 0.8 : 0.92))
        c.fillEllipse(in: CGRect(x: sun.x-radius, y: sun.y-radius, width: 2*radius, height: 2*radius))
        switch scene {
        case .city:
            for layer in 0..<3 {
                let tone = accent.mixed(with: night, by: 0.48 + 0.22 * CGFloat(layer))
                var x: CGFloat = -15
                while x < 1280 {
                    let w = 16 + 54 * random.unit()
                    let h = 70 + CGFloat(layer + 1) * 45 + 200 * random.unit()
                    c.setFillColor(tone.color())
                    c.fill(CGRect(x: x, y: 0, width: w, height: h))
                    if layer == 2 {
                        for column in stride(from: x+5, to: x+w-2, by: 11) {
                            for row in stride(from: 10 as CGFloat, to: h-8, by: 20) where random.unit() > 0.71 {
                                c.setFillColor(light.color(0.6)); c.fill(CGRect(x: column, y: row, width: 3, height: 5))
                            }
                        }
                    }
                    x += w + 1 + 5 * random.unit()
                }
            }
        case .mountain, .forest:
            for layer in 0..<4 {
                let fraction = CGFloat(layer) / 3
                let floor = 330 - 190 * fraction
                let phase = random.unit() * 6.2
                c.beginPath(); c.move(to: .zero)
                for x in stride(from: 0, through: 1280, by: 20) {
                    let px = CGFloat(x)
                    let ridge = floor + 65 * sin(px/215 + phase) + 35 * sin(px/98 + 2*phase) + 28 * random.unit()
                    c.addLine(to: CGPoint(x: px, y: ridge))
                }
                c.addLine(to: CGPoint(x: 1280, y: 0)); c.closePath()
                c.setFillColor(accent.mixed(with: night, by: 0.4 + 0.58*fraction).color()); c.fillPath()
            }
            if scene == .forest {
                c.setFillColor(night.color())
                for x in stride(from: -24, through: 1280, by: 14) {
                    let px = CGFloat(x), y = 35 + 48*random.unit(), h = 25 + 105*random.unit()
                    c.beginPath(); c.move(to: CGPoint(x: px-13, y: y)); c.addLine(to: CGPoint(x: px, y: y+h))
                    c.addLine(to: CGPoint(x: px+13, y: y)); c.closePath(); c.fillPath()
                    c.fill(CGRect(x: px-2, y: 0, width: 4, height: y))
                }
            }
        case .coast:
            c.saveGState(); c.clip(to: CGRect(x: 0, y: 0, width: 1280, height: 292))
            gradient(night, accent, low: 0, high: 310)
            for i in 0..<240 {
                let y = 8 + 280 * random.unit(), x = 1280 * random.unit()
                let length = (10 + random.unit() * 90) * (1 - 0.65*y/292)
                let burn = max(0, 1 - abs(x - sun.x) / (55 + (292-y)*0.72))
                c.setStrokeColor(light.color(0.10 + 0.50 * burn)); c.setLineWidth(i % 5 == 0 ? 2 : 1)
                c.move(to: CGPoint(x: x, y: y)); c.addLine(to: CGPoint(x: x+length, y: y+0.6)); c.strokePath()
            }
            c.restoreGState()
        case .orbit:
            for _ in 0..<210 {
                let x = random.unit()*1280, y = random.unit()*720, r = 0.7 + random.unit()*1.5
                c.setFillColor(light.color(0.2+0.65*random.unit()))
                c.fillEllipse(in: CGRect(x: x, y: y, width: r, height: r))
            }
            c.saveGState(); c.translateBy(x: sun.x, y: sun.y); c.rotate(by: -0.19)
            for k in 0..<5 {
                let w = radius*(2.5 + 0.16*CGFloat(k))
                c.setStrokeColor(light.color(0.45 - 0.07*CGFloat(k))); c.setLineWidth(2)
                c.strokeEllipse(in: CGRect(x: -w, y: -0.22*w, width: 2*w, height: 0.44*w))
            }
            c.restoreGState()
        case .abstract:
            let phase = 2 * CGFloat.pi * random.unit()
            for line in 0..<60 {
                let y = CGFloat(line)*7.4, bend = CGFloat(line)/59
                c.beginPath(); c.move(to: CGPoint(x: -20, y: y))
                for x in stride(from: -20, through: 1300, by: 8) {
                    let px = CGFloat(x)
                    let wave = (50 + 50*bend) * sin(px/260 + phase + bend*2.6)
                    let drift = 28 * cos(px/116 - bend*1.4)
                    c.addLine(to: CGPoint(x: px, y: y + wave + drift))
                }
                c.setStrokeColor(light.mixed(with: accent, by: bend).color(0.42 + 0.2*bend))
                c.setLineWidth(1.0 + 0.6*bend); c.strokePath()
            }
        }
        guard let image = c.makeImage() else { throw RenderError.encoder("The shot image was not available.") }
        return image
    }
}
