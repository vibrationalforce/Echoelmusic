import AVFoundation
import EchoelCore
import SwiftUI
import UIKit

/// Shows the song's video tracks on the song clock (wave W7, C3): one muted `AVPlayer` follows the
/// position the engine is heard at, picked by `VideoPlan` — the top video track, the later part.
/// It keeps no time of its own. Ten times a second it compares where the player is with where
/// the clock says the file should be and holds, slews (±3 %) or seeks (`VideoPlan.correction`).
/// A video's own sound is never played. Not observable: nothing in a view body reads it (Law 6).
///
/// The player supplies decoded frames to the active view. Only a measured frame and its own
/// gain can reach that view, so a blocked main actor leaves the previous picture on screen.
@MainActor
final class VideoMonitor {
    let player = AVPlayer()
    nonisolated static let tickMilliseconds = 100
    /// A seek while playing aims this far ahead, so it lands about where the clock is when it ends.
    nonisolated static let seekLeadSeconds = 0.1

    private var loop: Task<Void, Never>?
    private var loaded: (media: MediaID, url: URL, offset: Double)?
    /// The region shown last, and the tempo map its offset was counted in.
    private var placed: (region: RegionID, map: TempoMap)?
    private var seekGeneration: UInt64 = 0
    private var seeking = false
    /// The file time the stopped picture was last asked for.
    private var resting: Double?

    let frames = CheckedVideoFrames()
    /// How the loaded file stands — its own orientation, which a frame of it does not carry — so a
    /// picture drawn from its frames turns them upright. While the colour
    /// correction draws the frames they arrive upright already, and nothing more is turned.
    var orientation: CGAffineTransform { grading == .attached ? .identity : fileOrientation }
    private var fileOrientation: CGAffineTransform = .identity

    /// The colour correction of the part showing (COLOR), read by `ColorGradeCompositor` for every
    /// frame — the export's drawing, so the window shows what the export writes.
    private let grade = ColorGradeSource()
    /// Whether the loaded file's frames go through the colour correction: only while a part of it
    /// has one, so a song without one plays exactly as before.
    private enum Grading { case off, loading, attached }
    private var grading = Grading.off

    init() {
        player.isMuted = true
        player.automaticallyWaitsToMinimizeStalling = false
        player.actionAtItemEnd = .pause
        player.preventsDisplaySleepDuringVideoPlayback = false
    }

    func start(store: ProjectStore, engine: AudioEngine, documents: DocumentController) {
        guard loop == nil else { return }
        loop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.step(project: store.project, engine: engine, package: documents.currentURL)
                try? await Task.sleep(for: .milliseconds(VideoMonitor.tickMilliseconds))
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        grading = .off
        player.pause()
        frames.detach()
        player.replaceCurrentItem(with: nil)
        loaded = nil
        seeking = false
    }

    private func step(project written: Project, engine: AudioEngine, package: URL?) {
        // The song as it plays: a followed clock, a jam host or Flow sets its tempo, not the song's own.
        let project = engine.playing(written)
        let playing = engine.isPlaying
        // What sounds now: after a jump or the loop's wrap, the shot of the line the song left for
        // the output latency, so the picture does not blank and reload ahead of the sound.
        let position = playing ? engine.heardTick(in: project) : Double(engine.playheadTick(in: project))
        let songSeconds = project.tempoMap.seconds(atPosition: position)
        guard let shot = VideoPlan.shot(in: project, atSeconds: songSeconds), let file = project.mediaFile(shot.media),
              let package, let url = file.url(in: package) else {
            blank()
            return
        }
        let offset = shot.fileSeconds - songSeconds
        // A clock's tempo wanders and moves every offset with it: that is drift to correct below, not a cut.
        let onlyTempoMoved = placed.map { $0.region == shot.region && $0.map != project.tempoMap } ?? false
        placed = (shot.region, project.tempoMap)
        if loaded?.media != shot.media || loaded?.url != url {
            loaded = (shot.media, url, offset)
            let item = AVPlayerItem(url: url)
            player.replaceCurrentItem(with: item)
            grading = .off
            loadOrientation(of: url)
            updateGrade(project: project, shot: shot, url: url)
            seek(to: shot.fileSeconds, playing: playing)
            return
        }
        updateGrade(project: project, shot: shot, url: url)
        if onlyTempoMoved { loaded?.offset = offset }
        if let previous = loaded?.offset, VideoPlan.isCut(from: previous, to: offset) {
            loaded?.offset = offset
            seek(to: shot.fileSeconds, playing: playing, lead: 0)
            return
        }
        guard !seeking else { return }
        let observed = player.currentTime().seconds
        guard playing else {
            if player.rate != 0 { player.pause() }
            // The time asked for tells one frame from the next where the player's own reading, held
            // to a frame at 30 a second, does not.
            let stands = resting.map { abs($0 - shot.fileSeconds) < 0.000_5 } == true
            if !(stands && abs(observed - shot.fileSeconds) <= VideoPlan.deadbandSeconds) { seek(to: shot.fileSeconds, playing: false) }
            return
        }
        switch VideoPlan.correction(expected: shot.fileSeconds, observed: observed) {
        case .hold:
            if player.rate != 1 { player.rate = 1 }
        case .nudge(let rate):
            player.rate = Float(rate)
        case .seek(let seconds):
            seek(to: seconds, playing: true)
        }
    }

