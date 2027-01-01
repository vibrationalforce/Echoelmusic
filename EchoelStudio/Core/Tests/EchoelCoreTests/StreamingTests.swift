import Foundation
import XCTest
@testable import EchoelCore

final class StreamingTests: XCTestCase {
    /// Every preset names a transport, and where it names a server, that server speaks it and
    /// takes a key to become a full address.
    func testEveryPresetWithAServerBuildsAnAddressInItsOwnTransport() throws {
        for platform in StreamPlatform.offered {
            XCTAssertFalse(platform.title.isEmpty)
            XCTAssertFalse(platform.whereToFind.isEmpty)
            guard let server = platform.defaultServer else { continue }
            let target = StreamTarget(platform: platform)
            XCTAssertEqual(target.server, server)
            XCTAssertEqual(target.transport, platform.transport, platform.title)
            let url = try target.publishURL(key: "abc123")
            XCTAssertEqual(url.scheme, platform.transport.rawValue)
            XCTAssertEqual(url.lastPathComponent, "abc123", platform.title)
        }
    }

    func testTheKeyBecomesTheRTMPStreamName() throws {
        let youtube = StreamTarget(platform: .youtube)
        XCTAssertEqual(try youtube.publishURL(key: "  xxxx-yyyy-zzzz  ").absoluteString,
                       "rtmps://a.rtmps.youtube.com/live2/xxxx-yyyy-zzzz")
        let slashed = StreamTarget(platform: .customRTMP, server: "rtmp://relay.local:1935/live///")
        XCTAssertEqual(try slashed.publishURL(key: "stage").absoluteString, "rtmp://relay.local:1935/live/stage")
    }

    /// Facebook's keys carry a query; it reaches the server as part of the stream name.
    func testAKeyWithAQueryKeepsIt() throws {
        let url = try StreamTarget(platform: .facebook).publishURL(key: "FB-1-2?s_bl=1&s_ps=1")
        XCTAssertEqual(url.host, "live-api-s.facebook.com")
        XCTAssertEqual(url.pathComponents.filter { $0 != "/" }, ["rtmp", "FB-1-2"])
        XCTAssertEqual(url.query, "s_bl=1&s_ps=1")
    }

