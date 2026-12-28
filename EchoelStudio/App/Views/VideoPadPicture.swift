import EchoelCore
import EchoelEngine
import QuartzCore
import SwiftUI
import UIKit

/// Only an explicit switch on the open performance page hands a movie to a projector.
/// The stage never receives the local bio pan, nor a view of the phone's controls.
@MainActor
final class VideoPadFeed {
    let store: ProjectStore
    let engine: AudioEngine
    let layers: [VideoPadFrames.Layer]
    let mix: VideoPadLayerMix?
    let generation: Int
    let opened = ContinuousClock.now
    var style = VideoPadLook.follow

    init(store: ProjectStore, engine: AudioEngine, layers: [VideoPadFrames.Layer], mix: VideoPadLayerMix?) {
        self.store = store
        self.engine = engine
        self.layers = layers
        self.mix = mix
        generation = store.documentGeneration
    }

    /// The bit mask also invalidates old pictures on mute and solo transitions.
    var audible: Int {
        guard generation == store.documentGeneration else { return 0 }
        let project = store.project
        let solo = project.tracks.contains { $0.mixer.isSoloed }
        var result = 0
        for (i, layer) in layers.enumerated() {
            guard let selected = project.track(layer.source.track),
                  selected.instrument.sample == layer.source.sample, selected.instrument.device == .sampler,
                  selected.instrument.slices != nil else { return 0 }
            let audible = mix == nil || selected.mixer.volumeDB > MixerStrip.volumeRange.lowerBound
            if audible && !selected.mixer.isMuted && (!solo || selected.mixer.isSoloed) { result |= 1 << i }
        }
        return result
    }

    var current: Bool { audible != 0 }
}

enum VideoPadLook: String, CaseIterable {
    case follow = "Follow"
    case freeze = "Freeze"
    case stutter = "Stutter"
    case scatter = "Particles"
}

struct VideoPadPicture: UIViewRepresentable {
    let feed: VideoPadFeed
    let external: Bool
    let lowFlicker: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    func makeUIView(context: Context) -> PadScreen { PadScreen(frame: .zero) }
    func updateUIView(_ view: PadScreen, context: Context) {
        view.connect(feed, external: external, lowFlicker: lowFlicker, reduced: reduced)
    }
    static func dismantleUIView(_ view: PadScreen, coordinator: ()) { view.stop() }
}

/// One display link samples the DSP's cursor. A key, recorded note, bend or reverse
/// therefore uses the same source frame. Changes are measured after all effects.
@MainActor
final class PadScreen: UIView {
    private struct Cursor: Sendable {
        let layer: Int
        let weight: Double
        var index: Int
        var frame: Int
        var pressure = 0.0
        var slide = 0.5
        var pan = 0.0
    }

    private var feed: VideoPadFeed?
    private var external = false
    private var low = false
    private var reduced = false
    private var history = HeardHistory<[Cursor]>(capacity: 96, forgetAfter: 0.15)
    private var timing = DisplayFlickerCompensation()
    private var presentation = VideoFramePresentation<CGImage>()
    private var link: CADisplayLink?
    private let imageLayer = CALayer()
    private let space = CGColorSpace(name: CGColorSpace.sRGB)
    private struct DrawKey: Equatable {
        let source: ObjectIdentifier
        let weight: Double
        let pan: Double
        let pressure: Double
        let particleFrame: Int?
    }
    private struct Image {
        let frame: CGImage
        let key: DrawKey
    }

    private struct Held {
        let index: Int
        let bucket: Int
        let image: CGImage
    }

    private var lastDraw: [DrawKey]?
    private var grid: CGContext?
    private var lastBreak: UInt64?
    private var lastAudible = 0
    private var frozen = [Held?](repeating: nil, count: VideoPadBlend.limit)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        imageLayer.contentsGravity = .resizeAspect
        layer.addSublayer(imageLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = bounds
        CATransaction.commit()
    }

    func connect(_ next: VideoPadFeed, external: Bool, lowFlicker: Bool, reduced: Bool) {
        if next !== feed || self.external != external || self.reduced != reduced { clear() }
        self.external = external
        self.reduced = reduced
        low = lowFlicker
        feed = next
        startIfNeeded()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { link?.invalidate(); link = nil; clear() }
        else { startIfNeeded() }
    }

