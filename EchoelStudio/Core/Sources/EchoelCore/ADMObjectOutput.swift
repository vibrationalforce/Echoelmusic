/// What one ADM-OSC socket admitted, not a delivery receipt from the remote renderer.
/// Keep the position and gain independent: a full queue can split the pair.
public struct ADMObjectOutput: Sendable {
    private struct State: Sendable {
        var position: ADMObject?
        var gain: Float?
    }

    private var admitted: [Int: State] = [:]

    public init() {}

    /// Recompute every unsent value from the live song. Never replay a stale packet or
    /// silence an index that has since been reused. False means the local queue is full.
    public mutating func update(_ objects: [ADMObject], restate: Bool, send: (OSCMessage) -> Bool) {
        if restate {
            // Invalidate both leaves even for a frame interrupted before its last object.
            // Keep the indices so a subsequent removal still requests silence.
            admitted = admitted.mapValues { _ in State() }
        }

        // Retire missing indices first. No new index enters while a removal is pending,
        // so the table stays bounded by the largest song even through repeated edits.
        let current = Set(objects.map(\.index))
        for index in admitted.keys.sorted() where !current.contains(index) {
            guard send(OSCMessage("/adm/obj/\(index)/gain", [0])) else { return }
            admitted[index] = nil
        }

        for object in objects {
            let index = object.index
            if admitted[index]?.position?.hasSamePosition(as: object) != true {
                guard send(object.positionMessage) else { return }
                admitted[index, default: State()].position = object
            }
            if admitted[index]?.gain != object.gain {
                guard send(object.gainMessage) else { return }
                admitted[index, default: State()].gain = object.gain
            }
        }
    }
}
