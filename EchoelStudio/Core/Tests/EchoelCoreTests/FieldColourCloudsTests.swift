import XCTest
@testable import EchoelCore

final class FieldColourCloudsTests: XCTestCase {
    private func input(_ partials: [(Double, Double)]) -> FieldColourClouds.Input {
        var frequencies = SIMD8<Double>(repeating: 0), amplitudes = SIMD8<Double>(repeating: 0)
        for (index, pair) in partials.prefix(8).enumerated() {
            frequencies[index] = pair.0
            amplitudes[index] = pair.1
        }
        return .init(frequencies: frequencies, amplitudes: amplitudes, count: partials.count)
    }

    func testOctaveEquivalenceAndChordSeparation() {
        let root = FieldColourClouds.referenceHz
        let a = FieldColourClouds.targets(input([(root, 0.3)]))
        let b = FieldColourClouds.targets(input([(4 * root, 0.3)]))
        for i in 0..<12 { XCTAssertEqual(a[i], b[i], accuracy: 1e-9) }
        let chord = FieldColourClouds.targets(input([(root, 0.3), (root * pow(2, 4.0 / 12), 0.3), (root * pow(2, 7.0 / 12), 0.3)]))
        XCTAssertGreaterThan(chord[0], 0.5)
        XCTAssertGreaterThan(chord[4], 0.5)
        XCTAssertGreaterThan(chord[7], 0.5)
        XCTAssertEqual(chord[2], 0, accuracy: 1e-9)
    }

    func testContinuousSeamAndInvalidInput() {
        let root = FieldColourClouds.referenceHz
        let near = FieldColourClouds.targets(input([(root * pow(2, 11.5 / 12), 0.5)]))
        XCTAssertEqual(near[11], near[0], accuracy: 1e-9)
        XCTAssertGreaterThan(near[0], 0.5)
        XCTAssertEqual(FieldColourClouds.targets(input([(.nan, 1), (440, .infinity), (-440, 1), (440, -1), (440, 1e-8)])), .zero)
    }

    func testTimeBasedResponseAndSilence() {
        let signal = input([(440, 0.5), (660, 0.3)])
        var a = FieldColourClouds(), b = FieldColourClouds()
        var x = FieldColourClouds.Shown(), y = FieldColourClouds.Shown()
        for _ in 0..<60 { x = a.step(signal, after: 1.0 / 60, still: false) }
        for _ in 0..<30 { y = b.step(signal, after: 1.0 / 30, still: false) }
        for i in 0..<12 { XCTAssertEqual(x.weights[i], y.weights[i], accuracy: 1e-6) }
        XCTAssertGreaterThan(x.weights.max(), 0.15)
        for _ in 0..<240 { x = a.step(.silence, after: 1.0 / 60, still: false) }
        XCTAssertLessThan(x.weights.max(), 1e-6)
        let bad = a.step(signal, after: .nan, still: false)
        XCTAssertEqual(x, bad)
    }

    func testActualColourAtDifferentSoundPositions() {
        let root = FieldColourClouds.referenceHz
        var motion = FieldColourClouds()
        var shown = FieldColourClouds.Shown()
        let chord = input([(root, 0.5), (root * pow(2, 7.0 / 12), 0.5)])
        for _ in 0..<180 { shown = motion.step(chord, after: 1.0 / 60, still: false) }
        let c = FieldColourClouds.centres[0], g = FieldColourClouds.centres[7]
        let a = FieldColourClouds.colour(u: c.x + 0.5, v: c.y + 0.5, aspect: 1, shown: shown)
        let b = FieldColourClouds.colour(u: g.x + 0.5, v: g.y + 0.5, aspect: 1, shown: shown)
        XCTAssertGreaterThan(a.peak, 0.2)
        XCTAssertGreaterThan(b.peak, 0.2)
        XCTAssertGreaterThan(abs(a.red - b.red) + abs(a.green - b.green) + abs(a.blue - b.blue), 0.1)
    }

    func testStandaloneCloudLightAndRedFractionUnderAdversarialInput() {
        // Independent, quantized sRGB round trip, sampled across aspect ratios and fixed pixels.
        // This is a CPU scene test, not a certificate for a GPU/composite/display.
        let framesPerSecond = 60
        for aspect in [0.5625, 1.0, 1.7778, 2.4] {
            var motion = FieldColourClouds()
            let pixels = (0..<49).map { (Double($0 % 7) / 6, Double($0 / 7) / 6) }
            var series = Array(repeating: [Double](), count: pixels.count)
            for frame in 0..<(framesPerSecond * 9) {
                let root = FieldColourClouds.referenceHz
                let chord = (0..<8).map { i in (root * pow(2, Double((frame * 7 + i * 5) % 12) / 12), 1.0) }
                let signal = frame % 12 < 6 ? input(chord) : .silence
                let shown = motion.step(signal, after: 1.0 / Double(framesPerSecond), still: false)
                for (i, p) in pixels.enumerated() {
                    let rgb = FieldColourClouds.colour(u: p.0, v: p.1, aspect: aspect, shown: shown)
                    let encoded = rgb.encoded
                    let q = ToneLight.RGB(encodedRed: (encoded.red * 255).rounded() / 255,
                                          green: (encoded.green * 255).rounded() / 255,
                                          blue: (encoded.blue * 255).rounded() / 255)
                    let total = q.red + q.green + q.blue
                    if total > 0.02 { XCTAssertLessThan(q.red / total, 0.8) }
                    series[i].append(q.luminance)
                }
            }
            for values in series {
                var low = values[0], high = values[0], direction = 0, transitions: [Int] = []
                for (i, value) in values.enumerated() {
                    if direction >= 0 {
                        high = max(high, value)
                        if high - value >= 0.1 { direction = -1; low = value; transitions.append(i) }
                    }
                    if direction <= 0 {
                        low = min(low, value)
                        if value - low >= 0.1 { direction = 1; high = value; transitions.append(i) }
                    }
                }
                for start in 0..<values.count {
                    XCTAssertLessThanOrEqual(transitions.filter { $0 >= start && $0 < start + framesPerSecond }.count, 6)
                }
            }
        }
    }
}
