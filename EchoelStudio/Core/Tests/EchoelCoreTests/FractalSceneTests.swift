import XCTest
@testable import EchoelCore

final class FractalSceneTests: XCTestCase {
    func testSceneRoundtripAndInvalidValues() throws {
        var s = FractalScene()
        s.form = .sponge; s.zoom = 3.125; s.yaw = -0.75; s.detail = 5
        XCTAssertEqual(try JSONDecoder().decode(FractalScene.self, from: JSONEncoder().encode(s)), s)
        s.zoom = .infinity; s.yaw = .nan; s.pitch = -999; s.power = 50; s.hue = .nan; s.detail = Int.max
        let c = s.clamped
        XCTAssertEqual(c.zoom, 0); XCTAssertEqual(c.yaw, 0.35); XCTAssertEqual(c.pitch, -1.35)
        XCTAssertEqual(c.power, 12); XCTAssertEqual(c.hue, 0.55); XCTAssertEqual(c.detail, 10)
    }

    func testEveryFormRendersDistinctBoundedFinitePixels() throws {
        var images = Set<Data>()
        for form in FractalForm.allCases {
            var s = FractalScene(); s.form = form
            let renderer = FractalRenderer.Prepared(s)
            var hits = 0, misses = 0
            for y in 0..<32 { for x in 0..<48 {
                let a = renderer.pixel(u:(Double(x)+0.5)/48,v:(Double(y)+0.5)/32,aspect:1.5)
                XCTAssertTrue((1...FractalRenderer.maxSteps).contains(a.steps))
                for c in 0..<3 { XCTAssertTrue((0...1).contains(a.rgb[c])) }
                if a.hit { hits += 1 } else { misses += 1 }
            }}
            XCTAssertGreaterThan(hits, 50, form.rawValue)
            XCTAssertGreaterThan(misses, 50, form.rawValue)
            let rgb = try XCTUnwrap(renderer.rgb8(width:48,height:32))
            XCTAssertEqual(rgb.count, 48*32*3)
            XCTAssertEqual(rgb, renderer.rgb8(width:48,height:32))
            images.insert(Data(rgb))
        }
        XCTAssertEqual(images.count, FractalForm.allCases.count)
    }

    func testBoundsForExtremeCameraAndMalformedCoordinates() {
        for form in FractalForm.allCases { for zoom in [0.0, 3.125, 6, .infinity] { for pitch in [-99.0, 0, 99] {
            var s = FractalScene(); s.form = form; s.zoom = zoom; s.pitch = pitch; s.detail = Int.max
            let r = FractalRenderer.Prepared(s)
            for u in [-1.0,0.5,2,.nan] { for v in [0.0,0.5,1,.infinity] {
                let p = r.pixel(u:u,v:v,aspect:.nan)
                XCTAssertTrue((1...FractalRenderer.maxSteps).contains(p.steps))
                for c in 0..<3 { XCTAssertTrue((0...1).contains(p.rgb[c])) }
            }}
            XCTAssertNil(r.rgb8(width:Int.max,height:2))
            XCTAssertNil(r.rgb8(width:0,height:2))
        }}}
    }

    func testSampleClockModulationAndStaleReset() {
        for rate in [44_100.0,48_000,96_000,192_000] {
            var d = FractalDrive()
            d.step(nil,at:0,rate:rate,still:false)
            for i in 1...100 {
                let t = Int64(rate*Double(i)/100)
                d.step(.init(sample:t,rate:rate,bass:1,mid:0.5,high:0.25),at:t,rate:rate,still:false)
            }
            XCTAssertEqual(d.bands.x,1-exp(-2.5),accuracy:1e-10)
            XCTAssertEqual(d.bands.y,d.bands.x/2,accuracy:1e-12)
            XCTAssertEqual(d.bands.z,d.bands.x/4,accuracy:1e-12)
            let s = d.modulate(FractalScene())
            XCTAssertGreaterThan(s.zoom,0); XCTAssertGreaterThan(s.yaw,0.35); XCTAssertGreaterThan(s.hue,0.55)
            let stale = FractalAudioFrame(sample:0,rate:rate,bass:1,mid:1,high:1)
            let old = d.bands.x
            d.step(stale,at:Int64(rate*1.1),rate:rate,still:false)
            XCTAssertLessThan(d.bands.x,old)
            d.step(nil,at:0,rate:rate,still:false)
            XCTAssertEqual(d.bands,.zero)
            d.step(.init(sample:1,rate:rate,bass:1,mid:1,high:1),at:1,rate:rate,still:true)
            XCTAssertEqual(d.bands,.zero)
        }
    }

    func testMalformedAndFutureInputCannotModulate() {
        var d = FractalDrive()
        d.step(nil,at:0,rate:48_000,still:false)
        d.step(.init(sample:9_000,rate:48_000,bass:1,mid:1,high:1),at:480,rate:48_000,still:false)
        XCTAssertEqual(d.bands,.zero)
        d.step(.init(sample:960,rate:48_000,bass:.nan,mid:.infinity,high:-1),at:960,rate:48_000,still:false)
        XCTAssertEqual(d.bands,.zero)
        d.step(nil,at:960,rate:.nan,still:false)
        XCTAssertEqual(d.bands,.zero)
    }
}
