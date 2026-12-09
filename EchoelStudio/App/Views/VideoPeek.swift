import AVFoundation
import SwiftUI
import UIKit

/// The browser's muted looping preview uses the same measured-frame display as the song.
struct VideoPeek: UIViewRepresentable {
    let url: URL

    @MainActor
    final class Coordinator {
        let player = AVQueuePlayer()
        let frames = CheckedVideoFrames()
        var orientation = CGAffineTransform.identity
        private var url: URL?
        private var looper: AVPlayerLooper?
        private var loading: Task<Void, Never>?

        init() {
            player.isMuted = true
            player.preventsDisplaySleepDuringVideoPlayback = false
        }

        func open(_ file: URL) {
            guard url != file else { return }
            stop()
            url = file
            orientation = .identity
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: file))
            player.play()
            loading = Task { @MainActor [weak self] in
                let transform = await VideoMonitor.preferredTransform(of: file)
                guard !Task.isCancelled else { return }
                self?.orientation = transform
            }
        }

        func stop() {
            loading?.cancel()
            loading = nil
            player.pause()
            looper?.disableLooping()
            looper = nil
            frames.detach()
            player.removeAllItems()
            url = nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> CheckedVideoView { CheckedVideoView(frame: .zero) }
    func updateUIView(_ view: CheckedVideoView, context: Context) {
        let coordinator = context.coordinator
        coordinator.open(url)
        view.follow(coordinator.player, frames: coordinator.frames) { coordinator.orientation }
    }

    static func dismantleUIView(_ view: CheckedVideoView, coordinator: Coordinator) {
        coordinator.stop()
    }
}
