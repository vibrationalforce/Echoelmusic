import Foundation
import XCTest
@testable import EchoelCore

final class FractalShotTests: XCTestCase {
    private func render(_ settings: FractalShot, rows: Int = 7) throws -> Data {
        var film = try XCTUnwrap(FractalFilm(settings, width: 40, height: 30))
        while !film.finished {
            guard film.advance(rows: rows) else { throw CancellationError() }
        }
        let bytes = try XCTUnwrap(film.rgb8())
        XCTAssertEqual(bytes.count, 40 * 30 * 3)
        return Data(bytes)
    }

    func testPauseAndResumeDoNotRepeatOrOmitSamples() throws {
        var shot = FractalShot.preset(.tide)
        shot.samples = 4
        shot.aperture = 0.1
        shot.bounce = true
        var f = try XCTUnwrap(FractalFilm(shot, width: 40, height: 30))
        XCTAssertFalse(f.advance(rows: 0))
        XCTAssertTrue(f.advance(rows: 31))
        let paused = f
        XCTAssertEqual(paused.completedRows, 31)
        XCTAssertEqual(paused.totalRows, 120)
        XCTAssertNil(paused.rgb8())
        XCTAssertTrue(f.advance(rows: Int.max))
        XCTAssertTrue(f.finished)
        XCTAssertEqual(Data(try XCTUnwrap(f.rgb8())), try render(shot, rows: 1))
        XCTAssertNil(paused.rgb8())
    }

    func testAllThreeLooksAndEachOperationChangeRenderedPixels() throws {
        var results = Set<Data>()
        for look in FractalShot.Look.allCases {
            let frame = try render(.preset(look))
            results.insert(frame)
            XCTAssertGreaterThan(Set(frame).count, 70)
        }
        XCTAssertEqual(results.count, 3)
        let plain = try render(FractalShot())
        for op in FractalShot.Operation.allCases {
            var shot = FractalShot()
            shot.enabled = [op]
            XCTAssertNotEqual(try render(shot), plain, op.rawValue)
            shot.enabled.remove(op)
            XCTAssertEqual(try render(shot), plain)
        }
    }

    func testOrderMattersAndEdgeMovesAreNoOps() throws {
        var shot = FractalShot.preset(.prism)
        let original = shot
        shot.move(.mirror, earlier: true)
        shot.move(.fold, earlier: false)
        XCTAssertEqual(shot, original)
        shot.move(.roll, earlier: true)
        XCTAssertNotEqual(try render(shot), try render(original))
        shot.move(.roll, earlier: false)
        XCTAssertEqual(shot, original)
    }

    func testOpticsAndLightingAffectTheImage() throws {
        var shot = FractalShot.preset(.tide)
        shot.samples = 4
        let plain = try render(shot)
        let edits: [(inout FractalShot) -> Void] = [
            { $0.lens = .fisheye }, { $0.fieldOfView = 76 }, { $0.bounce = true },
            { $0.rim = 0 }, { $0.haze = 0.9 }, { $0.occlusion = 0 }, { $0.exposure = -1 },
            { $0.steps = 32 }, { $0.aperture = 0.22 }
        ]
        for (number, edit) in edits.enumerated() {
            var changed = shot
            edit(&changed)
            XCTAssertNotEqual(try render(changed), plain, "edit \(number)")
        }
        shot.aperture = 0.2
        let near = try render(shot)
        shot.focus = 6
        XCTAssertNotEqual(try render(shot), near)
        shot.samples = 1
        let preview = try render(shot)
        shot.aperture = 0
        XCTAssertEqual(try render(shot), preview)
    }

