import AVFoundation
import CoreVideo
import XCTest

final class StageMoviePlaybackTests: XCTestCase {
    /// The 2 s chart has bright flashes at 0.4 and 1.2 s. Studio's offline song mix has
    /// a left-only cue at the first flash and a right-only cue at the second.
    @MainActor
    func testPlayerAdvancesAndDecodesTheReferencePictureAndBothSongChannels() async throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "StageReference", withExtension: "mp4"))
        let playback = StageMoviePlayback()
        defer { playback.stop() }
        await playback.open(url)
        XCTAssertNil(playback.failure)
        let item = try XCTUnwrap(playback.player.currentItem)
        XCTAssertFalse(playback.player.isMuted)
        let deadline = ContinuousClock.now + .seconds(12)
        while playback.player.currentTime().seconds < 0.12 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(item.status, .readyToPlay)
        XCTAssertGreaterThanOrEqual(playback.player.currentTime().seconds, 0.12)
        let asset = item.asset
        let duration = try await asset.load(.duration)
        XCTAssertEqual(duration.seconds, 2, accuracy: 0.04)
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        try checkPicture(asset, try XCTUnwrap(video.first))
        try checkStereo(asset, try XCTUnwrap(audio.first))

        // Losing the source also clears the player on a failed replacement, before the next connection.
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        await playback.open(missing)
        XCTAssertNotNil(playback.failure)
        XCTAssertNil(playback.player.currentItem)
        await playback.open(url)
        XCTAssertNil(playback.failure)
        playback.stop()
        XCTAssertNil(playback.player.currentItem)
        XCTAssertEqual(playback.player.rate, 0)
    }

    private func checkPicture(_ asset: AVAsset, _ track: AVAssetTrack) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var flashes = [Int]()
        var frames = 0
        while let frame = output.copyNextSampleBuffer() {
            let image = try XCTUnwrap(CMSampleBufferGetImageBuffer(frame))
            XCTAssertEqual(CVPixelBufferGetWidth(image), 1080)
            XCTAssertEqual(CVPixelBufferGetHeight(image), 1080)
            CVPixelBufferLockBaseAddress(image, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(image)).assumingMemoryBound(to: UInt8.self)
            let offset = 252 * CVPixelBufferGetBytesPerRow(image) + 90 * 4
            if base[offset + 1] > 150 { flashes.append(frames) }
            frames += 1
        }
        XCTAssertEqual(reader.status, .completed)
        XCTAssertEqual(frames, 60)
        XCTAssertEqual(flashes, [12, 13, 14, 36, 37, 38])
    }

    private func checkStereo(_ asset: AVAsset, _ track: AVAssetTrack) throws {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var peaks = [[0, 0], [0, 0]]
        var onsets = [Double?](repeating: nil, count: 2)
        let cues = [0.4, 1.2]
        while let buffer = output.copyNextSampleBuffer() {
            let format = try XCTUnwrap(CMSampleBufferGetFormatDescription(buffer))
            let description = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(format)).pointee
            XCTAssertEqual(description.mChannelsPerFrame, 2)
            guard description.mChannelsPerFrame == 2 else { return }
            let block = try XCTUnwrap(CMSampleBufferGetDataBuffer(buffer))
            let size = CMBlockBufferGetDataLength(block)
            let frames = CMSampleBufferGetNumSamples(buffer)
            XCTAssertEqual(size, frames * 4)
            guard size == frames * 4, size > 0 else { continue }
            var samples = [Int16](repeating: 0, count: frames * 2)
            let status = try samples.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: try XCTUnwrap(bytes.baseAddress))
            }
            XCTAssertEqual(status, noErr)
            let start = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
            for frame in 0..<frames {
                let time = start + Double(frame) / description.mSampleRate
                for (cue, expected) in cues.enumerated() where abs(time - expected) < 0.1 {
                    for channel in 0..<2 {
                        let level = abs(Int(samples[frame * 2 + channel]))
                        peaks[cue][channel] = max(peaks[cue][channel], level)
                        if channel == cue, onsets[cue] == nil, level > 1_000 { onsets[cue] = time }
                    }
                }
            }
        }
        XCTAssertEqual(reader.status, .completed)
        for (cue, expected) in cues.enumerated() {
            XCTAssertGreaterThan(peaks[cue][cue], 3_000)
            XCTAssertLessThan(peaks[cue][1 - cue], peaks[cue][cue] / 8)
            XCTAssertEqual(try XCTUnwrap(onsets[cue]), expected, accuracy: 1.0 / 30)
        }
    }
}
