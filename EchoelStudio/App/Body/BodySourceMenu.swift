import EchoelCore
import SwiftUI

/// The body-source chooser in the Song menu (wave W1): Off, the chest strap, the rear camera, or
/// Apple Health (REC-1, what an Apple Watch measured).
/// One source at a time — choosing one stops the other, so the lens and the strap never both feed
/// the same modulation cells (one producer per source). Off is its own explicit entry, so turning
/// the body off is a choice the musician can see, not the absence of one.
///
/// The safety sentence heads the choices, so it stands where a source is chosen, through either
/// door: the Song menu's Connect section and the Instrument page. Whether iOS shows a header this
/// long whole on a phone, at every text size, is a device question (SIMP-6); the Instrument page
/// shows the sentence whole under the pulse while a source is on.
///
/// A leaf on purpose: it reads `isOn` of both sources, which changes only when the musician
/// chooses, and the Song menu around it reads neither (Law 6).
struct BodySourceMenu: View {
    /// The safety sentence of the body sources, word for word: the header of this menu's choices,
    /// and under the Instrument page's pulse while a source is on. The root CLAUDE.md requires it in
    /// the app.
    static let safetyLine = "Pulse, HRV, coherence and breath are for self-observation, not a medical diagnosis. Do not play the Instrument while driving or steering a boat, or under the influence of alcohol or drugs."

    @Environment(HeartRateStrap.self) private var strap
    @Environment(CameraPulseSource.self) private var camera
    @Environment(HealthHeartRate.self) private var health
    @Environment(PhoneMotionSource.self) private var phoneMotion
    @Environment(ProjectStore.self) private var store
    @Environment(DocumentController.self) private var documents
    @Environment(AudioEngine.self) private var engine

