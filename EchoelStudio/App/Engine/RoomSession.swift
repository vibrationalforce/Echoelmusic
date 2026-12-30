import AVFoundation
import EchoelCore
import EchoelDSP
import Foundation

enum RoomMic: String, CaseIterable {
    case device = "Built-in mic"
    case external = "External mic"
    case calibrated = "Measurement mic"

    func accepts(_ port: AVAudioSession.Port) -> Bool {
        if self == .device { return port == .builtInMic }
        return port == .usbAudio || port == .lineIn || port == .headsetMic
    }
}

/// A profile exists only in this app session and is bound to the exact hardware output.
/// An interface can feed headphones, a mixer, a PA or a loopback. The musician confirms routing.
struct RoomOutput: Equatable {
    let uid: String
    let name: String
    let rate: Double
    let channels: Int

    @MainActor static var current: RoomOutput? {
        let session = AVAudioSession.sharedInstance()
        guard session.currentRoute.outputs.count == 1, let port = session.currentRoute.outputs.first,
              [.usbAudio, .lineOut, .headphones].contains(port.portType),
              !port.uid.isEmpty, session.outputNumberOfChannels >= 2 else { return nil }
        return RoomOutput(uid: port.uid, name: port.portName, rate: session.sampleRate,
                          channels: min(Track.outputChannelLimit, session.outputNumberOfChannels))
    }
}

struct RoomProfile {
    let output: RoomOutput
    let cuts: [Int: [RoomCut]]
}

struct RoomConnection: Equatable {
    let output: RoomOutput
    let inputUID: String
    let inputName: String
    let channels: Int

    @MainActor static func current(for mic: RoomMic) -> Self? {
        let session = AVAudioSession.sharedInstance()
        guard session.category == .playAndRecord, session.mode == .measurement,
              let output = RoomOutput.current, session.currentRoute.inputs.count == 1,
              let port = session.currentRoute.inputs.first, mic.accepts(port.portType),
              session.inputNumberOfChannels > 0 else { return nil }
        return RoomConnection(output: output, inputUID: port.uid, inputName: port.portName,
                              channels: min(Track.inputChannelLimit, session.inputNumberOfChannels))
    }
}
