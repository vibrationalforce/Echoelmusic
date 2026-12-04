import Foundation
import MediaPlayer

/// One command registration per app engine. The system advances elapsed time between updates.
@MainActor
final class LockScreenTransport {
    init(play: @escaping @MainActor @Sendable () -> Void, pause: @escaping @MainActor @Sendable () -> Void) {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { _ in
            Task { @MainActor in play() }
            return .success
        }
        center.pauseCommand.addTarget { _ in
            Task { @MainActor in pause() }
            return .success
        }
    }

    func update(title: String, seconds: Double, playing: Bool) {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: max(0, seconds),
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0
        ]
    }
}