    func testFocusOnCentreUsesSurfaceDepthAndPreservesDistanceOnMiss() throws {
        var shot = FractalShot()
        shot.focus = 6.5
        shot.samples = 4
        shot.aperture = 0.2
        let before = try render(shot)
        XCTAssertTrue(shot.focusOnCentre())
        XCTAssertTrue((2...3.8).contains(shot.focus))
        XCTAssertNotEqual(try render(shot), before)
        shot.scene.form = .sponge
        shot.scene.yaw = 0
        shot.scene.pitch = 0
        let saved = shot.focus
        XCTAssertFalse(shot.focusOnCentre())
        XCTAssertEqual(shot.focus, saved)
    }

    func testDenoiseAffectsMultisampleOnlyAndHandlesOnePixel() throws {
        var shot = FractalShot.preset(.ember)
        let draft = try render(shot)
        shot.denoise = false
        XCTAssertEqual(try render(shot), draft)
        shot.samples = 4
        let raw = try render(shot)
        shot.denoise = true
        let smooth = try render(shot)
        func variation(_ pixels: Data) -> Int {
            var sum = 0
            for i in 3..<pixels.count where i % 120 >= 3 {
                sum += abs(Int(pixels[i]) - Int(pixels[i - 3]))
            }
            return sum
        }
        XCTAssertLessThan(variation(smooth), variation(raw))
        var single = try XCTUnwrap(FractalFilm(shot, width: 1, height: 1))
        XCTAssertTrue(single.advance(rows: 4))
        XCTAssertEqual(single.rgb8()?.count, 3)
    }

    @MainActor
    func testCancelledWorkerNeverCompletesOrEmitsAFrame() async {
        let task = Task.detached { () -> Bool in
            guard var partial = FractalFilm(.preset(.tide), width: 3, height: 2),
                  partial.advance(rows: 1) else { return false }
            var completed = partial
            guard completed.advance(rows: 1), completed.rgb8() != nil else { return false }
            withUnsafeCurrentTask { $0?.cancel() }
            return !partial.advance(rows: 1) && partial.completedRows == 1
                && partial.rgb8() == nil && completed.rgb8() == nil
        }
        let stopped = await task.value
        XCTAssertTrue(stopped)
    }

    func testRecallAndLegacyLocalScene() throws {
        var scene = FractalScene()
        scene.power = 4.25
        scene.yaw = 5.3
        let old = try JSONEncoder().encode(scene)
        let migrated = FractalShot.restored(current: Data("broken".utf8), previous: old)
        XCTAssertEqual(migrated.scene.power, scene.power)
        XCTAssertEqual(migrated.scene.yaw, 5.3 - 2 * .pi, accuracy: 1e-10)
        XCTAssertEqual(tan(migrated.fieldOfView * .pi / 360), 0.48, accuracy: 1e-10)
        let shot = FractalShot.preset(.ember)
        let current = try JSONEncoder().encode(shot)
        XCTAssertEqual(FractalShot.restored(current: current, previous: old), shot)
        XCTAssertEqual(FractalShot.restored(current: Data(count: 8200), previous: old), migrated)
    }

    func testBoundsForInvalidInputs() throws {
        var shot = FractalShot()
        shot.enabled = Set(FractalShot.Operation.allCases)
        shot.order = [.fold, .fold, .fold, .fold]
        shot.steps = Int.max
        shot.samples = Int.max
        shot.fieldOfView = .infinity
        shot.roll = .nan
        shot.twist = -.infinity
        shot.mirror = .nan
        shot.focus = .nan
        shot.aperture = .nan
        shot.haze = .nan
        shot.exposure = 1e20
        XCTAssertEqual(shot.checked.order, FractalShot.Operation.allCases)
        XCTAssertEqual(shot.checked.samples, 1)
        XCTAssertEqual(shot.checked.steps, 160)
        XCTAssertEqual(shot.checked, shot.checked.checked)
        XCTAssertNil(FractalFilm(shot, width: Int.max, height: 1))
        XCTAssertNil(FractalFilm(shot, width: 0, height: 1))
        XCTAssertNil(FractalFilm(shot, width: 1, height: 385))
        XCTAssertEqual(try render(shot), try render(shot.checked))
    }
}
