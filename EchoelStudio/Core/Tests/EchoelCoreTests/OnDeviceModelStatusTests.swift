import XCTest
@testable import EchoelCore

/// Why the on-device language model cannot answer is told in words, one reason each.
final class OnDeviceModelStatusTests: XCTestCase {
    func testOnlyAvailableCountsAsAvailable() {
        XCTAssertTrue(OnDeviceModelStatus.available.isAvailable)
        for status in OnDeviceModelStatus.allCases where status != .available {
            XCTAssertFalse(status.isAvailable, "\(status)")
        }
    }

    func testMissingFrameworkIsNotAnOutdatedOperatingSystem() {
        XCTAssertFalse(OnDeviceModelStatus.frameworkAbsent.isAvailable)
        XCTAssertNotEqual(OnDeviceModelStatus.frameworkAbsent.sentence, OnDeviceModelStatus.systemTooOld.sentence)
        XCTAssertTrue(OnDeviceModelStatus.frameworkAbsent.sentence.contains("This build"))
    }

    func testEveryReasonHasItsOwnSentenceAndNoneNamesACase() {
        let sentences = OnDeviceModelStatus.allCases.map(\.sentence)
        XCTAssertEqual(Set(sentences).count, sentences.count, "two reasons read the same")
        // Every sentence against every case name, in any letter case: "available" hides inside
        // "unavailable", and a sentence may name a reason other than its own.
        let names = OnDeviceModelStatus.allCases.map { String(describing: $0).lowercased() }
        for sentence in sentences {
            XCTAssertTrue(sentence.hasSuffix("."), sentence)
            for name in names {
                XCTAssertFalse(sentence.lowercased().contains(name), "a Swift case name is spoken: \(sentence)")
            }
        }
    }

    func testResourceLimitsAreIndependentAndRecoveryKeepsPlatformRestrictions() {
        let ready = OnDeviceModelStatus.available
        XCTAssertEqual(ready.withResources(audioBusy: false, powerSaving: false, tooHot: false, memoryWarning: false), ready)
        XCTAssertEqual(ready.withResources(audioBusy: true, powerSaving: true, tooHot: true, memoryWarning: true), .audioPriority)
        XCTAssertEqual(ready.withResources(audioBusy: false, powerSaving: false, tooHot: true, memoryWarning: false), .thermalLimit)
        XCTAssertEqual(ready.withResources(audioBusy: false, powerSaving: true, tooHot: false, memoryWarning: false), .powerLimit)
        XCTAssertEqual(ready.withResources(audioBusy: false, powerSaving: false, tooHot: false, memoryWarning: true), .memoryLimit)
        for status in OnDeviceModelStatus.allCases where !status.isAvailable {
            XCTAssertEqual(status.withResources(audioBusy: false, powerSaving: false, tooHot: false, memoryWarning: false), status)
        }
    }

    @MainActor
    func testBlockedRequestsNeverStartOrRetryAndNextExplicitRequestMayRun() async throws {
        var calls = 0
        for reason in OnDeviceModelStatus.allCases where !reason.isAvailable {
            do {
                _ = try await OnDeviceModelStatus.run(check: { reason }) { calls += 1; return 42 }
                XCTFail("Blocked request reached the model")
            } catch { XCTAssertEqual(error as? OnDeviceModelStatus, reason) }
        }
        XCTAssertEqual(calls, 0)
        let result = try await OnDeviceModelStatus.run(check: { .available }) { calls += 1; return 42 }
        XCTAssertEqual(result, 42)
        XCTAssertEqual(calls, 1)
    }

    @MainActor
    func testRecordingCancelsPendingWorkAndDiscardsItsLateResult() async {
        var recording = false
        var sawCancellation = false
        do {
            _ = try await OnDeviceModelStatus.run(check: { recording ? .audioPriority : .available }) {
                recording = true
                do { try await Task.sleep(for: .seconds(2)) } catch { sawCancellation = Task.isCancelled }
                return "late"
            }
            XCTFail("Pending model response escaped the recording guard")
        } catch { XCTAssertEqual(error as? OnDeviceModelStatus, .audioPriority) }
        XCTAssertTrue(sawCancellation)
    }

    @MainActor
    func testExpiredRequestCannotStartOrReturnALateAnswer() async {
        var calls = 0
        do {
            _ = try await OnDeviceModelStatus.run(check: { .available }, limit: .zero) {
                calls += 1
                return "should not start"
            }
            XCTFail("Expired request succeeded")
        } catch { XCTAssertEqual(error as? OnDeviceModelStatus, .responseTimeout) }
        XCTAssertEqual(calls, 0)
        do {
            _ = try await OnDeviceModelStatus.run(check: { .available }, limit: .milliseconds(25)) {
                try? await Task.sleep(for: .seconds(1))
                return "late"
            }
            XCTFail("Time limit ignored")
        } catch { XCTAssertEqual(error as? OnDeviceModelStatus, .responseTimeout) }
    }

    @MainActor
    func testResourceChangeTakesPriorityOverAnImmediateAdapterError() async {
        enum Failure: Error { case noAnswer }
        for reason in [OnDeviceModelStatus.audioPriority, .thermalLimit, .powerLimit, .memoryLimit] {
            var status = OnDeviceModelStatus.available
            do {
                _ = try await OnDeviceModelStatus.run(check: { status }) { () throws -> String in
                    status = reason
                    throw Failure.noAnswer
                }
                XCTFail("Interrupted operation succeeded")
            } catch { XCTAssertEqual(error as? OnDeviceModelStatus, reason) }
        }
        do {
            _ = try await OnDeviceModelStatus.run(check: { .available }) { () throws -> String in
                throw Failure.noAnswer
            }
            XCTFail("Missing adapter error")
        } catch { XCTAssertTrue(error is Failure) }
    }

    @MainActor
    func testImmediatePressureAtDeliveryAndUserCancellationBothDiscardResults() async {
        var status = OnDeviceModelStatus.available
        do {
            _ = try await OnDeviceModelStatus.run(check: { status }) {
                status = .thermalLimit
                return "stale"
            }
            XCTFail("Returned a stale response")
        } catch { XCTAssertEqual(error as? OnDeviceModelStatus, .thermalLimit) }
        let work = Task { @MainActor in
            try await OnDeviceModelStatus.run(check: { .available }) {
                try? await Task.sleep(for: .seconds(1))
                return "cancelled"
            }
        }
        work.cancel()
        do { _ = try await work.value; XCTFail("Cancellation ignored") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
}
