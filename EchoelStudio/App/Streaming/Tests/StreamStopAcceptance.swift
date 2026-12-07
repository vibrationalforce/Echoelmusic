#if ECHOEL_MEDIA_ACCEPTANCE
import EchoelCore
import Foundation
import HaishinKit
import RTMPHaishinKit

/// Drives the production publisher through the library's own session factory. The dedicated
/// scheme never opens a socket. RTMPStream accepts the ordinary codec settings, while this
/// test controls when connect returns and when an already-closed session reports its drop.
enum StreamStopAcceptance {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    private actor Session: StreamSession {
        let readyState = AsyncStream<StreamSessionReadyState> { $0.finish() }
        let stream: any StreamConvertible = RTMPStream(connection: RTMPConnection())
        private(set) var connected = false
        private(set) var started = false
        private(set) var cancelled = false
        private var disconnected: (@Sendable () -> Void)?
        private let delayed: Bool

        init(delayed: Bool = false) { self.delayed = delayed }

        init(uri: URL, mode: StreamSessionMode, configuration: (any StreamSessionConfiguration)?) {
            delayed = false
        }

        func setMaxRetryCount(_ maxRetryCount: Int) {}
        func connect(_ disconnected: @Sendable @escaping () -> Void) async throws {
            self.disconnected = disconnected
            started = true
            if delayed {
                do { try await Task.sleep(for: .seconds(10)) }
                catch { cancelled = true; throw error }
            }
            connected = true
        }
        func close() { connected = false }
        func sendLateDrop() { disconnected?() }
    }

    private struct Factory: StreamSessionFactory, Sendable {
        let supportedProtocols: Set<String> = ["echoel-acceptance"]
        let sessions: [String: Session]
        func make(_ uri: URL, mode: StreamSessionMode, configuration: (any StreamSessionConfiguration)?) -> any StreamSession {
            sessions[uri.path] ?? Session()
        }
    }

    static func run() async throws {
        let interrupted = Session(delayed: true), old = Session(), replacement = Session()
        await StreamSessionBuilderFactory.shared.register(Factory(sessions: [
            "/retry": interrupted, "/old": old, "/replacement": replacement,
        ]))
        let target = StreamTarget(platform: .customRTMP)
        guard let base = URL(string: "echoel-acceptance://local.invalid") else {
            throw Failure("The in-process acceptance address is invalid.")
        }
        let first = StreamPublisher()
        let pending = Task { try await first.open(target, url: base.appendingPathComponent("retry")) }
        let limit = ContinuousClock.now + .seconds(5)
        while await !interrupted.started {
            guard ContinuousClock.now < limit else { throw Failure("The delayed connection did not start.") }
            try await Task.sleep(for: .milliseconds(10))
        }
        await first.closeAll()
        do {
            try await pending.value
            throw Failure("A stopped connection reported success.")
        } catch StreamPublisherError.stopped {}
        guard await interrupted.cancelled else { throw Failure("Stop left the library retry asleep.") }
        do {
            try await first.open(target, url: base.appendingPathComponent("old"))
            throw Failure("The retired publisher opened a new destination.")
        } catch StreamPublisherError.stopped {}

        let next = StreamPublisher()
        try await next.open(target, url: base.appendingPathComponent("old"))
        try await next.open(target, url: base.appendingPathComponent("replacement"))
        await interrupted.sendLateDrop()
        await old.sendLateDrop()
        // Both callbacks hop onto the publisher's actor. The preceding old-session close
        // should be its final report until the new session itself changes.
        try await Task.sleep(for: .milliseconds(150))
        guard await next.isOpen, await replacement.connected else { throw Failure("A late drop removed the new connection.") }
        await next.closeAll()
        guard await !replacement.connected else { throw Failure("Stop lost the new session's handle.") }
        var states: [StreamPublisher.State] = []
        for await (_, report) in next.updates { states.append(report.state) }
        guard states == [.connecting, .live, .closed, .connecting, .live, .closed] else {
            throw Failure("The publisher reported a stale or out-of-order session state.")
        }
    }
}
#endif
