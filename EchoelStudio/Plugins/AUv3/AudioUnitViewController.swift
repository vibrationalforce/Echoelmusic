import AudioToolbox
import EchoelCore
import EchoelHost
import EchoelKernels
import Foundation

/// The principal class of the one Echoel extension (`com.echoelmusic.app.auv3`). It carries every
/// Echoel Audio Unit; the host's component description says which one to make.
final class AudioUnitViewController: PluginViewController {
    nonisolated override class func makeUnit(_ componentDescription: AudioComponentDescription) throws -> any EchoelPluginUnit {
        let component = PluginComponent(type: componentDescription.componentType,
                                        subtype: componentDescription.componentSubType,
                                        manufacturer: componentDescription.componentManufacturer, name: "", manufacturerName: "")
        switch component {
        case OwnPlugin.synth.component, OwnPlugin.legacyBodyVibe.component:
            return try InstrumentAudioUnit(kernel: SynthKernel.self, title: OwnPlugin.synth.component.name,
                                           componentDescription: componentDescription)
        case OwnPlugin.loopmaker.component:
            return try InstrumentAudioUnit(kernel: LoopmakerKernel.self, title: OwnPlugin.loopmaker.component.name,
                help: "Play your own notes or loop a MIDI clip in your host. Choose a pattern under Play to generate notes. In pattern mode, Host MIDI follows a root note or a major or minor triad. For pulse colour, enable Pulse input and route normalized heart rate to CC 74.",
                componentDescription: componentDescription)
        case OwnPlugin.drums.component:
            return try InstrumentAudioUnit(
                kernel: DrumKernel.self, title: OwnPlugin.drums.component.name,
                help: DrumNoteMap.line,
                componentDescription: componentDescription)
        case OwnPlugin.sampler.component:
            return try InstrumentAudioUnit(
                kernel: SamplerKernel.self, title: OwnPlugin.sampler.component.name,
                help: "Set Root Key to the note the sample was recorded at; every other key transposes it.",
                componentDescription: componentDescription)
        default:
            guard StandardEffect(extensionComponent: component) != nil else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioUnitErr_InvalidPropertyValue))
            }
            return try StandardEffectUnit(componentDescription: componentDescription, options: [])
        }
    }
}

extension StandardEffectUnit: EchoelPluginUnit {
    var title: String { effect.extensionComponent.name }
    /// The effects are free in other hosts as in Echoel.
    var needsPurchase: Bool { false }
}
