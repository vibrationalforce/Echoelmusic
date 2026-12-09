import EchoelBodySignals
import EchoelStageProtocols
import Foundation

// Bluetooth Heart Rate Measurement 0x2A37, contact detected, 75 BPM, two 800.78 ms intervals.
let bytes: [UInt8] = [0x16, 75, 0x34, 0x03, 0x34, 0x03]
guard let sample = HeartRateMeasurement(bytes) else { fatalError("Invalid reference measurement") }
precondition(sample.contact == .detected && sample.beatsPerMinute == 75)
precondition(sample.rrIntervalsMilliseconds == [800.78125, 800.78125])
precondition(HeartRateMeasurement([0x14, 75, 0x34, 0x03]) == nil)

// Encode reference packets in memory. The application using the package owns the network connection.
let levels: [UInt8] = [0, 32, 64, 127]
let dmx = ArtDMXPacket.packet(universe: 2, sequence: 1, channels: levels)
let sacn = E131Packet.packet(universe: 2, sequence: 1, cid: Array(0..<16), channels: levels)
let osc = OSCPacket.message(address: "/show/level", floats: [0.5])
precondition(Array(dmx.suffix(4)) == levels)
precondition(Array(sacn[E131Packet.firstSlotOffset..<(E131Packet.firstSlotOffset + 4)]) == levels)
let report = """
BPM \(sample.beatsPerMinute), RR \(sample.rrIntervalsMilliseconds) ms
ArtDMX \(dmx.count) bytes, E1.31 \(sacn.count) bytes, OSC \(osc.count) bytes
"""

try FileHandle.standardOutput.write(contentsOf: Data((report + "\n").utf8))

if let path = CommandLine.arguments.dropFirst().first {
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    for (name, data) in [("artdmx", dmx), ("e131", sacn), ("osc", osc)] {
        try data.write(to: directory.appendingPathComponent(name + ".bin"))
    }
}
