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
        var accumulator = try Accumulator(sampleRate: sampleRate, spans: spans)
        guard let last = spans.last else { return [] }
        guard last.endFrame <= left.count else { throw Failure.invalidSpan }
        guard let l = left.baseAddress, let r = right.baseAddress else { throw Failure.channelLength }
        try accumulator.process(left: l, right: r, count: left.count)
        return try accumulator.finish()
    }

    /// The same measurement for PCM that arrives in blocks of any size, such as a written file read
    /// back block by block: the result does not depend on where the blocks are cut. Offline only.
    /// Frames outside every span are skipped; a span must arrive whole before `finish`.
    public struct Accumulator: Sendable {
        private let sampleRate: Double
        private let spans: [Span]
        private let minimumFrames: Int
        private var meter: LoudnessMeter
        private var samplePeak: Float = 0
        private var position = 0
        private var index = 0
        private var readings: [Reading] = []

        public init(sampleRate: Double, spans: [Span]) throws {
            guard sampleRate.isFinite, (8_000...768_000).contains(sampleRate) else { throw Failure.sampleRate }
            guard spans.count <= maximumSections else { throw Failure.sectionLimit }
            var previousEnd = 0
            for span in spans {
                guard span.startFrame >= 0, span.endFrame > span.startFrame else { throw Failure.invalidSpan }
                guard span.startFrame >= previousEnd else { throw Failure.overlap }
                previousEnd = span.endFrame
            }
            self.sampleRate = sampleRate
            self.spans = spans
            minimumFrames = 4 * Swift.max(1, Int((sampleRate / 10).rounded()))
            meter = LoudnessMeter(sampleRate: sampleRate)
            readings.reserveCapacity(spans.count)
        }

        /// The next `count` frames of the render, in order and without a gap.
        public mutating func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int) throws {
            guard count >= 0 else { throw Failure.channelLength }
            var offset = 0
            while offset < count, index < spans.count {
                let span = spans[index]
                let frame = position + offset
                if frame < span.startFrame {
                    offset += Swift.min(count - offset, span.startFrame - frame)
                    continue
                }
                let take = Swift.min(count - offset, span.endFrame - frame)
                for i in offset..<(offset + take) {
                    guard left[i].isFinite, right[i].isFinite else { throw Failure.nonFinitePCM }
                    samplePeak = Swift.max(samplePeak, abs(left[i]), abs(right[i]))
                }
                meter.process(left: left + offset, right: right + offset, count: take)
                offset += take
                if frame + take == span.endFrame { try closeSpan(span) }
            }
            position += count
        }

        /// One reading per span, in order. A span that did not arrive whole is `invalidSpan`.
        public func finish() throws -> [Reading] {
            guard index == spans.count else { throw Failure.invalidSpan }
            return readings
        }

        private mutating func closeSpan(_ span: Span) throws {
            let integrated = meter.integratedLoudness
            let peak = meter.truePeak
            guard integrated.isFinite || integrated == -.infinity,
                  peak.isFinite || peak == -.infinity else { throw Failure.invalidMeasurement }
            let count = span.endFrame - span.startFrame
            let state: LoudnessState = count < minimumFrames ? .insufficientDuration
                : (integrated.isFinite ? .measured(integrated) : .belowGate)
            readings.append(Reading(span: span, integrated: state,
                                    truePeakDBTP: peak.isFinite ? peak : nil,
                                    samplePeakDBFS: samplePeak > 0 ? 20 * log10(Double(samplePeak)) : nil))
            meter = LoudnessMeter(sampleRate: sampleRate)
            samplePeak = 0
            index += 1
        }
    }
}
