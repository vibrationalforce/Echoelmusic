# Echoel Resonance

An optional foreground listening exercise. Open Song → Connect → Echoel Resonance, Jam → Echoel Resonance or EchoelAI → Make music → Rule-Based Tools → Echoel Resonance. The assistant is a way in. It cannot inspect, prescribe, launch or save a session. No text prompt or model is involved.

## Practice and timing

Start with the unpaced, silent two-minute option. Choose a neutral attention prompt or skip it. Select a cue only if it feels comfortable. Normal breathing is always fine. There are no breath holds, targets, success scores or corrective feedback. Stop if uncomfortable, dizzy or short of breath. Use while stationary. Symptoms need appropriate care. The exercise makes no diagnosis and replaces no care.

| Mode | Clock and effect | What can leave |
| --- | --- | --- |
| Private solo | Continuous elapsed time, optional 3 + 4 or 4 + 6 second cues. Optional screen colour uses the existing camera or strap freshness and five-second trust gate. Loss returns to the chosen reference. | No Resonance data. The user starts and stops sensors separately. |
| World wave | Each person independently chooses a similar time. Join the next ten-second Unix boundary with at least 250 ms lead. Optional 4 + 6 cues follow the same wave. | No sign-in, roster, invitation, geolocation, network time request or join signal. |
| Studio or nearby Jam | Follow the engine's latency-adjusted playhead in 16 quarter notes. The graphic follows seeks and loop wraps. A guest needs the following state. No sound, pulse input, attention selection or paced instructions. | Existing Jam/MIDI traffic continues. No Resonance fields. Leaving the view does not disconnect the Jam. |

