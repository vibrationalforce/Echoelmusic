# Echoel Resonance · Acoustic handoff

13 December 2026 · Reference only · No release action

[Studio and World Jam #675](https://github.com/vibrationalforce/Echoelmusic/pull/675) and [isolated Jam #674](https://github.com/vibrationalforce/Echoelmusic/pull/674) are earlier review points. [Acoustic Morph #676](https://github.com/vibrationalforce/Echoelmusic/pull/676) advanced after the local experiment. This branch adds documentation and an inert [source patch](Echoel-Resonance-Acoustic.patch). It changes no running code.

## Integration boundary

The prototype adds five musical resonator colours to private solo. Anatomy is an analogy only. No tissue measurements, diagnoses or therapeutic claims. Keep the selection out of the song, AI context, analytics, shared clocks, World and Jam. Clear it on exit, interruption and mode changes.

The patch reproduces the experiment on **769870bebd4dbe319170907fd7e13248289ef973** only. Its SHA-256 is `6e01344d0c2144a09565822d391b1e07b298813d8c6f9aca463e821f6eb6c68d`. Use a disposable checkout of that revision to reproduce the experiment.

**Do not apply the full patch to cfb82a33492e6e421b36078f78f3818eedf50c33.** A clean apply check failed in three files. That revision already has [local acoustic accompaniment](../../../EchoelStudio/docs/RESONANCE.md). Preserve its pitch, depth, timing and privacy controls.

| File under EchoelStudio | Next review |
| --- | --- |
| App/Views/ResonancePage.swift | Keep the current sound picker. Offer an optional solo colour only when sound is enabled. |
| App/Views/ResonanceWave.swift | Preserve ResonanceSound.prepare, cancellation and access checks. Review the four-mode colour stage in AcousticBody.swift for reuse before the existing stereo level cap. |
| docs/RESONANCE.md | Retain the current AcousticArc documentation. Distinguish shared musical presets from private solo controls. |

Keep the current polyphonic phrase and concert pitch path intact. The patch's fixed nine-note reference phrase was used for controlled listening comparisons. Recheck bypass, cancellation, all 15 timing and colour combinations, mode rejection, seam and level after any port.

## Evidence and outstanding checks

- Local Linux preflight on 769870b **with the prototype applied** reported 4,083 passed, two skipped in Core and zero failures. Core had 2,194 cases, DSP 925 and Engine 966. SwiftUI received a syntax check only. These results do not cover the newer head or any Apple build.
- The standalone listening demo is separate from the app. Chromium and WebKit automation passed playback, A/B switching, stop and visibility reset. No remote requests were observed during playback. Headless Firefox computed matching signals but AudioContext stayed suspended. Its four-second timeout returned the player to idle.
- **Open issue: silent playback on iPhone.** Reproduce separately in a file preview and a browser that runs the page script. Compare direct WAV playback at low volume. Check whether Start changes to Stop, the audio clock advances and the intended route is active. The original wave starts with sound deselected. The research page has no audio. No cause or fix has been verified on hardware.
- Before any release assessment, verify Xcode, app launch, extension, VoiceOver, large text, loss of foreground, capture, route changes and interruptions during preparation and playback. No TestFlight readiness or build number is implied.
