import Foundation
import XCTest
@testable import EchoelCore

final class VoiceActivationTests: XCTestCase {
    func testOneFinalRequestForEachExplicitGesture() {
        var gate = VoiceActivation()
        XCTAssertEqual(gate.receive("Hey Echoel, Renderlast", final: true), .ignored)
        XCTAssertTrue(gate.begin(.wake))
        XCTAssertEqual(gate.receive("Hey Echoel, Renderlast", final: false), .pending)
        XCTAssertEqual(gate.receive("  HEY,   Echoel, Renderlast.  ", final: true), .request("Renderlast."))
        XCTAssertEqual(gate.receive("Hey Echoel, Spur 1 stumm", final: true), .ignored)
        XCTAssertTrue(gate.begin(.direct))
        XCTAssertEqual(gate.receive("Render load", final: true), .request("Render load"))
        XCTAssertTrue(gate.begin(.wake))
        gate.cancel()
        XCTAssertEqual(gate.receive("Hey Echoel, Renderlast", final: true), .ignored)
    }

    func testRejectsMissingEmbeddedRepeatedOrAmbiguousAddresses() {
        var gate = VoiceActivation()
        for text in ["", "Hey Echoel", "Hey Echoel.", "Renderlast", "Hey Echoelx Renderlast",
                     "Hey Echoel:Renderlast", "Somebody said Hey Echoel Renderlast", "Hey Echoel\nRenderlast",
                     "Hey Echoel, Hey Echoel, Renderlast", "Hey Echoel, Stopp und Drums",
                     "Hey Echoel, Renderlast\u{202e}", String(repeating: " ", count: 2048) + "Hey Echoel Renderlast"] {
            XCTAssertTrue(gate.begin(.wake))
            XCTAssertEqual(gate.receive(text, final: true), .ignored, text)
            XCTAssertEqual(gate.receive("Hey Echoel Renderlast", final: true), .ignored)
        }
    }

    func testCancellationAlwaysWinsEvenDuringEnrollmentAndOnPartialText() {
        var gate = VoiceActivation()
        for phrase in ["Stopp!", "stop", "Abbrechen.", "CANCEL", "Hey Echoel, Stop."] {
            for mode in [VoiceActivation.Mode.direct, .wake, .learn] {
                XCTAssertTrue(gate.begin(mode))
                XCTAssertEqual(gate.receive(phrase, final: false), .cancelled)
                XCTAssertEqual(gate.receive("Hey Echoel Renderlast", final: true), .ignored)
            }
        }
        XCTAssertEqual(gate.count, 0)
        XCTAssertTrue(gate.begin(.wake))
        XCTAssertEqual(gate.receive("Hey Echoel Stopper", final: false), .pending)
        XCTAssertEqual(gate.receive("Abbrechen", final: true), .cancelled)
    }

    func testNoProfileOrSilentInputCannotAuthorizeOrLearnAnyRequest() {
        var gate = VoiceActivation()
        XCTAssertFalse(gate.begin(.filtered))
        XCTAssertEqual(gate.receive("Hey Echoel Renderlast", final: true), .ignored)
        for text in ["Hey Echoel Renderlast", "Hey Echoel", "Echoel"] {
            XCTAssertTrue(gate.begin(.learn))
            gate.append([Float](repeating: 0, count: 48_000), sampleRate: 48_000)
            XCTAssertEqual(gate.receive(text, final: true), .ignored)
            XCTAssertEqual(gate.count, 0)
        }
        XCTAssertFalse(gate.begin(.filtered))
        gate.forget()
        XCTAssertTrue(gate.begin(.direct))
        gate.append([0.25, 0.1, .nan, .infinity], sampleRate: 48_000)
        let measured = FieldFrame(level: 0.75, pulse: 0.3, breath: 0.45)
        let local = gate.localField(measured)
        XCTAssertEqual(local.level, 0.5)
        XCTAssertEqual(measured.level, 0.75)
        XCTAssertEqual(local.pulse, 0.3)
        XCTAssertEqual(local.breath, 0.45)
        XCTAssertNil(gate.localField(FieldFrame()).breath)
        XCTAssertNil(gate.localField(FieldFrame()).pulse)
        gate.cancel()
        XCTAssertEqual(gate.localField(measured).level, 0)
    }

    func testAcceptedVoiceUsesTheExistingRevocableMixerPreview() async throws {
        try await MainActor.run {
            let original = Project(tracks: [Track(name: "Drums", kind: .instrument)])
            let store = ProjectStore(project: original)
            var gate = VoiceActivation()
            XCTAssertTrue(gate.begin(.wake))
            guard case .request(let command) = gate.receive("Hey Echoel, Spur eins stumm", final: true),
                  case .review(let preview) = try VoiceReview.quick(command, in: store, hasHum: false) else {
                return XCTFail("Expected a mixer preview.")
            }
            XCTAssertEqual(store.project, original)
            preview.cancel()
            XCTAssertThrowsError(try preview.apply(to: store))
            XCTAssertEqual(store.project, original)
            XCTAssertFalse(store.canUndo)
        }
    }
}

extension VoiceSimilarityTests {
    func testFilterRequiresThreeGesturesAndConsumesEachSampleExactlyOnce() {
        var gate = VoiceActivation()
        for number in 1...3 {
            XCTAssertTrue(gate.begin(.learn))
            gate.append(vowel(), sampleRate: 48_000)
            XCTAssertEqual(gate.receive("Hey Echoel", final: false), .pending)
            XCTAssertEqual(gate.count, number - 1)
            XCTAssertEqual(gate.receive("Hey Echoel", final: true), .learned)
            XCTAssertEqual(gate.receive("Hey Echoel", final: true), .ignored)
            XCTAssertEqual(gate.count, number)
            XCTAssertFalse(gate.begin(.direct))
            XCTAssertFalse(gate.begin(.wake))
        }
        XCTAssertFalse(gate.begin(.learn))
        XCTAssertTrue(gate.begin(.filtered))
        gate.append(vowel(), sampleRate: 48_000)
        XCTAssertEqual(gate.receive("Renderlast", final: true), .ignored)
        XCTAssertTrue(gate.begin(.filtered))
        gate.append(vowel(210), sampleRate: 48_000)
        XCTAssertEqual(gate.receive("Hey Echoel, Renderlast", final: true), .mismatch)
        XCTAssertTrue(gate.begin(.filtered))
        gate.append(vowel(142), sampleRate: 48_000)
        XCTAssertEqual(gate.receive("Hey Echoel, Renderlast", final: true), .request("Renderlast"))
        XCTAssertTrue(gate.begin(.filtered))
        XCTAssertEqual(gate.receive("Hey Echoel, Renderlast", final: true), .mismatch)
        XCTAssertTrue(gate.begin(.filtered))
        gate.append(vowel(), sampleRate: 48_000)
        gate.forget()
        XCTAssertEqual(gate.receive("Hey Echoel, Renderlast", final: true), .ignored)
        XCTAssertFalse(gate.begin(.filtered))
        XCTAssertEqual(gate.count, 0)
        XCTAssertTrue(gate.begin(.direct))
    }
}
