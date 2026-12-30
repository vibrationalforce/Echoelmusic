import Observation

/// Whether the on-device language model can answer, and if not, why. Portable on purpose: the app's
/// one adapter (`App/Agent/OnDeviceModel.swift`) maps the platform's availability into it, and every
/// screen that offers the model decides by it. A device can be eligible while an active task
/// temporarily needs the resources. Only the user's next request can start a new session.
public enum OnDeviceModelStatus: Equatable, Sendable, CaseIterable, Error {
    case available
    case deviceNotEligible
    case intelligenceTurnedOff
    case modelNotReady
    case systemTooOld
    case frameworkAbsent
    case otherReason
    case audioPriority
    case thermalLimit
    case powerLimit
    case memoryLimit
    case responseTimeout

    public var isAvailable: Bool { self == .available }

    public var sentence: String {
        switch self {
        case .available: "The on-device language model is ready."
        case .deviceNotEligible: "This device cannot run the on-device language model."
        case .intelligenceTurnedOff: "The on-device language model needs Apple Intelligence, which is turned off in Settings."
        case .modelNotReady: "The on-device language model is still being prepared. Try again later."
        case .systemTooOld: "The on-device language model needs a newer system version."
        case .frameworkAbsent: "This build does not include the on-device language model."
        case .otherReason: "The on-device language model cannot answer right now."
        case .audioPriority: "Playback, recording and media work take priority. Try again when they finish."
        case .thermalLimit: "Let this device cool before trying the language model again."
        case .powerLimit: "The language model pauses in Low Power Mode."
        case .memoryLimit: "This device is short of memory. Try again later."
        case .responseTimeout: "The language model took too long to answer."
        }
    }

    public func withResources(audioBusy: Bool, powerSaving: Bool, tooHot: Bool, memoryWarning: Bool) -> Self {
        guard isAvailable else { return self }
        if audioBusy { return .audioPriority }
        if tooHot { return .thermalLimit }
        if memoryWarning { return .memoryLimit }
        if powerSaving { return .powerLimit }
        return self
    }

    public typealias Check = @MainActor @Sendable () -> OnDeviceModelStatus

    /// Only watch during inference. A cancelled model may finish, but its result must never reach a preview.
    /// What the check reads of an `@Observable` controller stops the model as soon as it changes, and
    /// everything else is looked at every 250 ms.
    @MainActor
    public static func run<Output: Sendable>(
        check: @escaping Check, limit: Duration = .seconds(30),
        operation: @escaping @MainActor @Sendable () async throws -> Output
    ) async throws -> Output {
        let deadline = ContinuousClock.now.advanced(by: min(limit, .seconds(30)))
        let watch = RequestWatch(check)
        let verify: @MainActor @Sendable () throws -> Void = {
            try Task.checkCancellation()
            let current = watch.look()
            guard current.isAvailable else { throw current }
            guard ContinuousClock.now < deadline else { throw Self.responseTimeout }
        }
        let start: @MainActor @Sendable () async throws -> Output = {
            try verify()
            do {
                return try await operation()
            } catch {
                // A failed adapter may otherwise trigger a fallback between resource checks.
                try verify()
                throw error
            }
        }
        try Task.checkCancellation()
        watch.follow()
        let reasons = watch.reasons
        let response = try await withThrowingTaskGroup(of: Output.self) { group in
            defer { group.cancelAll() }
            group.addTask { try await start() }
            group.addTask {
                for await reason in reasons { throw reason }
                throw CancellationError()
            }
            group.addTask {
                while true {
                    let next = ContinuousClock.now.advanced(by: .milliseconds(250))
                    try await Task.sleep(until: min(next, deadline), clock: .continuous)
                    try await verify()
                }
            }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
        try verify()
        return response
    }
}

/// What the app's audio and files do now, as its one adapter reads it (`App/Agent/OnDeviceModel.swift`).
/// Audio goes first, so whoever computes on this device's models asks here before it starts and
/// while it runs.
public struct StudioActivity: Equatable, Sendable {
    /// Something is heard or about to be: the song, a key, a tail, a file listened to.
    public var sounds = false
    /// A take, a live set, a spoken request or a stream runs.
    public var records = false
    /// The song's package is read or written.
    public var files = false
    /// A track's input is open. It stays open after the take, in silence, until the mixer closes it.
    public var inputOpen = false
    /// The audio engine could not start and waits for Restart Audio.
    public var stalled = false

    public init() {}

    /// Speech recognition and image generation wait for work that ends, by itself or with Stop. An
    /// input left open is none: it stays so for hours, and nothing is heard or recorded there.
    public var runs: Bool { sounds || records || files }
    /// The language model also leaves an open input and a stalled engine alone.
    public var keepsTheModelAway: Bool { runs || inputOpen || stalled }
}

/// What one request has seen. Playback that starts and stops between two looks leaves no flag behind,
/// so a change of an observed flag asks for a look in a main-actor job of its own, and the first
/// reason to stop stays until the request ends. That look waits its turn: a flag taken back in the
/// same job, or in one already waiting, is not seen, so what counts even when it is over needs a
/// trace of its own, as `OnDeviceModel.check` has for the files. Nothing here runs on the audio thread.
@MainActor
final class RequestWatch {
    /// The first reason to stop, once.
    let reasons: AsyncStream<OnDeviceModelStatus>
    private let found: AsyncStream<OnDeviceModelStatus>.Continuation
    private let check: OnDeviceModelStatus.Check
    private var reason: OnDeviceModelStatus?

    init(_ check: @escaping OnDeviceModelStatus.Check) {
        self.check = check
        (reasons, found) = AsyncStream.makeStream(of: OnDeviceModelStatus.self)
    }

    func look() -> OnDeviceModelStatus {
        keep(check())
        return reason ?? .available
    }

    /// Looks now and once more after the next change. One registration at a time: the timed looks
    /// add none, and a finished request leaves one that finds nobody.
    func follow() {
        keep(withObservationTracking { check() } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.follow() }
        })
    }

    private func keep(_ status: OnDeviceModelStatus) {
        guard reason == nil, !status.isAvailable else { return }
        reason = status
        found.yield(status)
    }
}
