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
    let track: TrackID
    let sample: MediaID
    let generation: Int
    let frames: VideoPadFrames
    let rate: Double
    let opened = ContinuousClock.now
    var style = VideoPadLook.follow

    init(store: ProjectStore, engine: AudioEngine, track: TrackID, audio: MediaFile, frames: VideoPadFrames) {
        self.store = store
        self.engine = engine
        self.track = track
        sample = audio.id
        rate = audio.sampleRate
        generation = store.documentGeneration
        self.frames = frames
    }

    var current: Bool {
        guard generation == store.documentGeneration, let selected = store.project.track(track),
              selected.instrument.sample == sample, selected.instrument.device == .sampler,
              selected.instrument.slices != nil, !selected.mixer.isMuted else { return false }
        return selected.mixer.isSoloed || !store.project.tracks.contains { $0.mixer.isSoloed }
    }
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
    private var history = HeardHistory<Cursor?>(capacity: 96, forgetAfter: 0.15)
    private var timing = DisplayFlickerCompensation()
    private var presentation = VideoFramePresentation<CGImage>()
    private var link: CADisplayLink?
    private let imageLayer = CALayer()
    private let space = CGColorSpace(name: CGColorSpace.sRGB)
    private struct DrawKey: Equatable {
        let source: ObjectIdentifier
        let pan: Double
        let pressure: Double
        let particleFrame: Int?
    }
    private var lastDraw: DrawKey?
    private var grid: CGContext?
    private var lastBreak: UInt64?
    private var frozen: CGImage?
    private var lastIndex: Int?
    private var lastBucket: Int?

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
        if next !== feed || self.external != external { clear() }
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
        frozen = nil
        lastIndex = nil
        lastBucket = nil
        lastDraw = nil
        presentation.discardPicture()
        imageLayer.contents = nil
    }

    private func cursor(_ feed: VideoPadFeed, now: Double) -> Cursor? {
        let engine = feed.engine
        if lastBreak != engine.outputBreaks {
            clear()
            lastBreak = engine.outputBreaks
        }
        var value: Cursor?
        if let source = engine.videoPadPosition(for: feed.track) {
            var point = Cursor(index: source.index, frame: source.frame)
            if !reduced {
                let project = feed.store.project
                if engine.liveTrackID(in: project) == feed.track, let gesture = engine.live.videoPadSignal(),
                   gesture.began >= feed.opened, gesture.index == point.index, gesture.held {
                    point.pressure = gesture.pressure
                    point.slide = gesture.slide
                }
                if !external {
                    point.pan = VideoPadControls.picturePan(track: feed.track, project: project, engine: engine) ?? 0
                }
            }
            value = point
        }
        history.record(value, at: now)
        return history.reading(at: now - engine.outputLatencySeconds) ?? nil
    }

    @objc private func drawFrame() {
        let now = CACurrentMediaTime()
        guard let feed, feed.current, feed.engine.isRunning else {
            if imageLayer.contents != nil { clear() }
            presentation.hold(blended: false, at: now)
            return
        }
        let motion = timing.advance(at: now, lowFlicker: low)
        if let point = cursor(feed, now: now) {
            let style = reduced ? VideoPadLook.follow : feed.style
            let bucket = point.frame / max(1, Int(feed.rate / 8))
            let hold = style == .freeze || (style == .stutter && bucket == lastBucket)
            if !hold || lastIndex != point.index { frozen = nil }
            lastBucket = bucket
            lastIndex = point.index
            if let original = frozen ?? feed.frames.image(at: Double(point.frame) / feed.rate) {
                frozen = original
                if !measure(original, point: point, particles: style == .scatter, at: now) {
                    presentation.hold(blended: false, at: now)
                }
            } else {
                lastDraw = nil
                presentation.discardPicture()
                presentation.hold(blended: false, at: now)
            }
        } else {
            lastIndex = nil
            frozen = nil
            // Hold the last approved frame across rests instead of strobing to black.
            presentation.hold(blended: false, at: now)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = presentation.picture
        imageLayer.opacity = Float(motion.opacity(approvedGain: presentation.gain))
        CATransaction.commit()
    }

    private func measure(_ image: CGImage, point: Cursor, particles: Bool, at now: Double) -> Bool {
        let width = image.width, height = image.height
        guard let space, width >= 8, height >= 8, point.pan.isFinite, point.slide.isFinite,
              point.pressure.isFinite else { return false }
        let x = min(1, max(-1, point.pan + 2 * point.slide - 1))
        let key = DrawKey(source: ObjectIdentifier(image), pan: x, pressure: point.pressure,
                          particleFrame: particles ? point.frame : nil)
        guard lastDraw != key else { return false }
        let flags = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: width * 4, space: space, bitmapInfo: flags) else { return false }
        let crop = 0.15 * abs(x) + 0.32 * point.pressure
        let w = Double(width), h = Double(height)
        let rect = CGRect(x: -w * crop * (1 + x) / 2, y: -h * crop / 2,
                          width: w * (1 + crop), height: h * (1 + crop))
        canvas.draw(image, in: rect)
        if particles {
            // Fragment the same picture. No added flashes or independent animation clock.
            let phase = Double(point.frame) / 12_000
            let edge = min(w, h) / 9
            canvas.setAlpha(0.65)
            for i in 0..<18 {
                let angle = Double(i) * 2.4 + phase
                let u = w * (0.46 + 0.36 * cos(angle))
                let v = h * (0.46 + 0.36 * sin(angle * 1.3))
                canvas.saveGState()
                canvas.clip(to: CGRect(x: u, y: v, width: edge, height: edge))
                canvas.draw(image, in: rect.offsetBy(dx: edge * cos(angle), dy: edge * sin(angle)))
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

    init(track: TrackID, audio: MediaFile, url: URL) {
        self.track = track
        self.audio = audio
        self.url = url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Toggle("Live picture", isOn: $enabled)
                .disabled(display.holdsPicture())
            if active {
                if let preview, preview.current {
                    if stage.videoPads === preview {
                        Label("Video on external display", systemImage: "rectangle.on.rectangle")
                    } else {
                        VideoPadPicture(feed: preview, external: false, lowFlicker: display.lowFlicker)
                            .aspectRatio(16 / 9, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.medium))
                            .accessibilityLabel("Picture follows the sampler")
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
                    if stage.isShowing {
                        Toggle("Project video instead of Field", isOn: Binding(
                            get: { stage.videoPads === preview },
                            set: { on in
                                if on && stage.isShowing && active && preview.current && stage.store === store {
                                    stage.videoPads = preview
                                } else if stage.videoPads === preview {
                                    stage.videoPads = nil
                                }
                            }
                        ))
                        .accessibilityHint("Only while this page is open. Local bio pan stays on this device.")
                    }
                } else if problem {
                    Text("Picture unavailable. Pads still play. Switch Live picture off and on to retry.")
                } else if preview == nil {
                    ProgressView("Preparing the live picture…")
                }
            } else if display.holdsPicture() {
                Text("Still mode keeps the picture off. Pads still play.")
            }
        }
        .task(id: active ? url : nil) {
            close()
            guard active else { return }
            let generation = store.documentGeneration
            let seconds = audio.duration, source = url
            let job = Task.detached(priority: .utility) { try await VideoPadFrames.prepare(source, seconds: seconds) }
            do {
                let frames = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                guard !Task.isCancelled, generation == store.documentGeneration, active else { return }
                preview = VideoPadFeed(store: store, engine: engine, track: track, audio: audio, frames: frames)
            } catch { if !Task.isCancelled { problem = true } }
        }
        .onChange(of: preview?.current) { _, visible in
            if visible != true, let preview, stage.videoPads === preview { stage.videoPads = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            enabled = false
            close()
        }
        .onDisappear { close() }
    }

    private func close() {
        if let preview, stage.videoPads === preview { stage.videoPads = nil }
        preview = nil
        problem = false
    }
}
