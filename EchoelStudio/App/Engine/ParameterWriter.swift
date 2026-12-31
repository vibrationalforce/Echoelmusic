import EchoelCore
import Observation

/// The one path a control's movement takes into the song. Normally it sets the parameter; with
/// automation writing armed and the transport running it writes the movement into the
/// parameter's lane at the playhead instead, overwriting what the lane held where the control
/// passed. Faders, pan controls, value fields and MIDI-learned controllers all go through here.
@MainActor
@Observable
final class ParameterWriter {
    /// Automation write is armed (the "A" button in the transport).
    private(set) var isWriting = false

    @ObservationIgnored private let store: ProjectStore
    @ObservationIgnored private let engine: AudioEngine
    /// Per parameter, the last tick this gesture wrote.
    @ObservationIgnored private var written: [ParameterAddress: Tick] = [:]

    init(store: ProjectStore, engine: AudioEngine) {
        self.store = store
        self.engine = engine
    }

    func setWriting(_ on: Bool) {
        isWriting = on
        endGesture()
    }

    /// A control moved to `normalized` (0…1) of its travel. Returns the value written into the
    /// lane when the move went there, nil when it set the parameter: during a pass the song's own
    /// value does not change, so the control shows this one under the finger (audit 2026-10-23).
    /// The value lands on the grid its field shows (`ParameterDescriptor.movedValue`), so what is
    /// read is every digit there is (2026-11-27).
    @discardableResult
    func set(_ address: ParameterAddress, normalized: Double, gesture: Bool) -> Double? {
        guard let descriptor = store.project.descriptor(for: address) else { return nil }
        return set(address, to: descriptor.movedValue(forNormalized: normalized), coalescingKey: gesture ? "parameter.\(address)" : nil)
    }

    /// Double-tap: back to the parameter's default.
    func reset(_ address: ParameterAddress) {
        guard let descriptor = store.project.descriptor(for: address) else { return }
        set(address, to: descriptor.defaultValue, coalescingKey: nil)
        endGesture()
    }

    /// As `set(_:normalized:gesture:)`, by value.
    @discardableResult
    func set(_ address: ParameterAddress, to value: Double, coalescingKey: String?) -> Double? {
        // Project controls have no automation lanes. For track and master controls, a refused
        // write (for instance a full lane) must never change the underlying mix or plugin.
        if isWriting, engine.isPlaying, address.owner != .project {
            return write(address, value, continuous: coalescingKey != nil)
        }
        // A plugin parameter's value lives in the unit, not the song.
        if address.key.pluginParameter != nil {
            engine.plugins.setPosition(address, to: value)
            engine.plugins.noteHandMove(address)
            return nil
        }
        guard let command = Command.setParameter(address, to: value) else { return nil }
        try? store.perform(command, coalescingKey: coalescingKey)
        return nil
    }

    /// One edit of several insert controls, including when a running take writes their lanes.
    func setGroup(_ moves: [(ParameterAddress, Double)], in slot: PluginHost.Slot, title: String) {
        endGesture()
        defer { endGesture() }
        if isWriting, engine.isPlaying {
            for (address, position) in moves { _ = write(address, position, group: title) }
        } else {
            guard engine.plugins.store(into: store, only: slot) else { return }
            for (address, position) in moves { engine.plugins.setPosition(address, to: position) }
            _ = engine.plugins.store(into: store, only: slot, title: title)
        }
    }

    /// Echoel's own effects keep their values in the unit, not the song. `holdUnit` before a move by hand gives the song
    /// what the unit held, `keepUnit` after it the new sound as one undo step, as the XY pad does. While a pass
    /// writes the lane, the lane is the edit and the song keeps its state.
    func holdUnit(of address: ParameterAddress) {
        guard let slot = unitSlot(address) else { return }
        engine.plugins.store(into: store, only: slot)
    }

    func keepUnit(of address: ParameterAddress, title: String) {
        guard let slot = unitSlot(address) else { return }
        engine.plugins.store(into: store, only: slot, title: title)
    }

    /// One value set at once by a tap, a step, a menu or the number pad: one undo step of its own.
    func setUnit(_ address: ParameterAddress, normalized: Double, title: String) {
        guard case .insert(let insert) = address.key.pluginParameter?.unit else { return }
        setGroup([(address, normalized)], in: .insert(insert), title: title)
    }

    private func unitSlot(_ address: ParameterAddress) -> PluginHost.Slot? {
        guard !(isWriting && engine.isPlaying), case .insert(let insert) = address.key.pluginParameter?.unit else { return nil }
        return .insert(insert)
    }

    /// A control in a plugin's own interface moved. With writing armed and the transport
    /// running, the movement is written like any other; letting go ends the pass.
    func pluginMoved(_ address: ParameterAddress, to position: Double, phase: PluginHost.ParameterPhase) {
        switch phase {
        case .touch:
            written[address] = nil
        case .value:
            guard isWriting, engine.isPlaying else {
                engine.plugins.noteHandMove(address, reported: true)
                return
            }
            _ = write(address, position)
        case .release:
            written[address] = nil
            store.endGesture()
        }
    }

    /// The control was let go: the next movement starts a new undo step and a new pass.
    func endGesture() {
        written = [:]
        store.endGesture()
    }

    /// Writes one point at the playhead and returns its value, nil when nothing was written. A
    /// new lane first holds the parameter's set value up to where writing began, and a lane that
    /// has points holds what it played there, so nothing before the first movement changes.
    private func write(_ address: ParameterAddress, _ value: Double, group: String? = nil,
                       continuous: Bool = true) -> Double? {
        let project = store.project
        guard let descriptor = project.descriptor(for: address),
              let current = project.value(of: address) ?? engine.plugins.position(of: address) else { return nil }
        let now = engine.playheadTick(in: project)
        let clamped = Swift.min(Swift.max(value, descriptor.range.lowerBound), descriptor.range.upperBound)
        let lane = project.automation(for: address) ?? AutomationLane(target: address, points: [])
        // A typed value, reset or VoiceOver step never sweeps points between separate touches.
        let points = lane.pointsRecording(clamped, at: now, after: continuous ? written[address] : nil,
                                          initialValue: current, stepped: descriptor.taper == .stepped,
                                          turning: project.turnsShortWay(address))
        let key = group ?? "automation.\(address)"
        do {
            try store.perform(.setAutomation(address, points: points), coalescingKey: continuous ? key : nil)
            written[address] = continuous ? now : nil
            return clamped
        } catch {
            written[address] = nil
            return nil
        }
    }
}