    private func startIfNeeded() {
        guard window != nil, feed != nil, link == nil else { return }
        let timer = CADisplayLink(target: self, selector: #selector(drawFrame))
        timer.preferredFramesPerSecond = 60
        timer.add(to: .main, forMode: .common)
        link = timer
    }

    func stop() {
        link?.invalidate()
        link = nil
        feed = nil
        clear()
    }

    private func clear() {
        history = HeardHistory(capacity: 96, forgetAfter: 0.15)
        resetHeld()
        lastDraw = nil
        presentation.discardPicture()
        imageLayer.contents = nil
    }

    private func resetHeld() {
        for i in frozen.indices { frozen[i] = nil }
    }

    /// Capture the mix and all sampler positions together, then compensate once. Never
    /// enqueue a private weight or private crop in the external display's history.
    private func cursors(_ feed: VideoPadFeed, now: Double, audible: Int) -> [Cursor] {
        let engine = feed.engine
        if lastBreak != engine.outputBreaks || lastAudible != audible {
            clear()
            lastBreak = engine.outputBreaks
            lastAudible = audible
        }
        let weights: [Double]
        if let mix = feed.mix {
            weights = external ? mix.publicWeights : mix.weights
        } else {
            weights = [1]
        }
        let project = feed.store.project
        let live = engine.liveTrackID(in: project)
        // An audio-only corner still shows the first playing video. Evaluate
        // this from the destination's weights so local body pan stays private.
        let percussion = feed.mix?.bus.sources.enumerated().contains { index, source in
            source.movie == nil && weights.indices.contains(index) && weights[index] > 0
        } ?? false
        var fallback: Cursor?
        var points: [Cursor] = []
        for (i, layer) in feed.layers.enumerated() where audible & (1 << i) != 0 {
            let input = layer.source
            guard weights.indices.contains(input.index),
                  let source = engine.videoPadPosition(for: input.track) else { continue }
            let weight = weights[input.index]
            guard weight.isFinite, (0...1).contains(weight) else { continue }
            if weight == 0 && (!percussion || fallback != nil || !points.isEmpty) { continue }
            var point = Cursor(layer: i, weight: weight == 0 ? 1 : weight, index: source.index, frame: source.frame)
            if !reduced {
                if live == input.track, let gesture = engine.live.videoPadSignal(),
                   gesture.began >= feed.opened, gesture.index == point.index, gesture.held {
                    point.pressure = gesture.pressure
                    point.slide = gesture.slide
                }
                if !external {
                    point.pan = VideoPadControls.picturePan(track: input.track, project: project, engine: engine) ?? 0
                }
            }
            if weight == 0 { fallback = point } else { points.append(point) }
        }
        if points.isEmpty, let fallback { points.append(fallback) }
        history.record(points, at: now)
        return history.reading(at: now - engine.outputLatencySeconds) ?? []
    }

    private func materialize(_ points: [Cursor], in feed: VideoPadFeed) -> [Image] {
        let style = reduced ? VideoPadLook.follow : feed.style
        var pictures: [Image] = []
        for i in frozen.indices where !points.contains(where: { $0.layer == i }) { frozen[i] = nil }
        for point in points {
            let i = point.layer
            let layer = feed.layers[i]
            let rate = layer.source.rate
            let bucket = point.frame / max(1, Int(rate / 8))
            let hold = style == .freeze || (style == .stutter && bucket == frozen[i]?.bucket)
            if !hold || frozen[i]?.index != point.index { frozen[i] = nil }
            guard let frame = frozen[i]?.image ?? layer.proxy.image(at: Double(point.frame) / rate),
                  point.pan.isFinite, point.slide.isFinite, point.pressure.isFinite else { continue }
            frozen[i] = Held(index: point.index, bucket: bucket, image: frame)
            let x = min(1, max(-1, point.pan + 2 * point.slide - 1))
            let key = DrawKey(source: ObjectIdentifier(frame), weight: point.weight, pan: x,
                              pressure: point.pressure, particleFrame: style == .scatter ? point.frame : nil)
            pictures.append(Image(frame: frame, key: key))
        }
        return pictures
    }

    @objc private func drawFrame() {
        let now = CACurrentMediaTime()
        let audible = feed?.audible ?? 0
        guard let feed, audible != 0, feed.engine.isRunning else {
            if imageLayer.contents != nil || lastAudible != 0 { clear(); lastAudible = 0 }
            presentation.hold(blended: false, at: now)
            return
        }
        let motion = timing.advance(at: now, lowFlicker: low)
        let points = cursors(feed, now: now, audible: audible)
        let pictures = materialize(points, in: feed)
        if pictures.isEmpty && !points.isEmpty {
            lastDraw = nil
            presentation.discardPicture()
        }
        // Hold the last approved frame across rests instead of strobing to black.
        if !measure(pictures, mixed: feed.mix != nil, at: now) {
            presentation.hold(blended: false, at: now)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = presentation.picture
        imageLayer.opacity = Float(motion.opacity(approvedGain: presentation.gain))
        CATransaction.commit()
    }

    private func measure(_ pictures: [Image], mixed: Bool, at now: Double) -> Bool {
        guard let first = pictures.first, let space else { return false }
        let key = pictures.map(\.key)
        guard lastDraw != key else { return false }
        let width = mixed ? 320 : first.frame.width
        let height = mixed ? 180 : first.frame.height
        let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: width * 4, space: space, bitmapInfo: flags) else { return false }
        let w = Double(width), h = Double(height)
        let total = pictures.reduce(0.0) { $0 + $1.key.weight }
        guard total > 0 else { return false }
        if mixed {
            canvas.setFillColor(gray: 0, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: w, height: h))
            canvas.setBlendMode(.plusLighter)
        }
        // Fit portrait and landscape in a stable frame. Normalize only the visible
        // layers so one missing movie cannot dim or shift the surviving tracks.
        for picture in pictures {
            let image = picture.frame
            let x = picture.key.pan
            let crop = 0.15 * abs(x) + 0.32 * picture.key.pressure
            let scale = min(w / Double(image.width), h / Double(image.height))
            let iw = scale * Double(image.width), ih = scale * Double(image.height)
            let rect = CGRect(x: (w - iw) / 2 - iw * crop * (1 + x) / 2, y: (h - ih) / 2 - ih * crop / 2,
                              width: iw * (1 + crop), height: ih * (1 + crop))
            canvas.setAlpha(CGFloat(picture.key.weight / total))
            canvas.draw(image, in: rect)
        }
        if let frame = first.key.particleFrame, let scene = canvas.makeImage() {
            // Fragment one composite rather than spending 18 extra draws per layer.
            let phase = Double(frame) / 12_000
            let edge = min(w, h) / 9
            canvas.setBlendMode(.normal)
            canvas.setAlpha(0.65)
            for i in 0..<18 {
                let angle = Double(i) * 2.4 + phase
                let u = w * (0.46 + 0.36 * cos(angle))
                let v = h * (0.46 + 0.36 * sin(angle * 1.3))
                canvas.saveGState()
                canvas.clip(to: CGRect(x: u, y: v, width: edge, height: edge))
                canvas.draw(scene, in: CGRect(x: edge * cos(angle), y: edge * sin(angle), width: w, height: h))
                canvas.restoreGState()
            }
        }
        guard let final = canvas.makeImage() else { return false }
        // Measure the actual composited raster on the same bounded grid as the song's monitor.
        let side = VideoFlashCells.pixelsPerSide
        if grid == nil {
            grid = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                             bytesPerRow: side * 4, space: space, bitmapInfo: flags)
            grid?.interpolationQuality = .high
            grid?.setBlendMode(.copy)
        }
        guard let grid, let pointer = grid.data else { return false }
        grid.draw(final, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard presentation.present(final, measuring: UnsafeRawBufferPointer(start: pointer, count: side * side * 4),
                                   width: side, height: side, bytesPerRow: side * 4, blended: false, at: now) else { return false }
        lastDraw = key
        return true
    }
}

