/// A failed plug-in load is sticky for its component. Only an explicit bus-format
/// refusal is scoped to the granted sample rate, so returning to a compatible audio
/// route retries once without clearing a crash limit or a failed instantiation.
public struct PluginLoadFailure<Component: Equatable> {
    public let component: Component
    private let formatRate: Double?

    public init(component: Component, formatRate: Double? = nil) {
        self.component = component
        self.formatRate = formatRate
    }

    public func blocks(_ wanted: Component, at sampleRate: Double) -> Bool {
        guard component == wanted else { return false }
        return formatRate.map { $0 == sampleRate } ?? true
    }
}
