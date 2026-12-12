import Foundation
import XCTest
@testable import EchoelKernels

final class LoopmakerTests: XCTestCase {
    typealias K = LoopmakerKernel
    let rate = 24_000.0

    func unit(_ x: Float = 0, _ y: Float = 0) -> K {
        let k = K(sampleRate: rate, maximumFrames: 256)
        k.setParameter(K.Control.trigger.rawValue, 1)
        k.setParameter(K.Control.keySource.rawValue, 0)
        k.setParameter(K.Control.x.rawValue, x)
        k.setParameter(K.Control.y.rawValue, y)
        return k
    }

    func audio(_ k: K, _ frames: Int, block: Int = 256) -> [Float] {
        var l = [Float](repeating: 0, count: frames)
        var r = l
        l.withUnsafeMutableBufferPointer { left in
            r.withUnsafeMutableBufferPointer { right in
                guard let leftStart = left.baseAddress, let rightStart = right.baseAddress else {
                    return XCTFail("Missing loop test buffer")
                }
                for i in stride(from: 0, to: frames, by: block) {
                    k.render(frames: min(block, frames-i), left: leftStart + i, right: rightStart + i, gain: 1)
                }
            }
        }
        XCTAssertTrue(zip(l,r).allSatisfy { $0.isFinite && $1.isFinite && abs($0) <= 1 && abs($1) <= 1 })
        return l
    }
    func play(_ k: K) { k.follow(tempo: 120, beat: 0, moving: true) }
    func delta(_ a: [Float], _ b: [Float]) -> Float { zip(a,b).map { abs($0-$1) }.max() ?? 0 }

    func testDefaultPlaysOnlyMyPhraseAndRespectsRests() {
        let k = K(sampleRate: rate, maximumFrames: 256)
        play(k)
        XCTAssertEqual(audio(k,12_000),[Float](repeating:0,count:12_000))
        k.receive(status:0x90,65,108)
        XCTAssertGreaterThan(try XCTUnwrap(audio(k,12_000).map(abs).max()),0.01)
        k.receive(status:0x80,65,0)
        _ = audio(k,48_000)
        XCTAssertLessThan(try XCTUnwrap(audio(k,12_000).map(abs).max()),0.00005)
    }

    func testManualKeyKeepsNoteOffAfterRetuningAndPadChangesOnlySound() {
        let a = K(sampleRate: rate, maximumFrames: 128), b = K(sampleRate: rate, maximumFrames: 128)
        a.setParameter(K.Control.keySource.rawValue,0)
        // D minor maps D-sharp to D. The host can supply D itself in the other instance.
        a.receive(status:0x91,63,100); b.receive(status:0x91,62,100)
        XCTAssertEqual(audio(a,4000),audio(b,4000))
        a.setParameter(K.Control.x.rawValue,1); a.setParameter(K.Control.y.rawValue,1)
        XCTAssertGreaterThan(delta(audio(a,4000),audio(b,4000)),0.01)
        a.setParameter(K.Control.root.rawValue,8)
        a.receive(status:0x81,63,0); _ = audio(a,48_000)
        XCTAssertLessThan(try XCTUnwrap(audio(a,6000).map(abs).max()),0.00005)
    }

    func testWorldsAndGridAreAudible() {
        var renders: [[Float]] = []
        for (x,y): (Float,Float) in [(0,0),(1,0),(0,1),(1,1),(0.5,0.5)] {
            let k = unit(x,y); play(k)
            let result = audio(k, 96_000)
            XCTAssertGreaterThan(try XCTUnwrap(result.map(abs).max()), 0.01)
            for previous in renders { XCTAssertGreaterThan(delta(previous,result),0.015) }
            renders.append(result)
        }
        let k = unit(1,1); play(k)
        XCTAssertLessThan(delta(audio(k,96_000,block:37),renders[3]),0.0002)
    }

    func testHostInvertedTriadChoosesKeyAndManualIgnoresIt() {
        let host = unit(), manual = unit(), other = unit()
        host.setParameter(K.Control.keySource.rawValue,1)
        manual.setParameter(K.Control.root.rawValue,4)
        manual.setParameter(K.Control.scale.rawValue,1)
        for k in [host,manual,other] {
            play(k)
            // E major in first inversion: G#, B, E.
            for note: UInt8 in [56,59,64] { k.receive(status:0x90,note,90) }
        }
        let expected = audio(manual,24_000), actual = audio(host,24_000)
        XCTAssertEqual(expected,actual)
        XCTAssertGreaterThan(delta(expected,audio(other,24_000)),0.02)
    }

    func testSingleNoteManualFallbackAndTranspose() {
        let follow = unit(), manual = unit()
        follow.setParameter(K.Control.keySource.rawValue,1)
        for k in [follow,manual] { play(k) }
        XCTAssertEqual(audio(follow,6400),audio(manual,6400))
        follow.receive(status:0x90,69,100)
        manual.setParameter(K.Control.root.rawValue,9)
        XCTAssertEqual(audio(follow,50_000),audio(manual,50_000))
    }

    func testNoteTriggerAndStop() {
        let k = unit(1,1)
        k.setParameter(K.Control.trigger.rawValue,2)
        play(k)
        XCTAssertEqual(audio(k,320),[Float](repeating:0,count:320))
        k.receive(status:0x92,64,100)
        XCTAssertGreaterThan(try XCTUnwrap(audio(k,1000).map(abs).max()),0.01)
        k.receive(status:0x92,64,0)
        XCTAssertEqual(audio(k,320),[Float](repeating:0,count:320))
        k.setParameter(K.Control.trigger.rawValue,1)
        play(k); _ = audio(k,750)
        k.follow(tempo:120,beat:0.032,moving:false)
        XCTAssertEqual(audio(k,320),[Float](repeating:0,count:320))
    }

    func testOptionalPulseExpiresWithoutChangingTimingOrSettings() {
        let dry = unit(1,1), wet = unit(1,1)
        wet.setParameter(K.Control.pulse.rawValue,1)
        for k in [dry,wet] { play(k); k.receive(status:0xB2,74,95) }
        let a = audio(dry,120_000), b = audio(wet,120_000)
        XCTAssertGreaterThan(delta(Array(a.prefix(24_000)),Array(b.prefix(24_000))),0.005)
        XCTAssertLessThan(delta(Array(a.suffix(4_000)),Array(b.suffix(4_000))),0.00002)
        XCTAssertEqual(K.parameters.map(\.identifier).filter { $0.contains("pulse") },["loop_pulse"])
    }

    func testTempoSeekAndStateBounds() {
        let first = unit(1,1), seek = unit(1,1)
        first.follow(tempo:120, beat:0, moving:true)
        seek.follow(tempo:120, beat:2.5, moving:true)
        XCTAssertGreaterThan(delta(audio(first,16_000),audio(seek,16_000)),0.01)
        let slow = unit(1,1), fast = unit(1,1)
        slow.follow(tempo:60,beat:0,moving:true)
        fast.follow(tempo:120,beat:0,moving:true)
        XCTAssertGreaterThan(delta(audio(slow,12_000),audio(fast,12_000)),0.01)
        for (index,row) in K.parameters.enumerated() {
            first.setParameter(index,.greatestFiniteMagnitude)
            first.setParameter(index,.nan)
            XCTAssertEqual(first.parameter(index),Float(row.range.upperBound))
        }
        first.follow(tempo:.infinity,beat:.nan,moving:true)
        _ = audio(first,2048)
    }
}
