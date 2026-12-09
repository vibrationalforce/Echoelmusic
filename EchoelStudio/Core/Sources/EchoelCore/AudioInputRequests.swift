/// The reason for a microphone permission request can disappear while the system sheet is open.
public struct AudioInputRequests: Sendable {
    public struct Request: Sendable {
        fileprivate let document: Int
        fileprivate let close: UInt64
        fileprivate let arm: UInt64
        fileprivate let track: TrackID?
    }

    private var arm: UInt64 = 0
    private var close: UInt64 = 0

    public init() {}

    public mutating func chooseArm(_ track: TrackID, document: Int) -> Request {
        arm &+= 1
        return Request(document: document, close: close, arm: arm, track: track)
    }

    public func monitoring(document: Int) -> Request {
        Request(document: document, close: close, arm: arm, track: nil)
    }

    public mutating func closeInput() { close &+= 1 }

    public func isCurrent(_ request: Request, document: Int) -> Bool {
        request.document == document && request.close == close && (request.track == nil || request.arm == arm)
    }

    public func stillNeeds(_ request: Request, in project: Project, document: Int) -> Bool {
        guard isCurrent(request, document: document) else { return false }
        if let track = request.track {
            return project.track(track)?.kind == .audio
        }
        return project.tracks.contains { $0.kind == .audio && $0.monitor == .input }
    }
}
