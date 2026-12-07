/// Device-local buttons launch scenes by identity, including after a scene reorder.
public struct SceneMIDIButtons: Sendable {
    public struct Button: Hashable, Codable, Sendable {
        public let source: Int32
        public let control: MIDIControl

        public init(source: Int32, control: MIDIControl) {
            self.source = source
            self.control = control
        }

        // Preserve pedal releases, bank selection and RPN/NRPN messages, including MPE zone
        // setup and bend ranges, when a device sends its configuration during button learn.
        var canBind: Bool {
            guard control.isValid else { return false }
            switch control.number {
            case 0, 6, 32, 38, 64...69, 96...101, 120...127: return false
            default: return true
            }
        }
    }

    public struct Binding: Equatable, Codable, Sendable {
        public let button: Button
        public let scene: SceneID
    }

    public enum Event: Equatable, Sendable {
        case pass, consumed, bound, launch(SceneID)
    }

    public private(set) var bindings: [Binding]
    public private(set) var learning: SceneID?
    private var active: Set<SceneID> = []
    private var reserved: Set<MIDIControl> = []
    private var routes: [Button: SceneID] = [:]
    private var held: Set<Button> = []

    public init(bindings: [Binding] = []) {
        self.bindings = bindings.filter { $0.button.canBind }
    }

    public mutating func project(scenes: Set<SceneID>, parameterControls: Set<MIDIControl>) {
        guard active != scenes || reserved != parameterControls else { return }
        if let learning, !scenes.contains(learning) { self.learning = nil }
        active = scenes
        reserved = parameterControls
        rebuildRoutes()
    }

    private mutating func rebuildRoutes() {
        let old = routes
        routes.removeAll(keepingCapacity: true)
        for binding in bindings where active.contains(binding.scene) && !reserved.contains(binding.button.control) {
            routes[binding.button] = binding.scene
        }
        held = held.filter { old[$0] == routes[$0] && routes[$0] != nil }
    }

    public func scene(for button: Button) -> SceneID? { routes[button] }

    public mutating func learn(_ scene: SceneID?) {
        learning = scene.flatMap { active.contains($0) ? $0 : nil }
    }

    public mutating func forget(_ scene: SceneID) {
        bindings.removeAll { $0.scene == scene }
        if learning == scene { learning = nil }
        rebuildRoutes()
    }

    public mutating func disconnect(_ source: Int32) {
        held = held.filter { $0.source != source }
    }

    /// Parameter learn owns the event. Keep the physical switch state so holding it across a
    /// learn-mode change neither launches a scene twice nor swallows the next real press.
    public mutating func followParameterLearn(_ button: Button, normalized value: Double) {
        guard routes[button] != nil, (0...1).contains(value) else { return }
        if value >= 0.5 { held.insert(button) } else { held.remove(button) }
    }

    /// A momentary CC button presses at 64/127 and rearms below that threshold.
    public mutating func receive(_ button: Button, normalized value: Double) -> Event {
        guard (0...1).contains(value), button.canBind, !reserved.contains(button.control) else { return .pass }
        let pressed = value >= 0.5
        if let scene = learning {
            guard pressed else {
                held.remove(button)
                return routes[button] == nil ? .pass : .consumed
            }
            guard !held.contains(button) else { return .consumed }
            bindings.removeAll { $0.scene == scene || ($0.button == button && active.contains($0.scene)) }
            bindings.append(Binding(button: button, scene: scene))
            learning = nil
            rebuildRoutes()
            held.insert(button)
            return .bound
        }
        guard let scene = routes[button] else { return .pass }
        if !pressed {
            held.remove(button)
            return .consumed
        }
        return held.insert(button).inserted ? .launch(scene) : .consumed
    }
}
