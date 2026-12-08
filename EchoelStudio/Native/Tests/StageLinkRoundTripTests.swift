#if ECHOEL_STAGE_LINK_TEST
import EchoelCore
import Foundation
@preconcurrency import MultipeerConnectivity
import XCTest

/// Exercises the production send, receive, file adoption and disconnect delegates with two real,
/// encrypted MCSession objects. Manual exchange of Apple's discovery records substitutes only
/// for the two humans choosing and accepting a device in the system UI.
final class StageLinkRoundTripTests: XCTestCase {
    @MainActor private final class Observed {
        var discovery: Data?
        var discoveryError: String?
        var connected = false
        var disconnected = false
        var state: StageMonitorSnapshot?
        var movie: StageMovieFile?
        var movieInfo: StageMovieTransfer?
        var problem: String?
        var reader: Task<Void, Never>?

        func read(_ link: StageMonitorLink) {
            reader = Task { [weak self] in
                for await event in link.events {
                    guard let self else { return }
                    switch event {
                    case .connected: connected = true
                    case .disconnected: disconnected = true
                    case .state(let update): state = update
                    case .movie(let info, let file): movieInfo = info; movie = file
                    case .problem(let info): problem = info
                    case .sentMovie: break
                    }
                }
            }
        }

        func discover(_ mine: MCSession, other: MCPeerID) {
            mine.nearbyConnectionData(forPeer: other) { [weak self] data, error in
                let reason = error?.localizedDescription
                Task { @MainActor in
                    self?.discovery = data
                    self?.discoveryError = reason
                }
            }
        }
    }

    @MainActor private func wait(seconds: Int = 8, until condition: () -> Bool) async throws -> Bool {
        let limit = ContinuousClock.now + .seconds(seconds)
        while !condition(), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(50)) }
        return condition()
    }

    @MainActor func testEncryptedSessionTransfersLiveStateAndExactReferenceMovieThenDisconnects() async throws {
        let studio = StageMonitorLink(role: .studio), tv = StageMonitorLink(role: .display)
        let sender = Observed(), display = Observed()
        defer { studio.stop(); tv.stop(); sender.reader?.cancel(); display.reader?.cancel() }
        sender.read(studio)
        display.read(tv)
        let left = studio.testSession, right = tv.testSession
        XCTAssertEqual(left.encryptionPreference, .required)
        XCTAssertEqual(right.encryptionPreference, .required)
        sender.discover(left, other: right.myPeerID)
        display.discover(right, other: left.myPeerID)
        _ = try await wait { (sender.discovery != nil && display.discovery != nil) ||
            sender.discoveryError != nil || display.discoveryError != nil }
        guard let a = sender.discovery, let b = display.discovery else {
            throw XCTSkip("This runner did not provide local MCSession discovery records. Studio: \(sender.discoveryError ?? "no answer"), TV: \(display.discoveryError ?? "no answer").")
        }
        left.connectPeer(right.myPeerID, withNearbyConnectionData: b)
        right.connectPeer(left.myPeerID, withNearbyConnectionData: a)
        let connected = try await wait(seconds: 15) { sender.connected && display.connected }
        guard connected else {
            if left.connectedPeers.isEmpty, right.connectedPeers.isEmpty {
                throw XCTSkip("The Apple runtime did not establish a route between its two local MCSession peers.")
            }
            XCTFail("The framework connected a peer but the production owner did not report both ends.")
            return
        }

        let song = Project(name: "Local stage test", tempo: 137)
        let state = StageMonitorSnapshot(session: studio.id, sequence: 1, project: song, tick: 5 * MusicalTime.ticksPerQuarter,
                                         bpm: 137, playing: true)
        try studio.send(state)
        let gotState = try await wait { display.state != nil }
        XCTAssertTrue(gotState)
        XCTAssertEqual(display.state, state)

        let source = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "StageReference", withExtension: "mp4"))
        let expected = try Data(contentsOf: source)
        let copy = StageMovieFile(StageMovieFile.privateURL())
        try FileManager.default.copyItem(at: source, to: copy.url)
        let transfer = try XCTUnwrap(StageMovieTransfer(session: studio.id, sequence: 1, bytes: expected.count))
        studio.send(copy, as: transfer)
        let delivered = try await wait(seconds: 15) { display.movie != nil || display.problem != nil || sender.problem != nil }
        XCTAssertTrue(delivered)
        XCTAssertNil(sender.problem)
        XCTAssertNil(display.problem)
        let received = try XCTUnwrap(display.movie)
        XCTAssertEqual(transfer, display.movieInfo)
        XCTAssertNotEqual(received.url, copy.url)
        XCTAssertEqual(try Data(contentsOf: received.url), expected)
        XCTAssertTrue(StageMovieFileFormat.accepts(received.url, bytes: expected.count))
        studio.stop()
        let lost = try await wait { display.disconnected }
        XCTAssertTrue(lost)
    }
}
#endif
