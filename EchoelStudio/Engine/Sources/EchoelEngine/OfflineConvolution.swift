import EchoelCore
import EchoelDSP
import EchoelKernels
import Foundation

/// Each export owns its processor and tail. Live snapshots never construct one.
final class OfflineConvolution: HostedProcessor, @unchecked Sendable {
    let sampleRate: Double
    let insert: InsertID?
    let isBypassed = false
    let parameterRanges: [UInt64: ClosedRange<Float>] = [:]
    var latencyFrames: Int { ImpulseConvolution.latencyFrames }
    private let filter: ImpulseConvolution

    init?(insert: Insert, response: SampleBuffer, sampleRate: Double) {
        guard let kernel = ImpulseConvolution(response: response, outputRate: sampleRate) else { return nil }
        self.insert = insert.id
        self.sampleRate = sampleRate
        filter = kernel
    }

    func schedule(address: UInt64, value: Float, offset: Int, ramp: Int) {}

    func process(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        filter.process(frames: frames, left: left, right: right)
    }

    static func matches(_ response: SampleBuffer?, _ description: MediaFile?) -> Bool {
        guard let response, let description, ConvolutionInsert.accepts(description) else { return false }
        return response.frameCount == description.frameCount && response.sampleRate == description.sampleRate
    }

    /// Place IR processors at the saved position among the active hosted effects. Auxiliary
    /// processors without a song insert (e.g. a measurement tap) keep their original order.
    static func chains(in project: Project, samples: [MediaID: SampleBuffer], rate: Double,
                       hosted: [TrackID: [any HostedProcessor]]) -> [TrackID: [any HostedProcessor]] {
        var chains = hosted
        for track in project.tracks where track.inserts.contains(where: { $0.plugin == ConvolutionInsert.component && !$0.isBypassed }) {
            var chain = hosted[track.id] ?? []
            for (index, insert) in track.inserts.enumerated() where !insert.isBypassed {
                guard let id = ConvolutionInsert.media(of: insert), let response = samples[id],
                      matches(response, project.mediaFile(id)),
                      let instance = OfflineConvolution(insert: insert, response: response, sampleRate: rate) else { continue }
                let later = Set(track.inserts.dropFirst(index + 1).map(\.id))
                let offset = chain.firstIndex { $0.insert.map(later.contains) == true } ?? chain.endIndex
                chain.insert(instance, at: offset)
            }
            chains[track.id] = chain
        }
        return chains
    }
}

extension OfflineRender {
    /// A replaced or unavailable IR cannot be printed; callers can name the missing file or
    /// refuse a region bake, which otherwise creates a new dry region in its place.
    public static func unavailableImpulseResponses(in project: Project, samples: [MediaID: SampleBuffer]) -> Set<MediaID> {
        let referenced = project.tracks.flatMap { track in
            track.inserts.filter { !$0.isBypassed }.compactMap(ConvolutionInsert.media(of:))
        }
        return Set(referenced.filter { !OfflineConvolution.matches(samples[$0], project.mediaFile($0)) })
    }
}
