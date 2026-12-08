import AVFoundation
import AVKit
import Observation
import SwiftUI

/// Plays the completed, locally received song film. The standard tvOS transport responds to the Siri Remote.
@MainActor
struct StageMovieView: View {
    let url: URL
    @State private var playback = StageMoviePlayback()

    var body: some View {
        VideoPlayer(player: playback.player)
            .overlay {
                if let failure = playback.failure {
                    Text(failure)
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .task(id: url) { await playback.open(url) }
            .onDisappear { playback.stop() }
    }
}

@MainActor
@Observable
final class StageMoviePlayback {
    let player = AVPlayer()
    private(set) var failure: String?
    private var request = UUID()

    func open(_ url: URL) async {
        stop()
        let opening = request
        guard url.isFileURL, (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            failure = "The received movie is unavailable."
            return
        }
        let asset = AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: NSNumber(value: AVAssetReferenceRestrictions.forbidAll.rawValue)
        ])
        do {
            let playable = try await asset.load(.isPlayable)
            let video = try await asset.loadTracks(withMediaType: .video)
            guard request == opening, !Task.isCancelled else { return }
            guard playable, !video.isEmpty else {
                failure = "Apple TV could not play this movie."
                return
            }
            player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
            player.play()
        } catch {
            guard request == opening, !Task.isCancelled else { return }
            failure = "Apple TV could not open this movie."
        }
    }

    func stop() {
        request = UUID()
        player.pause()
        player.replaceCurrentItem(with: nil)
        failure = nil
    }
}
