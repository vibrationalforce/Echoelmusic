# Echoel Resonance

An optional foreground listening exercise. Open Song → Connect → Echoel Resonance, Jam → Echoel Resonance or EchoelAI → Make music → Rule-Based Tools → Echoel Resonance. The assistant is a way in. It cannot inspect, prescribe, launch or save a session. No text prompt or model is involved.

## Practice and timing

Start with the unpaced, silent two-minute option. Choose a neutral attention prompt or skip it. Select a cue only if it feels comfortable. Normal breathing is always fine. There are no breath holds, targets, success scores or corrective feedback. Stop if uncomfortable, dizzy or short of breath. Use while stationary. Symptoms need appropriate care. The exercise makes no diagnosis and replaces no care.

| Mode | Clock and effect | What can leave |
| --- | --- | --- |
| Private solo | Continuous elapsed time, optional 3 + 4 or 4 + 6 second cues. Optional screen colour uses the existing camera or strap freshness and five-second trust gate. Loss returns to neutral. | No Resonance data. The user starts and stops sensors separately. |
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

The earlier instrument's BreathPattern contributed the cosine shape. MeditationView's recorder, stored summaries, hold patterns and ranking are excluded. The current FlowTempo trust filter provides an optional coarse colour. The waveform generator takes only a pace. It produces a short memory buffer outside the song, render callback and master stream. No new permission, sensor owner, model input, diagnostic event, persistent setting, project field or network endpoint.

Fail closed on active input, recording, broadcast, stage monitor, body sharing, outgoing connections and detected screen capture. Require one foreground window. Solo and World also gate on Jam, Flow, network MIDI, MIDI clock output and configured MPE destinations. A user-initiated Stop, dismissal, scene interruption or timing fault discards choices. The controls do not revoke permissions or shut down separately enabled systems. Screenshots, onlookers, external recording and system services are outside the feature boundary.

Run `swift test --package-path EchoelStudio/Core --filter EchoelResonanceTests` and `swift test --package-path EchoelStudio/Engine --filter ResonanceSoundTests`. The latter decodes PCM, checks both channels, level, envelope and seam. Review against [Apple accessibility testing](https://developer.apple.com/documentation/accessibility/testing-system-accessibility-features-in-your-app) and [screen sharing guidance](https://developer.apple.com/documentation/swiftui/protecting-sensitive-content-when-screen-sharing).

Before distribution, verify on iPhone and iPad with VoiceOver, largest text, Switch Control and Reduce Motion. Interrupt during preparation and playback with capture, headphone removal, window changes and a call. Confirm the player stops and never resumes by itself. Compare song, log, network trace, stage output and exported PCM before and after a private run. Check clock offset and audible starts with two physical devices. No hardware, clinical or distribution claim follows from a unit test.
