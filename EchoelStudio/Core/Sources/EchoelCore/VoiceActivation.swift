import Foundation

/// One explicitly armed utterance. This gate owns no microphone, persistence, model or
/// project. Its only positive result is text for the existing local preview path.
public struct VoiceActivation: Sendable {
    public enum Mode: Sendable { case direct, wake, learn, filtered }
    public enum Result: Equatable, Sendable {
        case pending, ignored, cancelled, learned, mismatch
        case request(String)
    }

    private var mode: Mode?
    private var similarity = VoiceSimilarity()
    private var level = 0.0
    public var count: Int { similarity.count }
    public var ready: Bool { similarity.ready }

    public init() {}

    public mutating func begin(_ requested: Mode) -> Bool {
        guard mode == nil else { return false }
        // Never downgrade an incomplete or enrolled profile on an unfiltered request.
        switch requested {
        case .direct, .wake: guard count == 0 else { return false }
        case .filtered: guard ready else { return false }
        case .learn: guard !ready else { return false }
        }
        mode = requested
        return true
    }

    /// The caller drains channel one outside the render callback. Without consent only
    /// derive the same peak scale used by the local Field, never any voice features.
    public mutating func append(_ samples: [Float], sampleRate: Double) {
        guard let mode else { return }
        if mode == .learn || mode == .filtered {
            similarity.append(samples, sampleRate: sampleRate)
            level = similarity.level
        } else {
            var peak: Float = 0
            for sample in samples where sample.isFinite { peak = max(peak, abs(sample)) }
            level = Double(min(1, peak)).squareRoot()
        }
    }

    /// Only the on-screen microphone scope uses this copy. Absent body readings stay absent.
    public func localField(_ frame: FieldFrame) -> FieldFrame {
        var local = frame
        local.level = level.isFinite ? min(1, max(0, level)) : 0
        return local
    }

    public mutating func cancel() {
        mode = nil
        similarity.resetInput()
        level = 0
    }

    public mutating func forget() {
        cancel()
        similarity.forget()
    }

    /// A partial may revoke listening but can never enroll or propose a change.
    public mutating func receive(_ raw: String, final: Bool) -> Result {
        guard let mode else { return .ignored }
        guard raw.utf8.count <= EchoelAIWire.maximumRequestBytes,
              !raw.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
              }) else {
            cancel()
            return .ignored
        }
        let text = raw.trimmingCharacters(in: .whitespaces)
        let words = text.split(maxSplits: 2, whereSeparator: \.isWhitespace)
        let addressed = words.count >= 2 && ["hey", "hey,"].contains(words[0].lowercased())
            && ["echoel", "echoel,", "echoel.", "echoel!", "echoel:"].contains(words[1].lowercased())
        let body = addressed ? (words.count > 2 ? String(words[2]) : "") : text
        let normalized = body.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".,!?"))
        let stop = ["stopp", "stop", "abbrechen", "cancel"]
        if stop.contains(normalized) {
            cancel()
            return .cancelled
        }
        guard final else { return .pending }
        defer { cancel() }
        guard mode == .direct || addressed else { return .ignored }
        if mode == .learn {
            guard body.isEmpty, similarity.enroll() else { return .ignored }
            return .learned
        }
        let tokens = normalized.split(whereSeparator: { !$0.isLetter })
        guard !tokens.isEmpty, !tokens.contains("echoel"),
              !tokens.contains(where: { stop.contains(String($0)) }) else { return .ignored }
        if mode == .filtered, !similarity.matches() { return .mismatch }
        return .request(body)
    }
}