The world option aligns phase only, with no cross-device accuracy guarantee. Wall clocks can be wrong. A change over 250 ms against monotonic time or a polling gap over one second ends the run. There is no catch-up breathing. Audio hardware latency and graphics refresh can differ. The Jam view does not align users with different song loops across phrase boundaries. The [World Jam client](../Web/README.md#echoel-resonance) uses its existing WebRTC clock for the same 16-beat visual phrase. Its local web guide has no access to the native body sources. A detected screen recording in this iOS view hides the player, clears the private choices and ends the peer link while retaining the unsaved score.

## Evidence and limits

- [Fincham et al., meta-analysis](https://pubmed.ncbi.nlm.nih.gov/36624160/) found modest average effects on reported stress, with bias concerns. A [blinded active-control trial](https://pubmed.ncbi.nlm.nih.gov/38092805/) found no added benefit for a specific slow cadence. The numbers here describe timing choices. No optimal dose or individual response is inferred.
- [NHS guidance](https://www.nhs.uk/mental-health/self-help/guides-tools-and-activities/breathing-exercises-for-stress/) emphasizes comfort. [NCCIH](https://www.nccih.nih.gov/health/meditation-and-mindfulness-effectiveness-and-safety) describes adverse experiences as well as possible benefits. External attention, silence and an immediate exit are available.
- [Hole et al., 73 randomized trials](https://pubmed.ncbi.nlm.nih.gov/26277246/) support listening as an optional comfort measure around surgery. Those studies do not validate this specific sound, duration, recovery trajectory or any tissue outcome.
- [Huang et al., randomized comparison](https://pmc.ncbi.nlm.nih.gov/articles/PMC6842393/) did not establish superiority over listening to music for urinary symptoms. [Research on tissue responses](https://pmc.ncbi.nlm.nih.gov/articles/PMC12034371/) is largely preclinical and involves different stimulus delivery. Neither supports selecting a musical pitch to treat an organ or scar. No disease presets, pressure, vibration protocol or inferred physiological state.
- The [WHO listening guidance](https://www.who.int/news-room/questions-and-answers/item/deafness-and-hearing-loss-safe-listening) concerns actual exposure. Digital peak bounds cannot guarantee ear-level sound pressure. Start quietly. Local sound only accepts built-in or wired output, and a route change stops the exercise.

## Data boundary and verification

The earlier instrument's BreathPattern contributed the cosine shape. MeditationView's recorder, stored summaries, hold patterns and ranking are excluded. The current FlowTempo trust filter provides an optional coarse colour. The original waveform generator takes only a pace. The optional acoustic generator also accepts a public preset path, depth and concert pitch. It produces a short memory buffer outside the song, render callback and master stream. No new permission, sensor owner, model input, diagnostic event, persistent Resonance setting, project field or network endpoint.

Fail closed on active input, recording, broadcast, stage monitor, body sharing, outgoing connections and detected screen capture. Require one foreground window. Solo and World also gate on Jam, Flow, network MIDI, MIDI clock output and configured MPE destinations. A user-initiated Stop, dismissal, scene interruption or timing fault discards choices. The controls do not revoke permissions or shut down separately enabled systems. Screenshots, onlookers, external recording and system services are outside the feature boundary.

Run `swift test --package-path EchoelStudio/Core --filter EchoelResonanceTests` and `swift test --package-path EchoelStudio/Engine --filter ResonanceSoundTests`. The latter decodes PCM, checks both channels, level, envelope and seam. Review against [Apple accessibility testing](https://developer.apple.com/documentation/accessibility/testing-system-accessibility-features-in-your-app) and [screen sharing guidance](https://developer.apple.com/documentation/swiftui/protecting-sensitive-content-when-screen-sharing).

Before distribution, verify on iPhone and iPad with VoiceOver, largest text, Switch Control and Reduce Motion. Interrupt during preparation and playback with capture, headphone removal, window changes and a call. Confirm the player stops and never resumes by itself. Compare song, log, network trace, stage output and exported PCM before and after a private run. Check clock offset and audible starts with two physical devices. No hardware, clinical or distribution claim follows from a unit test.


## Optional local acoustic accompaniment

Choose **Quiet local sound** in Private solo or World wave, then select Stereo wave or one of four Acoustic Morph XY sounds. Sound starts off. Still leaves the timbre at the preset. Gentle and Full move both axes along the selected wave. A4 is adjustable from 400 to 480 Hz with a 440 Hz reset. There is no connection between tuning, medical outcomes and the pulse colour.

The local worker synthesises one seven- or ten-second stereo loop at 24 kHz. A seven-note D minor phrase uses the same PolySynth, patch mapping and tuned note frequencies as Studio. Two HarmonicResonator banks add the response described in [Acoustic Morph](ACOUSTIC_MORPH.md). The player prepares before the local clock is armed. The acoustic loop has a 320 ms terminal fade and a joint sample-peak ceiling of 0.078 before the player's 0.5 volume setting. Actual listening levels depend on hardware and device volume. The original wave remains available.

Only the chosen time curve and musical settings enter the generator. Turning sound off clears the acoustic settings. Changing modes and stopping reset all private choices. The render is cancellable and the app checks access both before and after preparation. Studio or Jam still follows transport visually only. The song editor can independently create a musical 16-beat trajectory from the same public path. No control imports private choices or sensor data.

Test the original wave, all four acoustic settings, retuning, deterministic playback, mono sum, stereo difference, PCM envelope, first and last samples and the refusal of stale permissions. A separate song test checks both lanes, project save and reopen, live versus export and a single Undo. These are software checks. Check on a device with screen recording, headphone removal, interruption and foreground changes during preparation and playback before release.

## Still pictures and octave colour

Choose **Still colour** (default), **Text only** or **Slow movement** before starting. The web page also offers a static illustration with simulated depth. Movement is opt-in. **Hold picture** freezes the current geometry and colour until Stop. An OS request for reduced motion also holds the picture. The iOS view additionally reads [Dim Flashing Lights](https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilitydimflashinglights). In solo mode, only an explicitly moving picture may take colour from an already active pulse source. The raw input stops contributing on loss. The visible colour glides back to its reference. VoiceOver still has text cues. Sound and picture choices are independent.

Pick a reference from the four oscillators of the stereo loop. These exact frequencies are available with any sound or with none. They do not track the optional acoustic tuning or claim to identify the current note. The reference does not change the audio.

| Reference | Octaves added | Calculated wavelength | Base sRGB bytes |
| --- | ---: | ---: | --- |
| 147 Hz | 42 | 464 nm | 84, 88, 219 |
| 220 Hz | 41 | 620 nm | 154, 84, 89 |
| 330 Hz | 41 | 413 nm | 127, 84, 175 |
| 440 Hz | 40 | 620 nm | 154, 84, 89 |

For sound frequency f in hertz, choose the smallest integer n for which f × 2ⁿ reaches c / (780 nm). The calculated vacuum wavelength is c / (f × 2ⁿ), using the [exact value of c](https://physics.nist.gov/cuu/Constants/Value/c.html). EchoelCore's ToneLight handles the purple seam, including 413 nm. Resonance uses a muted shade at a nominal relative luminance of 0.14. Shadows and highlights in the browser modify the final pixels. A wavelength in this table is neither a measured spectrum nor a modulation frequency. No flicker oscillator is involved. No clinical use is inferred.

## Separate preview and stage controls

- **Field → Looks → Still Field & Video** bypasses the Field renderer and meters, including the external Field, and hides the Video Window picture. The eye button in the Video Window toggles the same device preference. The song, playable controls, audio, haptics, exported files and physical lamps retain their own controls. This preference does not cover every surface, including unrelated plug-in views, streams or a separate stage movie.
- **Connections → Light Show → Hold lights** holds the last limited values on each active Art-Net or sACN output. Moving heads keep that position. The generic strobe intensity and UV channel fade down. A new receiver or changed patch cannot inherit the original held light. Unchanged fixtures retain their values. Blackout fades towards dark, with priority over Hold. Release both to follow cues again. The cue timeline continues. This setting is local to the live controller. It never opens a connection. Resonance still refuses a session with active outgoing connections.
- **Footage** in the Video Window and export prepass now gets a sampled saturated-red check in addition to the earlier luminance, red proxy and channel sums. The [WCAG 2.2 working definition](https://www.w3.org/WAI/WCAG22/Understanding/three-flashes-or-below-threshold.html) uses a red share of at least 0.8 and a CIE 1976 u′v′ distance greater than 0.2. The implementation uses linear sRGB and D65. Black receives a neutral fallback. It counts large excursions at 32 × 32 sample points. At least 16 changes in any one 8 × 8 tile mark a transition. Five marked transitions inside one rolling second drop the footage gain to zero on that frame. Uniform nonzero attenuation can preserve chromaticity. Recovery uses the existing hold and slow release.

These are product heuristics. The sample grid can miss small, thin, resampled or split patterns. Compression noise in dark colours can trigger extra suppression. A tile does not represent a calibrated visual angle. The Field under a composite can remain visible. Inspect final decoded frames and the actual display separately. No global flash limit, hardware flicker guarantee or WCAG certification follows.

## Checks for this change

Run from the repository root with Swift 6 and Playwright installed.

```sh
swift test --package-path EchoelStudio/Core --filter 'RedExcursion|VideoFlash|VideoFramePresentation|ExportFlash|Resonance|ToneLight|LightShow|LiveLightGuard|FieldHaptic'
python3 EchoelStudio/Web/Tests/resonance.py --engine webkit --offline-sound
python3 EchoelStudio/Web/Tests/resonance.py --engine firefox --offline-sound
python3 EchoelStudio/Web/Tests/resonance.py --engine chromium --offline-sound
```

Use byte arrays for the adversarial stimuli, never a participant or an audience. Check the actual iPhone, external screen, projector and fixture separately at each operating level and dimmer mode. Record the emitted time waveform, modulation and spectrum with calibrated equipment. Follow [CIE TN 012:2021](https://www.cie.co.at/publications/guidance-measurement-temporal-light-modulation-light-sources-and-lighting-systems) where applicable. Check panel or driver PWM, channel assignments, response to signal loss, and the final composited output including cuts, seeking and recovery. Confirm VoiceOver, Switch Control and physical haptic stop. Assess listening level at the ear independently. No human exposure study or clinical performance claim is part of these tests.