struct VideoPadMonitorView: View {
    let track: TrackID
    let audio: MediaFile
    let url: URL
    let layers: VideoPadLayerMix?
    @Environment(DocumentController.self) private var documents
    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var preview: VideoPadFeed?
    @State private var look = VideoPadLook.follow
    @State private var problem = false
    @State private var enabled = true
    private var display = DisplayFlickerPreference()
    private var stage: ExternalFieldStage { .shared }
    private var active: Bool { enabled && phase == .active && !display.holdsPicture() }

    init(track: TrackID, audio: MediaFile, url: URL, layers: VideoPadLayerMix? = nil) {
        self.track = track
        self.audio = audio
        self.url = url
        self.layers = layers
    }

    private struct Request: Equatable {
        let generation: Int
        let mix: ObjectIdentifier?
        let sources: [VideoPadFrames.Source]
    }

    private var request: Request? {
        guard active else { return nil }
        let project = store.project
        let ids = layers?.tracks ?? [track]
        guard (1...VideoPadBlend.limit).contains(ids.count) else { return nil }
        var sources: [VideoPadFrames.Source] = []
        for (index, id) in ids.enumerated() {
            guard let item = project.track(id), let movie = VideoPadPlan.source(for: item, in: project),
                  let sampleID = item.instrument.sample, let sample = project.mediaFile(sampleID),
                  let file = documents.mediaURL(movie) else { continue }
            if id == track && (sample != audio || file != url) { continue }
            sources.append(.init(index: index, track: id, sample: sampleID, url: file,
                                 rate: sample.sampleRate, duration: sample.duration))
        }
        return Request(generation: store.documentGeneration, mix: layers.map { ObjectIdentifier($0) }, sources: sources)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Toggle("Live picture", isOn: $enabled)
                .disabled(display.holdsPicture())
            if active {
                if let preview, preview.current, preview.mix === layers {
                    if let layers, preview.layers.count < layers.bus.sources.filter({ $0.movie != nil }).count {
                        Text("Some movies could not be displayed. All pads still play.").font(Theme.Font.caption)
                    }
                    if stage.videoPads === preview {
                        Label("Video on external display", systemImage: "rectangle.on.rectangle")
                    } else {
                        VideoPadPicture(feed: preview, external: false, lowFlicker: display.lowFlicker)
                            .aspectRatio(16 / 9, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.medium))
                            .accessibilityLabel(layers == nil ? "Picture follows the sampler" : "Picture follows the layer mix")
                    }
                    if !reduced {
                        Picker("Live look", selection: $look) {
                            ForEach(VideoPadLook.allCases, id: \.self) { style in
                                Text(style.rawValue).tag(style)
                            }
                        }
                        .pickerStyle(.menu)
                        .onChange(of: look, initial: true) { _, value in preview.style = value }
                    }
                    if stage.isConnected {
                        let approval = stage.approvalID
                        Toggle("Show pads on external display", isOn: Binding(
                            get: { stage.videoPads === preview },
                            set: { on in
                                guard approval == stage.approvalID else { return }
                                if on && stage.isConnected && active && preview.current && preview.mix === layers
                                    && stage.store === store && stage.engine === engine {
                                    stage.showPads(preview, for: approval)
                                } else if stage.videoPads === preview {
                                    stage.setEnabled(false, for: stage.approvalID)
                                }
                            }
                        ))
                        .accessibilityHint("Only while this page is open. Stopping the pads hides the external picture. Music keeps playing.")
                    }
                } else if problem {
                    Text("Picture unavailable. Pads still play. Switch Live picture off and on to retry.")
                } else if preview == nil {
                    ProgressView("Preparing the live picture…")
                } else {
                    Text("Check mute and solo to see a playing layer.").font(Theme.Font.caption)
                }
            } else if display.holdsPicture() {
                Text("Still mode keeps the picture off. Pads still play.")
            }
        }
        .task(id: request) {
            guard !Task.isCancelled else { return }
            close()
            guard let load = request else { return }
            let sources = load.sources
            let job = Task.detached(priority: .utility) { try await VideoPadFrames.prepareMix(sources) }
            do {
                let decoded = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                guard !Task.isCancelled, request == load else { return }
                let feed = VideoPadFeed(store: store, engine: engine, layers: decoded, mix: layers)
                feed.style = look
                preview = feed
            } catch { if !Task.isCancelled, request == load { problem = true } }
        }
        .onChange(of: preview?.current) { _, visible in
            if visible != true, let preview, stage.videoPads === preview { stage.setEnabled(false, for: stage.approvalID) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            enabled = false
            close()
        }
        .onDisappear { close() }
    }

    private func close() {
        if let preview, stage.videoPads === preview { stage.setEnabled(false, for: stage.approvalID) }
        preview = nil
        problem = false
    }
}
