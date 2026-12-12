import AudioToolbox
import EchoelCore
import EchoelEngine
import EchoelHost
import Foundation

/// One isolated set of Audio Units for a preview or export. A failed component prevents
/// publication of a partial mix. Units belong to this render, including overlapping previews.
struct MacSongUnits: Sendable {
    private(set) var instruments: [TrackID: HostedUnit] = [:]
    private(set) var effects: [TrackID: [HostedEffect]] = [:]
    private(set) var master: [HostedEffect] = []

    enum Failure: LocalizedError {
        case missing(String), invalidImpulse, renderFailed
        var errorDescription: String? {
            switch self {
            case .invalidImpulse: "The convolution impulse is missing or changed. Restore it or bypass the insert before exporting."
            case .missing(let name): "Could not load \(name) for this mix. Check that the Audio Unit is installed and available."
            case .renderFailed: "An Audio Unit failed while rendering the mix."
            }
        }
    }

    /// The callback can arrive on another thread. Only the main actor configures the AU;
    /// after allocation the worker accesses it through the existing render-only wrappers.
    private final class ResultBox: @unchecked Sendable {
        let unit: AUAudioUnit?
        init(_ unit: AUAudioUnit?) { self.unit = unit }
    }

    @MainActor private static let registered: Void = {
        StandardEffectUnit.register()
        StudioVocoderUnit.register()
    }()

    @MainActor private static func load(_ plugin: PluginComponent, state: Data?, effect: Bool,
                                        rate: Double) async throws -> (AUAudioUnit, HostClock, Int) {
        _ = registered
        let description = StandardEffectUnit.audioComponent(plugin)
        let answer = await instantiate(description)
        guard let unit = answer.unit else { throw Failure.missing(plugin.name) }
        let clock = HostClock()
        let layout = try UnitPreparation.prepare(unit, isEffect: effect, sampleRate: rate,
            maximumFrames: EngineCore.maximumFrames, state: state, clock: clock, offline: true)
        return (unit, clock, layout.outputChannels)
    }

    // Match PluginHost. Start the timeout race outside the main actor and return only
    // the boxed result to load(), where registration and configuration stay isolated.
    nonisolated private static func instantiate(_ description: AudioComponentDescription) async -> ResultBox {
        await UnitInstantiation.answer(within: UnitInstantiation.deadline, timedOut: ResultBox(nil)) { reply in
            AUAudioUnit.instantiate(with: description, options: []) { @Sendable unit, _ in reply(ResultBox(unit)) }
        }
    }

    @MainActor private static func chain(_ inserts: [Insert], rate: Double, onTrack: Bool) async throws -> [HostedEffect] {
        var result: [HostedEffect] = []
        for insert in inserts where !insert.isBypassed {
            if insert.plugin == ConvolutionInsert.component {
                // OfflineRender installs this processor at its saved position among the Audio Units.
                guard onTrack, ConvolutionInsert.media(of: insert) != nil else { throw Failure.invalidImpulse }
                continue
            }
            let (unit, clock, channels) = try await load(insert.plugin, state: insert.state, effect: true, rate: rate)
            result.append(HostedEffect(render: unit.renderBlock, sampleRate: rate, maximumFrames: EngineCore.maximumFrames,
                owner: unit, insert: insert.id, scheduleParameter: unit.scheduleParameterBlock,
                parameterRanges: HostedParameters.automatableRanges(unit.parameterTree), clock: clock, outputChannels: channels))
        }
        return result
    }

    @MainActor static func prepare(_ project: Project, rate: Double) async throws -> Self {
        var result = Self()
        for track in project.tracks {
            if track.kind == .instrument {
                switch track.instrument.device {
                case .unrecognized: throw Failure.missing(track.name)
                case .plugin:
                    guard let plugin = track.instrument.plugin else { throw Failure.missing(track.name) }
                    let (unit, clock, channels) = try await load(plugin, state: track.instrument.pluginState, effect: false, rate: rate)
                    result.instruments[track.id] = HostedUnit(render: unit.renderBlock, scheduleMIDI: unit.scheduleMIDIEventBlock,
                        sampleRate: rate, maximumFrames: EngineCore.maximumFrames, owner: unit,
                        scheduleParameter: unit.scheduleParameterBlock, parameterRanges: HostedParameters.automatableRanges(unit.parameterTree),
                        clock: clock, outputChannels: channels)
                default: break
                }
            }
            let loaded = try await chain(track.inserts, rate: rate, onTrack: true)
            if !loaded.isEmpty { result.effects[track.id] = loaded }
        }
        result.master = try await chain(project.masterInserts, rate: rate, onTrack: false)
        return result
    }

    func verifyRendered() throws {
        if instruments.values.contains(where: { $0.renderFailures != 0 }) ||
            effects.values.contains(where: { $0.contains(where: { $0.renderFailures != 0 }) }) ||
            master.contains(where: { $0.renderFailures != 0 }) { throw Failure.renderFailed }
    }
}