    /// SRT was removed from Studio v1 (2026-11-04: its library brought OpenSSL). A destination an
    /// earlier build stored as Custom SRT still decodes — the device's list survives — but it is
    /// never offered again and refuses to connect with a reason that names the way out.
    func testAStoredSRTDestinationDecodesAndIsRefusedAsRemoved() throws {
        let stored = Data(#"""
            {"id":"6F1B0C8A-1D2E-4F3A-9B8C-7D6E5F4A3B2C","name":"Relay","platform":"customSRT",
             "server":"srt://relay.local:8890","format":"landscape",
             "quality":{"videoKbps":4500,"audioKbps":128},"isEnabled":true}
            """#.utf8)
        let target = try JSONDecoder().decode(StreamTarget.self, from: stored)
        XCTAssertEqual(target.platform, .customSRT)
        XCTAssertThrowsError(try target.publishURL(key: "stage")) { error in
            XCTAssertEqual(error as? StreamTarget.AddressError, .srtRemoved)
        }
        XCTAssertThrowsError(try target.publishURL(key: "")) { error in
            XCTAssertEqual(error as? StreamTarget.AddressError, .srtRemoved, "with or without a key")
        }
        XCTAssertFalse(StreamPlatform.offered.contains(.customSRT), "a new destination is never SRT")
        XCTAssertEqual(StreamPlatform.offered.count, StreamPlatform.allCases.count - 1)
        XCTAssertTrue(StreamTarget.AddressError.srtRemoved.explanation.contains("RTMP"),
                      "the refusal names the transport that still works")
    }

    /// An srt:// address typed into an RTMP destination says SRT is gone, not just "wrong scheme".
    func testAnSRTAddressOnAnRTMPDestinationIsRefusedAsRemoved() {
        for server in ["srt://example.com:9000", "SRT://example.com:9000?streamid=x"] {
            XCTAssertThrowsError(try StreamTarget(platform: .customRTMP, server: server).publishURL(key: "k")) { error in
                XCTAssertEqual(error as? StreamTarget.AddressError, .srtRemoved, server)
            }
        }
    }

    func testABadAddressSaysWhatToChange() {
        func refusal(_ target: StreamTarget, key: String) -> StreamTarget.AddressError? {
            do {
                _ = try target.publishURL(key: key)
                return nil
            } catch let failure as StreamTarget.AddressError {
                return failure
            } catch {
                return nil
            }
        }
        XCTAssertEqual(refusal(StreamTarget(platform: .instagram), key: "k"), .noServer,
                       "Instagram hands out its server per live, so the preset has none")
        XCTAssertEqual(refusal(StreamTarget(platform: .customRTMP, server: "https://example.com/live"), key: "k"),
                       .wrongScheme("https"))
        XCTAssertEqual(refusal(StreamTarget(platform: .customRTMP, server: "ftp://example.com/live"), key: "k"),
                       .wrongScheme("ftp"))
        XCTAssertEqual(refusal(StreamTarget(platform: .customSRT, server: "rtmp://example.com/live"), key: "k"),
                       .srtRemoved, "a stored SRT destination is refused whatever its server says")
        XCTAssertEqual(refusal(StreamTarget(platform: .customRTMP, server: "rtmp:///live"), key: "k"), .noHost)
        XCTAssertEqual(refusal(StreamTarget(platform: .youtube), key: "   "), .noKey)
        XCTAssertEqual(refusal(StreamTarget(platform: .youtube), key: "two words"), .badKey)
        XCTAssertEqual(refusal(StreamTarget(platform: .youtube), key: "a#b"), .badKey)
        XCTAssertEqual(refusal(StreamTarget(platform: .customRTMP, server: "rtmp://h/live"), key: ""), .noStreamName,
                       "an app without a stream name is refused before connecting")
        for each in [StreamTarget.AddressError.noServer, .notAnAddress, .wrongScheme(""), .noHost, .noKey, .badKey,
                     .noStreamName, .srtRemoved] {
            XCTAssertFalse(each.explanation.isEmpty)
        }
    }

    /// Twitch starts on its TLS ingest, so the key never crosses the network in plain text; the
    /// address carries the key as the stream name over RTMPS.
    func testTwitchStartsEncrypted() throws {
        let twitch = StreamTarget(platform: .twitch)
        XCTAssertEqual(twitch.transport, .rtmps)
        XCTAssertNil(twitch.plaintextNote)
        let url = try twitch.publishURL(key: "live_123_abc")
        XCTAssertEqual(url.scheme, "rtmps")
        XCTAssertEqual(url.host, "ingest.global-contribute.live-video.net")
        XCTAssertEqual(url.port, 443)
        XCTAssertEqual(url.pathComponents.filter { $0 != "/" }, ["app", "live_123_abc"])
    }

    /// Every plain rtmp:// address says it is unencrypted — a preset (Restream), a custom server, and
    /// a Twitch destination an earlier build stored with the old plain address. RTMPS and a
    /// non-RTMP address say nothing here.
    func testAPlainRTMPAddressSaysItIsUnencrypted() {
        XCTAssertNotNil(StreamTarget(platform: .restream).plaintextNote)
        XCTAssertNotNil(StreamTarget(platform: .customRTMP, server: "rtmp://relay.local/live").plaintextNote)
        XCTAssertNotNil(StreamTarget(platform: .twitch, server: "rtmp://live.twitch.tv/app").plaintextNote)
        XCTAssertNotNil(StreamTarget(platform: .customRTMP, server: "  RTMP://relay.local/live ").plaintextNote)
        XCTAssertNil(StreamTarget(platform: .youtube).plaintextNote)
        XCTAssertNil(StreamTarget(platform: .customRTMP, server: "rtmps://relay.local/live").plaintextNote)
        XCTAssertNil(StreamTarget(platform: .customRTMP, server: "https://example.com/live").plaintextNote)
        XCTAssertNil(StreamTarget(platform: .instagram).plaintextNote)
    }

    /// A log may name the server's host, never its path (some carry the key) and never the key.
    func testTheRedactedServerIsSchemeAndHostOnly() {
        let target = StreamTarget(platform: .customRTMP, server: "rtmp://relay.local:1935/live/secret")
        XCTAssertEqual(target.redactedServer, "rtmp://relay.local")
        XCTAssertEqual(StreamTarget(platform: .instagram).redactedServer, "—")
    }

    /// The device's list of destinations never carries a key: the encoded form has no field for one.
    func testAStoredTargetHasNoKey() throws {
        let target = StreamTarget(name: "Main", platform: .twitch, isEnabled: true)
        let data = try JSONEncoder().encode(target)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["id", "name", "platform", "server", "format", "quality", "isEnabled"])
        XCTAssertEqual(try JSONDecoder().decode(StreamTarget.self, from: data), target)
    }

    func testTheShapesAre1080pAndTheirOwnAspect() {
        let sizes = StreamFormat.allCases.map { "\($0.title) \($0.pixelWidth)x\($0.pixelHeight)" }
        XCTAssertEqual(sizes, ["9:16 1080x1920", "16:9 1920x1080", "1:1 1080x1080", "4:5 1080x1350"])
        XCTAssertEqual(StreamFormat.allCases.filter(\.isCrop), [.square, .portrait])
    }

    /// A new destination starts in its platform's recommended shape and bit rate; Instagram
    /// recommends vertical. Landscape remains an explicit choice.
    func testAPresetCarriesItsShapeAndBitRate() {
        for platform in [StreamPlatform.tiktok, .youtubeShorts, .instagram] {
            XCTAssertEqual(StreamTarget(platform: platform).format, .vertical, platform.title)
        }
        XCTAssertEqual(StreamPlatform.instagram.recommendedFormats, [.vertical])
        XCTAssertEqual(StreamTarget(platform: .youtube).format, .landscape)
        XCTAssertEqual(StreamTarget(platform: .twitch).format, .landscape)
        XCTAssertEqual(StreamTarget(platform: .twitch).quality.videoKbps, 6_000)
        for platform in StreamPlatform.allCases {
            XCTAssertFalse(platform.recommendedFormats.isEmpty, platform.title)
            XCTAssertTrue(StreamQuality.videoRange.contains(platform.recommendedVideoKbps), platform.title)
        }
        XCTAssertEqual(StreamTarget(platform: .youtube, format: .square).format, .square,
                       "any destination may choose any shape")
    }

    func testInstagramPortraitHasItsOwnCanvas() {
        var target = StreamTarget(platform: .instagram)
        XCTAssertEqual(target.canvas.pixelWidth, 720)
        XCTAssertEqual(target.canvas.pixelHeight, 1280)
        XCTAssertEqual(target.quality, StreamQuality(videoKbps: 4_000, audioKbps: 128))
        target.format = .landscape
        XCTAssertEqual(target.canvas, StreamTarget(platform: .youtube).canvas)
        target.format = .vertical
        target.instagram720p = false
        XCTAssertEqual(target.canvas, StreamTarget(platform: .tiktok).canvas)
        target.instagram720p = true
        target.platform = .tiktok
        XCTAssertEqual(target.canvas.pixelWidth, 1080)
    }

    func testLegacyInstagramTargetKeepsItsSizeUntilEdited() throws {
        let data = Data(#"""
            {"id":"26FA7528-03E0-4A04-B3D0-0057F6158750","name":"Portrait","platform":"instagram",
             "server":"","format":"vertical","quality":{"videoKbps":4000,"audioKbps":192},"isEnabled":false}
            """#.utf8)
        var saved = try JSONDecoder().decode(StreamTarget.self, from: data)
        XCTAssertNil(saved.instagram720p)
        XCTAssertEqual(saved.canvas.pixelWidth, 1080)
        XCTAssertEqual(saved.canvas.pixelHeight, 1920)
        saved.instagram720p = true
        let updated = try JSONEncoder().encode(saved)
        let reopened = try JSONDecoder().decode(StreamTarget.self, from: updated)
        XCTAssertEqual(reopened, saved)
        XCTAssertEqual(reopened.canvas.pixelHeight, 1280)
        XCTAssertEqual(reopened.quality.audioKbps, 192)
        XCTAssertFalse(reopened.isEnabled)
    }

    func testConcurrentPortraitEncodersShareOnlyEqualCanvases() {
        let first = StreamTarget(platform: .instagram, isEnabled: true)
        let next = StreamTarget(platform: .instagram, isEnabled: true)
        let full = StreamTarget(platform: .youtubeShorts, isEnabled: true)
        var plan = StreamPlan(targets: [first, next, full], simultaneousLimit: 3)
        XCTAssertTrue(plan.sendsToInstagram)
        XCTAssertEqual(plan.enabledCanvases, [first.canvas, full.canvas])
        XCTAssertEqual(plan.enabledFormats, [.vertical])
        plan.targets[0].instagram720p = false
        plan.targets[1].isEnabled = false
        XCTAssertEqual(plan.enabledCanvases, [full.canvas])
        plan.targets[0].isEnabled = false
        XCTAssertFalse(plan.sendsToInstagram)
        plan.targets[2].isEnabled = false
        XCTAssertTrue(plan.enabledCanvases.isEmpty)
    }

    func testTheQualityStaysInItsRanges() throws {
        var quality = StreamQuality(videoKbps: 50_000, audioKbps: 1)
        XCTAssertEqual(quality.videoKbps, StreamQuality.videoRange.upperBound)
        XCTAssertEqual(quality.audioKbps, StreamQuality.audioRange.lowerBound)
        quality.videoKbps = -5
        XCTAssertEqual(quality.videoKbps, StreamQuality.videoRange.lowerBound)
        let decoded = try JSONDecoder().decode(StreamQuality.self, from: Data(#"{"videoKbps":99999,"audioKbps":128}"#.utf8))
        XCTAssertEqual(decoded.videoKbps, StreamQuality.videoRange.upperBound, "a stored value is clamped too")
    }

    /// One destination at a time unless the musician raises the limit; the upload adds up per
    /// destination, each at its own rates, and each shape is drawn once.
    func testThePlanCountsUploadPerDestinationAndHoldsItsLimit() {
        var plan = StreamPlan(targets: [])
        XCTAssertEqual(plan.simultaneousLimit, 1)
        XCTAssertEqual(plan.refusal, .noTarget)
        XCTAssertEqual(plan.uploadKbps, 0)

        plan.targets = [StreamTarget(platform: .youtube, quality: StreamQuality(videoKbps: 6_000, audioKbps: 128),
                                     isEnabled: true),
                        StreamTarget(platform: .tiktok, quality: StreamQuality(videoKbps: 4_000, audioKbps: 128),
                                     isEnabled: true),
                        StreamTarget(platform: .vimeo, isEnabled: false)]
        XCTAssertEqual(plan.enabledTargets.count, 2)
        XCTAssertEqual(plan.uploadKbps, Int((Double(6_128 + 4_128) * StreamPlan.overhead).rounded(.up)))
        XCTAssertEqual(plan.enabledFormats, [.vertical, .landscape])
        XCTAssertEqual(plan.refusal, .tooManyTargets(enabled: 2, limit: 1))
        XCTAssertFalse(StreamPlan.Refusal.tooManyTargets(enabled: 2, limit: 1).explanation.isEmpty)

        plan.simultaneousLimit = 2
        XCTAssertNil(plan.refusal)
        plan.simultaneousLimit = 99
        XCTAssertEqual(plan.simultaneousLimit, StreamPlan.limitRange.upperBound)
        plan.simultaneousLimit = 0
        XCTAssertEqual(plan.simultaneousLimit, 1)
    }
}
