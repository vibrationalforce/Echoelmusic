import AVFoundation
import EchoelCore
import EchoelDSP
import Foundation

/// Lives only for a single serial batch. No audio tap, camera input, network or live sensor.
struct BeatReelRenderer: Sendable {
    enum Failure: LocalizedError {
        case changed
        case mix(String?)
        var errorDescription: String? {
            switch self {
            case .changed: "The song changed or is busy. Review the current song again."
            case .mix(let message): message ?? "Beat Reels needs a complete stereo mix. Check the source files and plug-ins."
            }
        }
    }

    private let campaign: ReelCampaign
    private let pass: FieldLayerPass
    private let files: [MediaID: URL]
    private let grades: [RegionID: ColorGrade]
    private let folder: URL
    private let audio: URL
    private let peaks: [Float]
    private let partials: [SpectralPeaks]
    private let origin: Double

    init(campaign: ReelCampaign, package: URL?, mix: URL, pass: FieldLayerPass) throws {
        try Task.checkCancellation()
        let project = campaign.source
        let span = VideoExportPlan.seconds(of: campaign.clip.range, in: project)
        let sound = try AVAudioFile(forReading: mix)
        guard sound.processingFormat.sampleRate == 48_000, sound.processingFormat.channelCount == 2,
              Double(sound.length) >= (span.to * 48_000).rounded() else { throw ReelCampaign.Failure.mix }
        var urls: [MediaID: URL] = [:]
        var grading: [RegionID: ColorGrade] = [:]
        if let package, campaign.clip.shots > 0 {
            for file in project.media where file.kind == .video { urls[file.id] = file.url(in: package) }
            for track in project.tracks where track.kind == .video {
                for region in track.regions { grading[region.id] = region.grade }
            }
        }
        for version in campaign.versions {
            guard version.look.choice.allowsVideoOverlay,
                  version.shots.allSatisfy({ urls[$0.media] != nil }) else { throw VideoExport.ExportError.unreadablePicture }
        }
        let exportFolder = FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true)
        let listen = campaign.versions.contains { !$0.look.choice.listening.isEmpty }
        guard let prepared = try VideoExport.preparedMix(mix, from: span.from, to: span.to, loudness: .off,
                                                        partials: listen, into: exportFolder.appendingPathComponent("Mix"))
        else { throw Failure.mix(nil) }
        self.campaign = campaign
        self.pass = pass
        files = urls
        grades = grading
        folder = exportFolder
        audio = prepared.url
        peaks = prepared.peaks
        partials = prepared.partials
        origin = span.from
    }

    func discardMix() { try? FileManager.default.removeItem(at: audio) }

    func movie(_ version: ReelCampaign.Version) async throws -> URL {
        try Task.checkCancellation()
        let name = "Beat-Reel-" + version.label + "-" + UUID().uuidString
        let url = folder.appendingPathComponent(name).appendingPathExtension("mp4")
        let picture: LayerReelPlan.Picture = version.shots.isEmpty ? .field : .arranged
        var options = VideoExport.Options.reel(campaign.clip, picture: picture, headphones: false,
                                               framing: campaign.fit, look: version.look)
        options.reelText = version.lettering
        if picture == .field { options.fieldLayer = FieldLayer(blend: .normal, opacity: 1) }
        let field = VideoExport.FieldOverPicture(pass: pass, project: campaign.source, fromSeconds: origin,
                                                 peaks: peaks, look: version.look.choice, partials: partials)
        do {
            try await VideoExport.write(segments: version.shots, files: files, grades: grades, mix: audio,
                                        duration: version.shots.last?.songEnd ?? campaign.clip.seconds,
                                        options: options, field: field, requireCompletePicture: true, to: url)
            try await MusicClipCheck.verify(url, shape: .vertical, seconds: campaign.clip.seconds,
                                            requireAudio: true, checkFlash: true)
            try Task.checkCancellation()
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
