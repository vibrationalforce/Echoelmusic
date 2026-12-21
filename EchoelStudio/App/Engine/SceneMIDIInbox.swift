import EchoelCore
import Synchronization

/// CoreMIDI writes from the input port's callback. The main actor drains presses in order.
final class SceneMIDIInbox: Sendable {
    struct Batch {
        let launches: [SceneID]
        let changed: Bool
        let learning: SceneID?
    }

    private struct State {
        var buttons = SceneMIDIButtons()
        var presses: [(button: SceneMIDIButtons.Button, scene: SceneID)] = []
        var changed = false
        var scheduled = false

        mutating func dropInvalidPresses() {
            let current = buttons
            presses.removeAll { current.scene(for: $0.button) != $0.scene }
        }
    }

    private let state = Mutex(State())

    func restore(_ bindings: [SceneMIDIButtons.Binding]) {
        state.withLock { $0.buttons = SceneMIDIButtons(bindings: bindings) }
    }

    func project(scenes: Set<SceneID>, parameters: Set<MIDIControl>) {
        state.withLock {
            $0.buttons.project(scenes: scenes, parameterControls: parameters)
            $0.dropInvalidPresses()
        }
    }

    func learn(_ scene: SceneID?) {
        state.withLock { $0.buttons.learn(scene) }
    }

    func forget(_ scene: SceneID) {
        state.withLock {
            $0.buttons.forget(scene)
            $0.dropInvalidPresses()
        }
    }

    func disconnect(_ source: Int32) {
        state.withLock {
            $0.buttons.disconnect(source)
            $0.presses.removeAll { $0.button.source == source }
        }
    }

    var isLearning: Bool { state.withLock { $0.buttons.learning != nil } }
    var bindings: [SceneMIDIButtons.Binding] { state.withLock { $0.buttons.bindings } }

    func followParameterLearn(_ button: SceneMIDIButtons.Button, normalized value: Double) {
        state.withLock { $0.buttons.followParameterLearn(button, normalized: value) }
    }

    func post(_ button: SceneMIDIButtons.Button, normalized value: Double) -> (consumed: Bool, schedule: Bool) {
        state.withLock {
            switch $0.buttons.receive(button, normalized: value) {
            case .pass: return (false, false)
            case .consumed: return (true, false)
            case .bound:
                $0.changed = true
                $0.dropInvalidPresses()
            case .launch(let scene):
                $0.presses.append((button, scene))
            }
            let schedule = !$0.scheduled
            $0.scheduled = true
            return (true, schedule)
        }
    }

    func take() -> Batch {
        state.withLock {
            let batch = Batch(launches: $0.presses.map(\.scene), changed: $0.changed, learning: $0.buttons.learning)
            $0.presses.removeAll(keepingCapacity: true)
            $0.changed = false
            $0.scheduled = false
            return batch
        }
    }
}
