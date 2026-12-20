import CoreMIDI
import Darwin
import EchoelCore
import EchoelEngine
import Foundation
import Observation
import Synchronization

/// One opt-in endpoint for one local clock sender. Never forwards notes, record,
/// device controls or audio. A new endpoint has a new inbox, including after a quick toggle.
@MainActor
@Observable
final class LinkClockBridge {
    static let shared = LinkClockBridge()
    static let port = "Echoelmusic Clock In"
    private(set) var listening = false
    private(set) var issue: String?
    @ObservationIgnored private var client = MIDIClientRef()
    @ObservationIgnored private var destination = MIDIEndpointRef()
    @ObservationIgnored private weak var owner: MIDIInput?
    @ObservationIgnored private var current: ClockBuffer?

    func open(_ input: MIDIInput) {
        guard owner == nil, !input.usesLocalClock else { return }
        issue = nil
        input.setLocalClock(true)
        guard input.usesLocalClock else {
            issue = "Stop playback and choose Off for the previous clock first."
            return
        }
        owner = input
        let made = MIDIClientCreateWithBlock("Echoelmusic Clock Bridge" as CFString, &client) { @Sendable _ in }
        guard made == noErr else { return fail(made) }
        let buffer = ClockBuffer()
        current = buffer
        let result = MIDIDestinationCreateWithProtocol(client, Self.port as CFString, ._1_0, &destination) {
            @Sendable [weak self] list, _ in
            guard buffer.accept(list) else { return }
            Task { @MainActor in self?.deliver(buffer) }
        }
        guard result == noErr else { return fail(result) }
        listening = true
    }

    private func fail(_ result: OSStatus) {
        close()
        issue = "Cannot open the local clock port (\(result))."
    }

    private func deliver(_ buffer: ClockBuffer) {
        guard current === buffer else { return }
        guard let owner, owner.usesLocalClock else { return close() }
        guard let batch = buffer.take() else {
            close()
            issue = "Too much MIDI at once. Check that only one app sends clock, then reconnect."
            return
        }
        owner.receiveLocalClock(batch)
    }

    func close() {
        current = nil
        if destination != 0 { MIDIEndpointDispose(destination); destination = 0 }
        if client != 0 { MIDIClientDispose(client); client = 0 }
        listening = false
        if owner?.usesLocalClock == true { owner?.setLocalClock(false) }
        owner = nil
    }
}

/// A bounded queue on the MIDI delivery thread. Only one main actor task is pending.
private final class ClockBuffer: Sendable {
    private struct Storage: Sendable {
        var waiting: [ClockInbox.Message] = []
        var overflow = false
        var scheduled = false
    }
    private let box = Mutex(Storage())

    func accept(_ list: UnsafePointer<MIDIEventList>) -> Bool {
        box.withLock { state in
            for packet in list.unsafeSequence() {
                let stamp = packet.pointee.timeStamp
                let time = stamp == 0 ? mach_absolute_time() : stamp
                let words = MIDIEventPacket.WordCollection(packet)
                var i = words.startIndex
                while i < words.endIndex {
                    let word = words[i]
                    if LinkClockGrid.accepts(word) {
                        guard state.waiting.count < 128 else {
                            state.overflow = true
                            let wake = !state.scheduled
                            state.scheduled = true
                            return wake
                        }
                        state.waiting.append(.init(status: UInt8(truncatingIfNeeded: word >> 16),
                                                   data1: UInt8((word >> 8) & 127),
                                                   data2: UInt8(word & 127), hostTime: time))
                    }
                    i = words.index(i, offsetBy: UMP.wordCount(messageType: word >> 28),
                                    limitedBy: words.endIndex) ?? words.endIndex
                }
            }
            guard !state.scheduled, !state.waiting.isEmpty else { return false }
            state.scheduled = true
            return true
        }
    }

    func take() -> [ClockInbox.Message]? {
        box.withLock { state in
            defer { state = Storage() }
            return state.overflow ? nil : state.waiting
        }
    }
}
