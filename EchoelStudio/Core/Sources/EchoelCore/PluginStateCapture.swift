import Foundation

/// One attempt to capture a plugin's document settings. A changed value is ready for a
/// command, not a claim that the document or its file has accepted it. Every other outcome
/// leaves the last stored state in place. This is a control-side operation, never render work.
public enum PluginStateCapture: Equatable, Sendable {
    case unavailable
    case notSerializable
    case tooLarge(byteCount: Int)
    case unchanged
    case changed(Data)

    /// Whether the unit's settings were read. Only then can the unit be loaded again without
    /// losing what the musician set: every other outcome leaves the song with older settings or
    /// none, and a unit loaded from them would come back with those.
    public var wasRead: Bool {
        switch self {
        case .unchanged, .changed: true
        case .unavailable, .notSerializable, .tooLarge: false
        }
    }

    /// Reads settings only from the component the document currently names. During a
    /// replacement fade the host can still hold the previous unit in the same slot.
    /// Nil settings mean unavailable; an empty dictionary is a valid state.
    public static func evaluate(component: PluginComponent?, expected: PluginComponent,
                                stored: Data?, settings: () -> [String: Any]?) -> Self {
        guard component == expected, let propertyList = settings() else { return .unavailable }
        guard let data = try? PropertyListSerialization.data(fromPropertyList: propertyList,
                                                            format: .binary, options: 0) else {
            return .notSerializable
        }
        guard data.count <= PluginComponent.maximumStateBytes else {
            return .tooLarge(byteCount: data.count)
        }
        return data == stored || saysTheSame(data, as: stored) ? .unchanged : .changed(data)
    }

    /// A unit builds its settings anew each time it is asked, and a dictionary writes its keys in
    /// whatever order it holds them: equal settings can come as other bytes. So where the bytes
    /// differ, what they say is compared, and a unit nobody touched puts no undo step into the song.
    private static func saysTheSame(_ data: Data, as stored: Data?) -> Bool {
        guard let stored,
              let new = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let old = try? PropertyListSerialization.propertyList(from: stored, format: nil) as? [String: Any]
        else { return false }
        return NSDictionary(dictionary: new).isEqual(to: old)
    }
}
