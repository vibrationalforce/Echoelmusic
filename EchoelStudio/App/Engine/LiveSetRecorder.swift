import AVFoundation
import EchoelEngine
import Foundation
import Observation

/// Owns the USB recording separately from arrangement takes and transport. One instance
/// per engine, shared by every scene. Never select a replacement input after a disconnect.
@MainActor
@Observable
final class LiveSetRecorder {
    private(set) var busy = false
    private(set) var stopping = false
    private(set) var opening = false
    private(set) var routeName = ""
    // The picker exposes at most 64 channels. Keep the hardware count intact
    // so a change above that ceiling also invalidates the inspection.
    private var inspectedChannelCount = 0
    var available: Int { min(inspectedChannelCount, 64) }
    private(set) var rate = 0
    private(set) var status = ""
    private(set) var problem = false
    private(set) var folderName = ""
    private(set) var numberOfInputs = 0
    private(set) var savedFrames: Int64 = 0
    // Checking the next USB route clears problem, not the last recording's outcome.
    private(set) var lastCaptureFailed = false
    private(set) var lastReceipt: LiveSetArchive.Receipt?
    @ObservationIgnored private var reservation: UInt64?
    @ObservationIgnored private var inputID: String?
    @ObservationIgnored private var tap: LiveInputTap?
    @ObservationIgnored private var ring: LiveInputRing?
    @ObservationIgnored private var endReason: LiveSetStop?
    @ObservationIgnored private var generation = 0

    var seconds: Int { (ring?.totalFrames ?? 0) / max(1, rate) }

    func inspect(_ engine: AudioEngine) async {
        guard !busy, !opening else { return }
        guard let id = reservation ?? engine.reserveLiveInput() else {
            fail("Finish voice input or the song take before checking USB inputs.")
            return
        }
        reservation = id
        inspectedChannelCount = 0
        inputID = nil
        generation &+= 1
        let request = generation
        opening = true
        status = ""
        problem = false
        let success = await engine.openLiveInput(id: id, while: { self.generation == request })
        guard request == generation else { return }
        opening = false
        guard success, engine.canOpenInputNow, !Task.isCancelled else {
            releaseIfOwned(engine)
            fail("Could not open the audio input. Check permission and connect your USB interface.")
            return
        }
        guard engine.liveInputFormatMatchesGraph else {
            releaseIfOwned(engine)
            fail("Input format changed. Check USB inputs again.")
            return
        }
        guard let port = Self.usbInput, let hz = engine.sampleRate, let integral = Int(exactly: hz),
              (8_000...192_000).contains(integral), engine.inputChannels > 0 else {
            releaseIfOwned(engine)
            fail("Connect a USB audio interface. The built-in microphone is excluded from Live Set.")
            return
        }
        inputID = port.uid
        routeName = port.portName
        inspectedChannelCount = engine.inputChannels
        rate = integral
    }

    private static var usbInput: AVAudioSessionPortDescription? {
        let inputs = AVAudioSession.sharedInstance().currentRoute.inputs
        guard inputs.count == 1, inputs.first?.portType == .usbAudio else { return nil }
        return inputs.first
    }

    func leave(_ engine: AudioEngine) {
        guard !busy else { return }
        generation &+= 1
        opening = false
        releaseIfOwned(engine)
    }

    func routeChanged(on engine: AudioEngine, categoryOnly: Bool) {
        guard reservation != nil else { return }
        if categoryOnly, inputID != nil, !engine.liveInputFormatMatchesGraph {
            handle(.route, on: engine, reason: "USB input format changed.")
            return
        }
        handle(categoryOnly ? .category(usbID: Self.usbInput?.uid) : .route,
               on: engine, reason: "Audio route changed.")
    }

    func handle(_ change: LiveInputChange, on engine: AudioEngine, reason: String) {
        guard reservation != nil else { return }
        switch change.action(checkedID: inputID, busy: busy) {
        case .keep: return
        case .stopAndDrain:
            // No new consumer can enter before the final file closes.
            stop(interruption: reason)
        case .discardCheck:
            // Retire the permission continuation before handing the input to anyone else.
            generation &+= 1
            opening = false
            releaseIfOwned(engine, deferClose: change.deferInputClose)
            fail(reason + " Check USB inputs again.")
        }
    }

    private func releaseIfOwned(_ engine: AudioEngine, deferClose: Bool = false) {
        guard let id = reservation else { return }
        reservation = nil
        inspectedChannelCount = 0
        inputID = nil
        engine.releaseLiveInput(id: id, deferClose: deferClose)
    }

