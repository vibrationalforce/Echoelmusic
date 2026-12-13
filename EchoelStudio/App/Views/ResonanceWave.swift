import AVFoundation
import EchoelCore
import EchoelEngine
import Foundation
import SwiftUI

/// The only hot view. A cancelled preparation cannot arm audio in a later visit.
struct ResonanceWave: View {
    private typealias R = EchoelResonance
    @Environment(AudioEngine.self) private var engine
    @Environment(ProjectStore.self) private var store
    @Environment(HeartRateStrap.self) private var strap
    @Environment(CameraPulseSource.self) private var camera
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityDimFlashingLights) private var dimFlashes
    private var reduced: Bool { reduceMotion || dimFlashes }
    let options: EchoelResonance.Options
    let target: String?
    @Binding var player: AVAudioPlayer?
    let access: @MainActor () -> EchoelResonance.Access
    let finish: @MainActor (String?) -> Void
    @State private var frame: R.Frame?
    @State private var picture: R.PictureState?
    @State private var liveColour = false
    @State private var held = false

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                if let frame {
                    Text(instruction(frame.cue)).font(.title.bold()).multilineTextAlignment(.center)
                    if let target { Text(target) }
                    if let music = options.accompaniment {
                        Text("\(music.arc.rawValue) · \(music.depth.rawValue) · A4 \(music.tuning) Hz")
                            .font(.subheadline)
                    }
                    if options.picture != .text, let picture {
                        ZStack {
                            Circle().stroke(Theme.Color.borderStrong, lineWidth: 2)
                            Circle().fill(Color(.sRGBLinear, red: picture.colour.red, green: picture.colour.green,
                                                blue: picture.colour.blue, opacity: 1))
                                .scaleEffect(CGFloat(picture.scale))
                        }
                        .frame(width: 188, height: 188)
                        .accessibilityHidden(true)
                        if picture.acceptsPulse {
                            Text(liveColour ? "Live pulse colour" : "Returning to the reference colour")
                        } else if held && options.pulseColour {
                            Text("Colour held")
                        } else {
                            Text(options.reference.label).font(.subheadline)
                        }
                        if picture.moving && !reduced {
                            Button("Hold picture") { holdPicture() }
                                .buttonStyle(.bordered)
                                .frame(minHeight: 52)
                                .accessibilityHint("Stops picture movement and colour changes until the session ends.")
                        }
                    }
                    Text(frame.cue == .waiting ? "Starts in \(frame.secondsLeft) seconds" :
                            "\(frame.secondsLeft) seconds left")
                        .monospacedDigit()
                } else {
                    Text("Preparing the wave…")
                }
                NoteText("Breathe comfortably. Stop at any time.")
            }
            .padding()
            .frame(maxWidth: .infinity)
        }
        .onChange(of: reduced, initial: true) { if reduced { holdPicture() } }
        .task { await follow() }
    }

    private func holdPicture() {
        held = true
        picture?.hold()
        liveColour = false
    }

    private func instruction(_ cue: R.Cue) -> String {
        switch cue {
        case .waiting: "Get ready"
        case .listen: "Breathe naturally"
        case .breatheIn: "Breathe in"
        case .breatheOut: "Breathe out"
        case .firstHalf: "Phrase · rising"
        case .secondHalf: "Phrase · falling"
        }
    }

    private func follow() async {
        let clock = ContinuousClock()
        let origin = clock.now
        func now() -> Double {
            let parts = origin.duration(to: clock.now).components
            return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        }
        var audio: AVAudioPlayer?
        if options.sound && options.valid {
            let pace = options.pace, music = options.accompaniment
            guard access().allows(options) else { finish("Session interrupted."); return }
            let work = Task.detached(priority: .userInitiated) {
                ResonanceSound.prepare(pace, music: music)
            }
            let data = await withTaskCancellationHandler {
                await work.value
            } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            guard access().allows(options) else { finish("Session interrupted."); return }
            guard let data, let sound = try? AVAudioPlayer(data: data), sound.prepareToPlay() else {
                finish("Sound unavailable. Try without sound.")
                return
            }
            sound.numberOfLoops = options.length.rawValue * 60 / Int(pace.period)
            sound.volume = 0.5
            audio = sound
        }
        guard !Task.isCancelled else { return }
        let start = now()
        guard var run = R.Run(options, access: access(), now: start, utc: Date().timeIntervalSince1970) else {
            finish("Session unavailable. Check the current connections.")
            return
        }
        if let audio {
            let at = audio.deviceCurrentTime + run.delay - (now() - start)
            guard at > audio.deviceCurrentTime, audio.play(atTime: at) else {
                finish("Sound unavailable. Check the current output.")
                return
            }
            player = audio
        }
        defer { audio?.stop() }
        picture = R.PictureState(options, reduced: reduced || held)
        var sensor = R.Tint()
        var signal: Double?
        var lastPicture = start
        var lastCue = -Double.infinity
        var lastCheck = start
        while !Task.isCancelled {
            let t = now()
            let gate = access()
            let tick = options.mode == .transport ? engine.heardTick(in: store.project) : nil
            switch run.advance(access: gate, now: t, utc: Date().timeIntervalSince1970, heardTick: tick) {
            case .interrupted:
                finish("Session interrupted. Check the clock and connections.")
                return
            case .finished:
                finish("Finished. Choices cleared.")
                return
            case .show(let next):
                if let audio, t - start > run.delay + 0.5, !audio.isPlaying {
                    finish("Sound interrupted.")
                    return
                }
                let cueChanged = next.cue != frame?.cue
                // Repeated seeks across a phrase boundary must not chatter on VoiceOver.
                if !cueChanged || options.mode != .transport || t - lastCue >= 0.5 {
                    if cueChanged {
                        Theme.Accessibility.announce(Announcement(instruction(next.cue), priority: .normal))
                        lastCue = t
                    }
                    if cueChanged || next.secondsLeft != frame?.secondsLeft { frame = next }
                }
                if picture?.acceptsPulse == true && !held {
                    if t - lastCheck >= 0.25 {
                        signal = sensor.update(seconds: t - lastCheck, options: options, access: gate,
                                               reading: strap.flowPulse ?? camera.flowPulse)
                        liveColour = signal != nil
                        lastCheck = t
                    }
                } else if held && signal != nil {
                    signal = nil
                    sensor = R.Tint()
                }
                if picture?.moving == true {
                    picture?.advance(amplitude: next.amplitude, pulse: signal, seconds: t - lastPicture)
                }
                lastPicture = t
            }
            do { try await Task.sleep(for: .milliseconds(picture?.moving == true ? 50 : 100)) } catch { return }
        }
    }
}