    var body: some View {
        Menu("Body Source", systemImage: "heart") {
            // A sentence, not a control: the header above the choices, where a source is chosen.
            Section(Self.safetyLine) {
                Button {
                    strap.stop()
                    camera.stop()
                    health.stop()
                    phoneMotion.stop()
                } label: {
                    choice("Off", chosen: !strap.isOn && !camera.isOn && !health.isOn && !phoneMotion.isOn)
                }
                Button {
                    camera.stop()
                    health.stop()
                    strap.start()
                } label: {
                    choice(strap.status.canRetry ? "Retry Heart Rate Strap" : "Heart Rate Strap", chosen: strap.isOn)
                }
                // The rear camera reads the pulse from a fingertip over the lens and flash; the frames
                // never leave the device.
                Button {
                    strap.stop()
                    health.stop()
                    camera.start()
                } label: {
                    choice(camera.canRetry ? "Retry Camera Pulse" : "Camera (fingertip on the rear lens)", chosen: camera.isOn)
                }
                // Apple Health: read only, never written, never sent off the device. A Watch reading
                // comes only when Health syncs, which iOS does not time, so it modulates slowly and never
                // sets the beat — the caption says so, without a figure Apple does not give. Not in
                // 1.0 (`HealthHeartRate.isOffered`, GM76 B).
                if HealthHeartRate.isOffered {
                    Button {
                        strap.stop()
                        camera.stop()
                        health.start()
                    } label: {
                        choice("Apple Health (Apple Watch)", chosen: health.isOn,
                               caption: "Arrives late, whenever Health syncs: slow modulation only, never the beat. Read only; the reading stays on this device.")
                    }
                }
            }
            // The phone itself, beside whichever pulse source is chosen: it feeds other sources
            // (tilt, turning, movement), so it is a switch of its own rather than a fifth choice.
            Divider()
            Button {
                if phoneMotion.isOn { phoneMotion.stop() } else { phoneMotion.start() }
            } label: {
                choice("Phone Motion", chosen: phoneMotion.isOn,
                       caption: phoneMotion.status == .unavailable ? "This device has no motion sensors."
                           : "Tilt, turning and movement of this device, beside the pulse source.")
            }
            if phoneMotion.isOn {
                let kits = store.project.tracks.filter { $0.kind == .instrument && $0.instrument.device == .drums }
                if !kits.isEmpty || phoneMotion.shakeTrack != nil {
                    Menu("Shake to Play Kick") {
                        Button { phoneMotion.selectShakeTrack(nil, in: store, on: engine) } label: {
                            choice("Off", chosen: phoneMotion.shakeTrack == nil)
                        }
                        ForEach(kits) { kit in
                            Button { phoneMotion.selectShakeTrack(kit.id, in: store, on: engine) } label: {
                                choice(kit.name, chosen: phoneMotion.shakeTrack == kit.id)
                            }
                        }
                    }
                }
                let synths = store.project.tracks.filter { $0.kind == .instrument && $0.instrument.device == .synth }
                // Not on a device without motion sensors: nothing would ever feed the choice.
                if phoneMotion.status != .unavailable, !synths.isEmpty || phoneMotion.handTrack != nil {
                    Menu("Tilt Moves Filter") {
                        Button { phoneMotion.selectHandTrack(nil, in: store) } label: {
                            choice("Off", chosen: phoneMotion.handTrack == nil)
                        }
                        ForEach(synths) { synth in
                            // The song's own motion route on this cutoff wins in the engine
                            // (`MixModulation`), so the hand would do nothing there: said, not offered.
                            let routed = songMovesCutoffByMotion(synth.id)
                            Button { phoneMotion.selectHandTrack(synth.id, in: store) } label: {
                                choice(synth.name, chosen: phoneMotion.handTrack == synth.id,
                                       caption: routed ? "The song's own motion route moves this filter."
                                           : "Hold the phone as you like, then tilt it sideways. This session only; never saved in the song.")
                            }
                            .disabled(routed)
                        }
                    }
                }
            }
            if phoneMotion.isRecording {
                Button("Finish Motion Recording") { phoneMotion.finishMotionTake() }
            } else if phoneMotion.isOn {
                Button("Record Phone Motion in Song") { phoneMotion.beginMotionTake(in: store, engine: engine) }
                    .disabled(phoneMotion.status != .measuring || !engine.isPlaying)
            }
            let motionTakes = store.project.bodyTakes.filter { PhoneMotion.sources.contains($0.source) }
            if !motionTakes.isEmpty {
                let included = motionTakes.contains { $0.enabled }
                let document = store.documentGeneration
                Button(included ? "Exclude Recorded Motion from Exports" : "Include Recorded Motion in Exports") {
                    guard document == store.documentGeneration else { return }
                    let edits: [Command] = store.project.bodyTakes.compactMap { take in
                        guard PhoneMotion.sources.contains(take.source), take.enabled == included else { return nil }
                        var updated = take
                        updated.enabled = !included
                        return .setBodyTake(updated)
                    }
                    _ = documents.attempt(edits, title: "Recorded Motion in Exports")
                }
                .disabled(phoneMotion.isRecording)
                // Excluding keeps the takes in the song file; this is the one way to take them out of it.
                Button("Delete Recorded Motion", systemImage: "trash", role: .destructive) {
                    guard document == store.documentGeneration else { return }
                    let edits: [Command] = store.project.bodyTakes
                        .filter { PhoneMotion.sources.contains($0.source) }
                        .map { .removeBodyTake($0.source) }
                    _ = documents.attempt(edits, title: "Delete Recorded Motion")
                }
                .disabled(phoneMotion.isRecording)
            }
            if let message = phoneMotion.takeMessage { Text(message) }
        }
    }

    /// Whether an enabled song route from phone motion moves `track`'s synth cutoff.
    private func songMovesCutoffByMotion(_ track: TrackID) -> Bool {
        let cutoff = ParameterAddress(.track(track), SynthParameter.cutoff.key)
        return store.project.modRoutes.contains { $0.enabled && $0.target == cutoff && PhoneMotion.sources.contains($0.source) }
    }

    @ViewBuilder
    private func choice(_ title: String, chosen: Bool, caption: String? = nil) -> some View {
        if chosen {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
        // A menu row shows a second text as its subtitle.
        if let caption { Text(caption) }
    }
}

/// The camera's acquisition cue under the transport, as its own leaf (Law 6): what the finger
/// should do, or why the camera is not reading. Nothing while the camera is off or a pulse is
/// locked; the cue changes at most a few times a second and only when its words change.
struct CameraPulseCueLine: View {
    @Environment(CameraPulseSource.self) private var camera

    var body: some View {
        if let line = Self.line(for: camera.status, cue: camera.cue) {
            Text(line)
                .font(Theme.Font.caption)
                .foregroundStyle(Theme.Color.textSecondary)
                .padding(.bottom, Theme.Space.xs)
            if case .denied = camera.status { OpenSettingsButton() }
        }
    }

    static func line(for status: CameraPulseSource.Status, cue: PulseCue) -> String? {
        switch status {
        case .off: nil
        case .unavailable(let reason): reason
        case .denied: PulseCue.cameraDenied.fullHint
        case .starting: "Opening the camera."
        case .measuring: cue == .locked ? nil : "Camera: \(cue.fullHint)"
        case .interrupted: "iOS paused the camera. It resumes when the camera is free again."
        }
    }
}