    func start(on engine: AudioEngine, inputs: [Int], stereo: Bool, requireTwoHours: Bool = false) {
        guard !busy, !opening else { return }
        guard reservation != nil, engine.liveInputReserved, engine.hasRecordingIntent?() != true,
              let id = inputID, Self.usbInput?.uid == id, engine.canOpenInputNow,
              engine.liveInputFormatMatchesGraph, let source = engine.liveSetInput,
              let layout = try? LiveSetArchive.Layout(rate: rate, inputs: inputs, stereo: stereo),
              layout.matchesInspectedInput(sampleRate: engine.sampleRate, channelCount: engine.inputChannels,
                                         inspectedChannelCount: inspectedChannelCount),
              let parent = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        else {
            leave(engine)
            fail("Input changed or unavailable. Check the USB interface and choose the inputs again.")
            return
        }
        let root = parent.appendingPathComponent("Live Sets", isDirectory: true)
        let date = Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let name = date + "-" + String(UUID().uuidString.prefix(8))
        let url = root.appendingPathComponent(String(name), isDirectory: true)
        busy = true
        stopping = false
        problem = false
        endReason = nil
        status = "Preparing files…"
        folderName = ""
        savedFrames = 0
        lastCaptureFailed = false
        lastReceipt = nil
        numberOfInputs = inputs.count
        // New owner for this graph only. The worker reserves memory, checks the disk
        // and creates the layout BEFORE the first frame can enter the ring.
        Task { [weak engine] in
            do {
                let buffer = try await Task.detached(priority: .userInitiated) {
                    try LiveSetDisk.prepare(layout: layout, root: root, requireTwoHours: requireTwoHours)
                }.value
                guard !self.stopping, let engine, engine.liveInputReserved, engine.liveSetInput === source,
                      engine.hasRecordingIntent?() != true, engine.canOpenInputNow, engine.liveInputFormatMatchesGraph, Self.usbInput?.uid == id,
                      layout.matchesInspectedInput(sampleRate: engine.sampleRate, channelCount: engine.inputChannels,
                                                 inspectedChannelCount: self.inspectedChannelCount) else {
                    throw LiveSetDisk.Issue.inputChanged
                }
                let result = await LiveSetDisk.capture(layout: layout, folder: url, buffer: buffer,
                    checkArchive: requireTwoHours,
                    begin: { [weak self, weak engine] in
                        guard let self, let engine, !self.stopping, engine.liveInputReserved,
                              engine.hasRecordingIntent?() != true, engine.liveSetInput === source,
                              engine.canOpenInputNow, engine.liveInputFormatMatchesGraph, Self.usbInput?.uid == id,
                              layout.matchesInspectedInput(sampleRate: engine.sampleRate, channelCount: engine.inputChannels,
                                                         inspectedChannelCount: self.inspectedChannelCount),
                              source.start(buffer) else { return false }
                        self.ring = buffer
                        self.tap = source
                        self.folderName = url.lastPathComponent
                        self.status = "Recording USB inputs"
                        return true
                    }, reason: { [weak self] in self?.endReason })
                self.finish(result, engine: engine)
            } catch {
                self.finish(.init(frames: 0, message: self.endReason?.note ?? error.localizedDescription,
                                  failed: self.endReason == nil || self.problem), engine: engine)
            }
        }
    }

    /// The tap is detached immediately; while the worker drains a new start is impossible.
    func stop(interruption: String? = nil) {
        guard busy, !stopping else { return }
        stopping = true
        problem = interruption != nil
        endReason = LiveSetStop(kind: interruption == nil ? .user : .interruption,
                                note: interruption ?? "Stopped")
        status = "Closing all tracks…"
        tap?.stop()
    }

    private func finish(_ result: LiveSetDisk.Result, engine: AudioEngine?) {
        tap?.stop()
        tap = nil
        ring = nil
        busy = false
        stopping = false
        problem = problem || result.failed
        savedFrames = result.frames
        lastCaptureFailed = result.failed
        lastReceipt = result.receipt
        status = result.message
        if let engine { releaseIfOwned(engine) }
    }

    private func fail(_ message: String) {
        status = message
        problem = true
    }
}

/// Keep the local explanation separate from the shareable, typed stop cause.
private struct LiveSetStop: Sendable {
    let kind: LiveSetArchive.Receipt.Stop
    let note: String
}

/// All file work runs off the main actor and outside the input callback. The single
/// worker drains as fast as needed; it sleeps only when there are no pending frames.
private enum LiveSetDisk {
    struct Result: Sendable {
        let frames: Int64
        let message: String
        let failed: Bool
        var receipt: LiveSetArchive.Receipt? = nil
    }

    enum Issue: LocalizedError {
        case noSpace, inputChanged, noBuffer, shortForTwoHours
        var errorDescription: String? {
            switch self {
            case .shortForTwoHours: "Not enough space for two hours and the reserve. Free space or select fewer inputs."
            case .noSpace: "Insufficient local space for a safe recording. Free some space and try again."
            case .inputChanged: "USB input changed before recording started."
            case .noBuffer: "Select fewer channels or reduce the interface sample rate."
            }
        }
    }

