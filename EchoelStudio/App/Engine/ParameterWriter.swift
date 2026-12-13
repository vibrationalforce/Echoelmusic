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
        if isWriting, engine.isPlaying, address != .tempo, let passed = write(address, value) { return passed }
        // A plugin parameter's value lives in the unit, not the song.
        if address.key.pluginParameter != nil {
            engine.plugins.setPosition(address, to: value)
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

    /// A control in a plugin's own interface moved. With writing armed and the transport
    /// running, the movement is written like any other; letting go ends the pass.
    func pluginMoved(_ address: ParameterAddress, to position: Double, phase: PluginHost.ParameterPhase) {
        switch phase {
        case .touch:
            written[address] = nil
        case .value:
            guard isWriting, engine.isPlaying else { return }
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
    /// new lane first holds the parameter's set value up to where writing began, so nothing
    /// before it changes.
    private func write(_ address: ParameterAddress, _ value: Double, group: String? = nil) -> Double? {
        let project = store.project
        let now = engine.playheadTick(in: project)
        guard let move = automationMove(address, value, in: project, at: now) else { return nil }
        do {
            try store.perform(move.command, coalescingKey: group ?? "automation.\(address)")
            written[address] = now
            return move.value
        } catch {
            return nil
        }
    }

    /// Build the edit without changing either the project or the gesture cursor.
    /// Two events on the same tick replace that tick, even after a transport wrap.
    private func automationMove(_ address: ParameterAddress, _ value: Double, in project: Project,
                                at now: Tick) -> (command: Command, value: Double)? {
        guard let descriptor = project.descriptor(for: address),
              let current = project.value(of: address) ?? engine.plugins.position(of: address) else { return nil }
        let clamped = Swift.min(Swift.max(value, descriptor.range.lowerBound), descriptor.range.upperBound)
        var points = project.automation(for: address)?.points ?? []
        if points.isEmpty {
            points.append(AutomationPoint(tick: 0, value: current))
            if now > 1 { points.append(AutomationPoint(tick: now - 1, value: current)) }
        }
        let last = Swift.min(written[address] ?? now - 1, now - 1)
        // Overwrite what the lane held between the previous point of this pass and now.
        points.removeAll { $0.tick > last && $0.tick <= now }
        let index = points.firstIndex { $0.tick > now } ?? points.count
        points.insert(AutomationPoint(tick: now, value: clamped), at: index)
        return (.setAutomation(address, points: points), clamped)
    }

    /// A pad sample has one clock reading and one atomic undo step. If either lane is
    /// full, write neither. Never fall back to changing the preset during a pass.
    func setAcousticMorph(_ track: TrackID, generation: Int, x: Double, y: Double) -> Bool {
        let project = store.project
        guard generation == store.documentGeneration, let instrument = project.track(track)?.instrument,
              instrument.device == .synth, instrument.value(.engine) == Double(SynthParameter.acousticEngineIndex),
              (0...1).contains(x), (0...1).contains(y) else { return false }
        let a = ParameterAddress(.track(track), SynthParameter.morphX.key)
        let b = ParameterAddress(.track(track), SynthParameter.morphY.key)
        let key = "acoustic.\(track)"
        do {
            if isWriting && engine.isPlaying {
                let now = engine.playheadTick(in: project)
                guard let first = automationMove(a, x, in: project, at: now),
                      let second = automationMove(b, y, in: project, at: now) else { return false }
                try store.perform([first.command, second.command], title: "Record Acoustic Morph", coalescingKey: key)
                written[a] = now
                written[b] = now
            } else {
                guard let first = Command.setParameter(a, to: x),
                      let second = Command.setParameter(b, to: y) else { return false }
                try store.perform([first, second], title: "Acoustic Morph XY", coalescingKey: key)
            }
            return true
        } catch {
            return false
        }
    }
}
