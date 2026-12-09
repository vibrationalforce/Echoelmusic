import Foundation

/// Offline measurement of explicit half-open PCM frame ranges. Reuses the existing meter;
/// each section starts with fresh filter state. This is not a continuous live meter and must
/// never run on the audio callback. Timeline-to-frame conversion belongs to the engine.
public enum SectionLoudness {
    public struct Span: Equatable, Sendable {
        public let startFrame: Int
        public let endFrame: Int
        public init(startFrame: Int, endFrame: Int) {
            self.startFrame = startFrame
            self.endFrame = endFrame
        }
    }

    public enum LoudnessState: Equatable, Sendable {
        case measured(Double)
        case insufficientDuration
        case belowGate
    }

    public struct Reading: Equatable, Sendable {
        public let span: Span
        public let integrated: LoudnessState
        /// The existing meter's section-local 4x estimate; no adjacent-section context.
        public let truePeakDBTP: Double?
        public let samplePeakDBFS: Double?
    }

    public enum Failure: Error, Equatable, Sendable {
        case sampleRate, channelLength, sectionLimit, invalidSpan, overlap, nonFinitePCM, invalidMeasurement
    }

    public static let maximumSections = 1024

    /// Measures stereo PCM at one rate, in ascending, nonoverlapping sections. Gaps are allowed.
    /// A caller must supply a continuous, complete PCM render: never fill missing blocks with zero.
    /// The caller must handle cancellation and file streaming outside this reference operation.
    public static func measure(left: UnsafeBufferPointer<Float>, right: UnsafeBufferPointer<Float>,
                               sampleRate: Double, spans: [Span]) throws -> [Reading] {
        guard sampleRate.isFinite, (8_000...768_000).contains(sampleRate) else { throw Failure.sampleRate }
        guard left.count == right.count else { throw Failure.channelLength }
        guard spans.count <= maximumSections else { throw Failure.sectionLimit }
        var previousEnd = 0
        for span in spans {
            guard span.startFrame >= 0, span.endFrame > span.startFrame, span.endFrame <= left.count else {
                throw Failure.invalidSpan
            }
            guard span.startFrame >= previousEnd else { throw Failure.overlap }
            previousEnd = span.endFrame
        }
        guard !spans.isEmpty else { return [] }
        guard let l = left.baseAddress, let r = right.baseAddress else { throw Failure.channelLength }
        let minimumFrames = 4 * max(1, Int((sampleRate / 10).rounded()))
        var readings: [Reading] = []
        readings.reserveCapacity(spans.count)
        for span in spans {
            let count = span.endFrame - span.startFrame
            var samplePeak: Float = 0
            for i in span.startFrame..<span.endFrame {
                guard l[i].isFinite, r[i].isFinite else { throw Failure.nonFinitePCM }
                samplePeak = max(samplePeak, abs(l[i]), abs(r[i]))
            }
            var meter = LoudnessMeter(sampleRate: sampleRate)
            meter.process(left: l + span.startFrame, right: r + span.startFrame, count: count)
            let integrated = meter.integratedLoudness
            let peak = meter.truePeak
            guard (integrated.isFinite || integrated == -.infinity),
                  (peak.isFinite || peak == -.infinity) else { throw Failure.invalidMeasurement }
            let state: LoudnessState = count < minimumFrames ? .insufficientDuration
                : (integrated.isFinite ? .measured(integrated) : .belowGate)
            readings.append(Reading(span: span, integrated: state,
                                    truePeakDBTP: peak.isFinite ? peak : nil,
                                    samplePeakDBFS: samplePeak > 0 ? 20 * log10(Double(samplePeak)) : nil))
        }
        return readings
    }
}
