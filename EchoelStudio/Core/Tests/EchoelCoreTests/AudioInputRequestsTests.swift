import EchoelCore
import XCTest

final class AudioInputRequestsTests: XCTestCase {
    func testPermissionFollowsTheCurrentAudioArmAndDocument() throws {
        var song = Project()
        let first = TrackID(), second = TrackID()
        try Command.addTrack(id: first, name: "Mic", kind: .audio, index: nil).apply(to: &song)
        try Command.addTrack(id: second, name: "Line", kind: .audio, index: nil).apply(to: &song)
        var requests = AudioInputRequests()
        let old = requests.chooseArm(first, document: 1)
        let current = requests.chooseArm(second, document: 1)
        XCTAssertFalse(requests.stillNeeds(old, in: song, document: 1))
        XCTAssertTrue(requests.stillNeeds(current, in: song, document: 1))
        XCTAssertFalse(requests.stillNeeds(current, in: song, document: 2))
        try Command.removeTrack(second).apply(to: &song)
        XCTAssertFalse(requests.stillNeeds(current, in: song, document: 1))
    }

    func testTurningOffMonitoringAndClosingTheInputCancelOutstandingPermission() throws {
        var song = Project()
        let track = TrackID()
        try Command.addTrack(id: track, name: "Mic", kind: .audio, index: nil).apply(to: &song)
        var requests = AudioInputRequests()
        let monitor = requests.monitoring(document: 9)
        let arm = requests.chooseArm(track, document: 9)
        try Command.setMonitor(track, .input).apply(to: &song)
        XCTAssertTrue(requests.stillNeeds(monitor, in: song, document: 9))
        try Command.setMonitor(track, .off).apply(to: &song)
        XCTAssertFalse(requests.stillNeeds(monitor, in: song, document: 9))
        XCTAssertTrue(requests.stillNeeds(arm, in: song, document: 9))
        try Command.setMonitor(track, .input).apply(to: &song)
        requests.closeInput()
        XCTAssertFalse(requests.stillNeeds(arm, in: song, document: 9))
        XCTAssertFalse(requests.stillNeeds(monitor, in: song, document: 9))
    }
}