    private func seek(to seconds: Double, playing: Bool, lead: Double = VideoMonitor.seekLeadSeconds) {
        guard seconds.isFinite else { return }
        let target = Swift.max(0, seconds + (playing ? lead : 0))
        seekGeneration &+= 1
        let generation = seekGeneration
        seeking = true
        resting = playing ? nil : target
        player.pause()
        player.seek(to: CMTime(seconds: target, preferredTimescale: 48_000), toleranceBefore: .zero,
                    toleranceAfter: .zero) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.seekGeneration == generation else { return }
                self.seeking = false
            }
        }
        if playing { player.rate = 1 }
    }

    private func blank() {
        guard loaded != nil else { return }
        loaded = nil
        seeking = false
        grading = .off
        player.pause()
        frames.detach()
        player.replaceCurrentItem(with: nil)
    }

    /// Reads the file's orientation off the main thread; a file loaded meanwhile keeps its own.
    private func loadOrientation(of url: URL) {
        fileOrientation = .identity
        Task { @MainActor [weak self] in
            let transform = await VideoMonitor.preferredTransform(of: url)
            guard let self, self.loaded?.url == url else { return }
            self.fileOrientation = transform
        }
    }

    // MARK: - Colour correction (COLOR)

    /// The grade of the part showing, and the drawing through it switched on while any part of the
    /// loaded file has one — off again when none has.
    private func updateGrade(project: Project, shot: VideoPlan.Shot, url: URL) {
        let shown = project.track(shot.track).flatMap { track in track.regions.first { $0.id == shot.region } }?.grade
        grade.grade = shown?.held ?? .neutral
        let wanted = project.tracks.contains { track in
            track.kind == .video && track.regions.contains { $0.media == shot.media && !($0.grade?.held.isNeutral ?? true) }
        }
        switch (wanted, grading) {
        case (true, .off):
            grading = .loading
            let source = grade
            Task { @MainActor [weak self] in
                let composition = await VideoMonitor.gradingComposition(of: url, grade: source)
                guard let self, self.loaded?.url == url, self.grading == .loading else { return }
                guard let composition else {
                    self.grading = .off
                    return
                }
                self.player.currentItem?.videoComposition = composition
                self.grading = .attached
            }
        case (false, .attached), (false, .loading):
            player.currentItem?.videoComposition = nil
            grading = .off
        default:
            break
        }
    }

    /// What the window's drawing needs to know of a file's picture track, read off the main thread.
    private struct PictureTrack: Sendable {
        let id: CMPersistentTrackID
        let natural: CGSize
        let transform: CGAffineTransform
        let endSeconds: Double
        let framesPerSecond: Double
    }

    nonisolated private static func pictureTrack(of url: URL) async -> PictureTrack? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let loaded = try? await track.load(.naturalSize, .preferredTransform, .timeRange, .nominalFrameRate) else {
            return nil
        }
        let (natural, transform, range, rate) = loaded
        return PictureTrack(id: track.trackID, natural: natural, transform: transform, endSeconds: CMTimeGetSeconds(CMTimeRangeGetEnd(range)),
                            framesPerSecond: rate.isFinite && rate >= 1 ? Double(rate) : 30)
    }

    /// The file's picture, upright, through `ColorGradeCompositor` — the export's drawing.
    private static func gradingComposition(of url: URL, grade: ColorGradeSource) async -> AVVideoComposition? {
        guard let picture = await pictureTrack(of: url) else { return nil }
        let upright = CGRect(origin: .zero, size: picture.natural).applying(picture.transform)
        let size = CGSize(width: abs(upright.width).rounded(), height: abs(upright.height).rounded())
        guard size.width >= 1, size.height >= 1 else { return nil }
        let composition = AVMutableVideoComposition()
        composition.customVideoCompositorClass = ColorGradeCompositor.self
        composition.renderSize = size
        composition.frameDuration = CMTime(seconds: 1 / picture.framesPerSecond, preferredTimescale: 60_000)
        let placing = VideoExport.placement(natural: picture.natural, transform: picture.transform, in: size, fit: .fit)
        let end = CMTime(seconds: picture.endSeconds.isFinite ? Swift.max(picture.endSeconds, 0) : 0, preferredTimescale: 60_000)
        composition.instructions = [ColorGradeInstruction(timeRange: CMTimeRange(start: .zero, end: end),
                                                          track: picture.id, placing: placing, grade: grade)]
        return composition
    }

    nonisolated static func preferredTransform(of url: URL) async -> CGAffineTransform {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let transform = try? await track.load(.preferredTransform) else { return .identity }
        return transform
    }
}

