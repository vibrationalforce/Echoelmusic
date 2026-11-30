import AVFoundation
import EchoelDSP
import Foundation

/// A waveform for the exact source range and display detail. Reads are cancellable, off the
/// main actor. Linked copies reuse a picture; zooming out can reuse a finer one too.
@MainActor
final class WaveformCache {
    static let shared = WaveformCache()

    struct Request: Hashable {
        let url: URL
        let offset: Int
        let length: Int
        let framesPerColumn: Int

        init?(url: URL?, offset: Int, length: Int, pixels: CGFloat) {
            guard let url, offset >= 0, length > 0, pixels.isFinite, pixels > 0 else { return nil }
            self.url = url
            self.offset = offset
            self.length = length
            // Quantise display detail to avoid a new disk read for each point of a pinch.
            var columns = 64
            while columns < 8192 && CGFloat(columns) < pixels { columns *= 2 }
            framesPerColumn = 1 + (length - 1) / columns
        }

        func sameRange(as other: Self) -> Bool {
            url == other.url && offset == other.offset && length == other.length
        }
    }

    private struct Pending {
        let task: Task<WaveformOverview?, Never>
        var readers: Set<UUID>
    }
    private var pending: [Request: Pending] = [:]
    private var pictures: [Request: WaveformOverview] = [:]
    private var order: [Request] = []

    func overview(_ request: Request) async -> WaveformOverview? {
        if let key = order.last(where: { $0.sameRange(as: request) && $0.framesPerColumn <= request.framesPerColumn }),
           let picture = pictures[key] {
            return picture
        }
        guard !Task.isCancelled else { return nil }
        let reader = UUID()
        let reading: Task<WaveformOverview?, Never>
        if let existing = pending[request] {
            reading = existing.task
            pending[request]?.readers.insert(reader)
        } else {
            reading = Task.detached(priority: .utility) { Self.read(request) }
            pending[request] = Pending(task: reading, readers: [reader])
        }
        let picture = await withTaskCancellationHandler { await reading.value } onCancel: {
            Task { @MainActor in self.release(reader, for: request) }
        }
        release(reader, for: request)
        guard !Task.isCancelled, let picture else { return nil }
        if pictures[request] == nil {
            if order.count >= 64 { pictures.removeValue(forKey: order.removeFirst()) }
            order.append(request)
        }
        pictures[request] = picture
        return picture
    }

    private func release(_ reader: UUID, for request: Request) {
        guard pending[request]?.readers.remove(reader) != nil, pending[request]?.readers.isEmpty == true else { return }
        pending.removeValue(forKey: request)?.task.cancel()
    }

    private nonisolated static func read(_ request: Request) -> WaveformOverview? {
        guard let file = try? AVAudioFile(forReading: request.url, commonFormat: .pcmFormatFloat32, interleaved: false),
              Int64(request.offset) < file.length else { return nil }
        let format = file.processingFormat
        let capacity: AVAudioFrameCount = 32_768
        guard format.channelCount > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity),
              let data = buffer.floatChannelData else { return nil }
        file.framePosition = Int64(request.offset)
        var remaining = min(Int64(request.length), file.length - file.framePosition)
        var builder = WaveformOverview.Builder(framesPerColumn: request.framesPerColumn)
        while remaining > 0 {
            guard !Task.isCancelled else { return nil }
            let count = AVAudioFrameCount(min(remaining, Int64(capacity)))
            do { try file.read(into: buffer, frameCount: count) } catch { return nil }
            guard buffer.frameLength > 0 else { return nil }
            builder.append(planar: data, channels: Int(format.channelCount), frames: Int(buffer.frameLength))
            remaining -= Int64(buffer.frameLength)
        }
        return builder.finished()
    }
}
