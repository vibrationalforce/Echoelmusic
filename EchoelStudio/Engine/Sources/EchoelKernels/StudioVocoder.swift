import EchoelCore
import EchoelDSP
import Foundation

/// A stereo Studio insert. Its input is the voice and the key is an instrument's pre-fader
/// carrier. The engine provides the key for just one render call. Project files store its track
/// ID in Insert.keyInput, so live and offline graphs can resolve it independently.
public final class StudioVocoder: @unchecked Sendable {
    public static let component = PluginComponent(type: PluginComponent.code("aufx"),
        subtype: PluginComponent.code("eVoc"), manufacturer: PluginComponent.code("Echo"),
        name: "Echoel Vocoder", manufacturerName: "Echoel")

    /// Stable indexed AU parameter. The host stores its selection in the insert's binary plist.
    public enum Release: Int, CaseIterable, Sendable {
        case tight = 0, natural = 1, sustained = 2
        public static let key = "echoelVocoderRelease"
        public var title: String {
            switch self {
            case .tight: "Tight (15 ms)"
            case .natural: "Natural (60 ms)"
            case .sustained: "Sustained (240 ms)"
            }
        }
        public init(value: Float) {
            let bounded = value.isFinite ? min(2, max(0, value)) : 0
            self = Self(rawValue: Int(bounded.rounded())) ?? .tight
        }
        public init(state: [String: Any]?) {
            self.init(value: (state?[Self.key] as? NSNumber)?.floatValue ?? 0)
        }
        public init(data: Data?) {
            let state = data.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) }
            self.init(state: state as? [String: Any])
        }
        public var state: [String: Any] { [Self.key: rawValue] }
    }
    public static let releaseAddress: UInt64 = 0
    private let tight: ChannelVocoder.PreparedRelease
    private let natural: ChannelVocoder.PreparedRelease
    private let sustained: ChannelVocoder.PreparedRelease
    private var release: Release = .tight
    private let leftBank: ChannelVocoder
    private let rightBank: ChannelVocoder
    private var hasSoundHistory = false

    public init(sampleRate: Double) {
        // The carrier determines the entire excitation. A silent carrier therefore stays silent.
        tight = .init(seconds: 0.015, sampleRate: sampleRate)
        natural = .init(seconds: 0.060, sampleRate: sampleRate)
        sustained = .init(seconds: 0.240, sampleRate: sampleRate)
        let settings = ChannelVocoder.Settings(bandCount: 16, sibilance: 0)
        leftBank = ChannelVocoder(sampleRate: sampleRate, settings: settings)
        rightBank = ChannelVocoder(sampleRate: sampleRate, settings: settings)
    }

    public func setRelease(_ value: Release) {
        guard release != value else { return }
        release = value
        let prepared = switch value {
        case .tight: tight
        case .natural: natural
        case .sustained: sustained
        }
        leftBank.setRelease(prepared)
        rightBank.setRelease(prepared)
    }

    public func reset() {
        guard hasSoundHistory else { return }
        leftBank.reset()
        rightBank.reset()
        hasSoundHistory = false
    }

    /// Render-thread only. An unassigned or deleted carrier passes the voice through unchanged.
    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                        carrierLeft: UnsafePointer<Float>?, carrierRight: UnsafePointer<Float>?, frames: Int) {
        guard frames > 0 else { return }
        guard let carrierLeft, let carrierRight else {
            reset()
            return
        }
        leftBank.process(modulator: left, carrier: carrierLeft, output: left, frames: frames)
        rightBank.process(modulator: right, carrier: carrierRight, output: right, frames: frames)
        hasSoundHistory = true
    }
}
