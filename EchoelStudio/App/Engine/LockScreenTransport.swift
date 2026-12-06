import Foundation
import MediaPlayer

/// One command registration per app engine. The system advances elapsed time between updates.
@MainActor
final class LockScreenTransport {
    private var lastTitle: String?
    private var lastPosition = 0.0
    private var lastDate = Date.distantPast
    private var lastPlaying = false

    init(play: @escaping @MainActor @Sendable () -> Void, pause: @escaping @MainActor @Sendable () -> Void) {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { @Sendable _ in
            Task { @MainActor in play() }
            return .success
        }
        center.pauseCommand.addTarget { @Sendable _ in
            Task { @MainActor in pause() }
            return .success
        }
    }

    func update(title: String, seconds: Double, playing: Bool) {
        let now = Date()
        let predicted = lastPosition + (lastPlaying ? now.timeIntervalSince(lastDate) : 0)
        guard title != lastTitle || playing != lastPlaying || abs(predicted - seconds) > 0.25 else { return }
        lastTitle = title
        lastPosition = seconds
        lastDate = now
        lastPlaying = playing
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, seconds),
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0
        ]
    }
}