/// Says in the window's bar why the picture is dark while the limit holds it back.
private struct FlashLimitNote: View {
    let gate: VideoFlashGate
    let lowFlicker: Bool
    var cloudOverlayBlocked = false

    var body: some View {
        if gate.isLimiting {
            Text("Flash limit")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityLabel(cloudOverlayBlocked
                                    ? "The picture flashes and is dimmed. Colour Clouds is standalone; the video layer is off."
                                    : "The picture flashes and is dimmed")
        } else if cloudOverlayBlocked {
            Text("Field off")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityLabel("Colour Clouds is standalone; the video layer is off.")
        } else if lowFlicker {
            Text("Low Flicker")
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityLabel("Low Flicker dims this preview. Export stays unchanged.")
        }
    }
}

/// The song's video as a small window over the views, while the song has a video track. Its own
/// leaf: the monitor's loop runs only while it is on screen, and nothing above reads the clock.
/// With the export's Field Layer on (W15), the window draws the Field over the picture the way the
/// export will (`FieldLayerPicture`); the setting is read cold, the moving parts in the draw loop.
struct VideoWindow: View {
    private var display = DisplayFlickerPreference()
    private var still: Bool { display.holdsPicture() }
    /// Whether the window shows; kept on this device, never in the song.
    nonisolated static let shownKey = "video.window.shown"

    let close: () -> Void

    init(close: @escaping () -> Void) {
        self.close = close
    }

    @Environment(ProjectStore.self) private var store
    @Environment(AudioEngine.self) private var engine
    @Environment(DocumentController.self) private var documents
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var monitor = VideoMonitor()
    @AppStorage(VideoExportView.fieldBlendKey) private var fieldBlend = FieldLayer.Blend.off
    @AppStorage(VideoExportView.fieldOpacityKey) private var fieldOpacity = FieldLayer().opacityPercent
    @AppStorage(FieldPattern.storageKey) private var fieldPattern = FieldPattern.rings.rawValue

    var body: some View {
        VStack(spacing: 0) {
            picture
                .frame(width: width, height: width * 9 / 16)
                .allowsHitTesting(false)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(still ? "Video preview off" : (layer.isVisible ? "Video with the Field" : "Video"))
            Divider().overlay(Theme.Color.border)
            HStack(spacing: 0) {
                Button { display.still.toggle() } label: {
                    Image(systemName: still ? "eye.slash" : "eye")
                        .frame(width: Theme.Size.touch, height: Theme.Size.touch)
                }
                .buttonStyle(.plain)
                .disabled(display.system)
                .accessibilityLabel(still ? "Resume Field and video previews" : "Stop Field and video previews")
                .accessibilityHint(display.system ? "Dim Flashing Lights is on." : "Also affects the external Field. Audio, stage lights and exports continue.")
                if !still {
                    FlashLimitNote(gate: monitor.frames.flashGate, lowFlicker: display.lowFlicker,
                                   cloudOverlayBlocked: cloudOverlayBlocked)
                }
                Spacer(minLength: 0)
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .frame(width: Theme.Size.touch, height: Theme.Size.touch)
                    .accessibilityLabel("Hide Video Window")
                    .accessibilityHint("The film button on a video track shows it again.")
            }
            .font(Theme.Font.label)
            .foregroundStyle(Theme.Color.text)
            .background(Theme.Color.surface)
        }
        .frame(width: width)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.large))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.large).stroke(Theme.Color.border, lineWidth: 1))
        .onChange(of: !still && phase == .active, initial: true) { _, visible in
            if visible { monitor.start(store: store, engine: engine, documents: documents) }
            else { monitor.stop() }
        }
        .onDisappear { monitor.stop() }
    }

    @ViewBuilder private var picture: some View {
        if still {
            Theme.Color.background.accessibilityIgnoresInvertColors(true)
        } else if layer.isVisible {
            FieldLayerPicture(monitor: monitor, layer: layer, reduceMotion: reduceMotion,
                              lowFlicker: display.lowFlicker)
        } else {
            CheckedPlayerPicture(monitor: monitor, lowFlicker: display.lowFlicker)
        }
    }

    /// The export's layer, as the export takes it.
    private var selectedLayer: FieldLayer { FieldLayer.stored(blend: fieldBlend, percent: fieldOpacity) }
    private var cloudOverlayBlocked: Bool {
        FieldPattern(stored: fieldPattern) == .colourClouds && selectedLayer.isVisible
    }
    private var layer: FieldLayer { cloudOverlayBlocked ? FieldLayer() : selectedLayer }

    private var width: CGFloat { horizontalSizeClass == .regular ? 240 : 160 }
}