    static func prepare(layout: LiveSetArchive.Layout, root: URL, requireTwoHours: Bool) throws -> LiveInputRing {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try checkSpace(root, layout: layout, requireTwoHours: requireTwoHours)
        guard let buffer = LiveInputRing(channels: layout.inputs.map { $0 - 1 },
                                        capacityFrames: layout.rate * 2) else { throw Issue.noBuffer }
        return buffer
    }

    private static func checkSpace(_ url: URL, layout: LiveSetArchive.Layout, requireTwoHours: Bool = false) throws {
        let values = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let bytes = values.volumeAvailableCapacityForImportantUsage else { throw Issue.noSpace }
        guard layout.canStart(free: bytes, requireTwoHours: requireTwoHours) else {
            throw requireTwoHours ? Issue.shortForTwoHours : Issue.noSpace
        }
    }

    static func capture(layout: LiveSetArchive.Layout, folder: URL, buffer: LiveInputRing,
                        checkArchive: Bool,
                        begin: @MainActor @Sendable () -> Bool,
                        reason: @MainActor @Sendable () -> LiveSetStop?) async -> Result {
        // finish() can publish the final WAVs before the end manifest fails.
        // Query the writer itself, even when a write crosses a part boundary and throws.
        var writer: LiveSetArchive?
        do {
            let archive = try LiveSetArchive(folder: folder, layout: layout)
            writer = archive
            var scratch = Array(repeating: Float.zero, count: 8_192 * buffer.channelCount)
            guard await begin() else {
                try archive.finish(reason: "Cancelled before first frame")
                throw Issue.inputChanged
            }
            var issue: LiveSetStop?
            var nextSpaceCheck = ContinuousClock.now.advanced(by: .seconds(2))
            var lastInput = ContinuousClock.now
            while !buffer.isFinished {
                let now = ContinuousClock.now
                if now >= nextSpaceCheck && !buffer.isStopped {
                    do { try checkSpace(folder, layout: layout) }
                    catch {
                        issue = LiveSetStop(kind: .storage,
                                            note: "Storage check failed. Recording stopped to protect the saved files.")
                        buffer.stop()
                    }
                    nextSpaceCheck = now.advanced(by: .seconds(2))
                }
                let frames = scratch.withUnsafeMutableBufferPointer { block -> Int in
                    guard let base = block.baseAddress else { return 0 }
                    return buffer.read(into: base, maxFrames: 8_192)
                }
                if frames > 0 {
                    lastInput = now
                    try scratch.withUnsafeBufferPointer { block in
                        let slice = block.prefix(frames * buffer.channelCount)
                        try archive.write(UnsafeBufferPointer(rebasing: slice))
                    }
                } else {
                    if now - lastInput > .seconds(3), !buffer.isStopped {
                        issue = LiveSetStop(kind: .stalled, note: "USB input stopped delivering audio.")
                        buffer.stop()
                    }
                    try await Task.sleep(for: .milliseconds(20))
                }
            }
            if let fault = buffer.fault {
                issue = LiveSetStop(kind: .inputFault,
                                    note: "Input stopped (\(fault.rawValue)). Check the interface and disk speed.")
            }
            let requested = await reason()
            let end = issue ?? requested ?? LiveSetStop(kind: .unknown, note: "Stopped")
            let note = end.note
            do {
                try archive.finish(reason: note)
            } catch {
                // Keep the requested diagnostic even when validation prevents end.json.
                let diagnostic = checkArchive ? archive.receipt(capturedFrames: Int64(buffer.totalFrames),
                                                                stop: end.kind, expectedReason: note) : nil
                return Result(frames: archive.sealedFrames,
                              message: "\(note) Archive could not close. Keep the files and inspect the parts.",
                              failed: true, receipt: diagnostic)
            }
            let complete = archive.sealedFrames
            if complete == 0 { return Result(frames: 0, message: "\(note) No audio saved.", failed: true) }
            let duration = complete / Int64(layout.rate)
            var summary = "\(note) Saved \(duration) s in \(archive.partCount) parts."
            var receipt: LiveSetArchive.Receipt?
            if checkArchive {
                let check = archive.receipt(capturedFrames: Int64(buffer.totalFrames), stop: end.kind,
                                            expectedReason: note)
                receipt = check
                guard check.verified, check.framesMatch else {
                    return Result(frames: complete,
                                  message: "\(note) Archive check failed. Keep the files and inspect the parts.",
                                  failed: true, receipt: check)
                }
                summary += " File lengths, headers and part offsets checked."
            }
            return Result(frames: complete, message: summary, failed: end.kind != .user, receipt: receipt)
        } catch {
            buffer.stop()
            return Result(frames: writer?.sealedFrames ?? 0,
                          message: "Recording ended. \(error.localizedDescription) Check completed parts in Files.",
                          failed: true)
        }
    }
}
