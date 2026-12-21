# Voice & Melody on iPhone

Open a disposable song with a built-in synth. In the Song menu open **EchoelAI → Make music → Voice & Melody**. Keep the output low and use wired headphones. For a USB interface, isolate input 1 from the speaker return. Use a copy of the song for every test. Record build, device, iOS, language, route, sample rate, buffer size, result and evidence for each run. These are acceptance steps, with no device result recorded yet.

| Check | Action | Acceptance |
| --- | --- | --- |
| Permissions | In airplane mode with installed languages, try German and English separately. Deny Speech, then test Hum. Deny microphone, then type a cue. | No server fallback. A missing permission or model has an explanation. The text cue still works and Hum requires only microphone permission. No background listening. |
| Free direction | With Apple Intelligence ready, speak “Set the song tempo to 127 and rename track one to Harbor.” Tap Finish. Repeat in German. | Inspect both steps. No edit happens until Apply. Discard leaves the song unchanged. Apply and one Undo restore the original state. A malformed proposal never executes. |
| Chords | Type “Disco chords Dm7 Dm7 Fmaj7 G, bass, drums, 122 BPM”. Choose Preview musical cue and Hear new parts with transport stopped. | Check two bars of Dm7, one of Fmaj7, one of G. Three new editable parts, preview capped at 12 seconds. Existing tracks remain untouched. Tempo is a song change. |
| Live melody | Start with A4 set to 440 Hz, then 432 Hz. Select a built-in synth and turn on live monitoring. Play isolated A3, C4 and E4 in the chosen tuning into input 1, each 400 ms with 150 ms rests. Repeat at 44.1 and 48 kHz. | MIDI 57, 60 and 64, one note at a time. No held tone after silence, Finish, cancellation or unplug. No monitoring on built-in speakers. Compare measured attack and release to the input recording. |
| Combined scene | Hum, finish, then enter “4 Takte Deep Techno Groove, 150 BPM, gesummte Melodie als Bass, Puls auf Filter, 35 Grad links, Atem für Visuals”. Preview musical cue, audition, then Apply. | Three new instrument tracks including one hummed bass. Verify editable notes, heart rate → cutoff, left 35° on the bass, local Field. One song Undo removes all edits. The Field and monitoring controls are independent of song undo. |
| Body and space | Turn on Headphone Spatial Monitor. Check left vs right, then try a paired chest strap or the fingertip source. Switch the source off. Try Reduce Motion and VoiceOver. | Only an explicitly chosen source contributes. Beat-interval breath estimation can be unavailable. No invented measurements. Confirm left/right, movement limits, accessible labels and sensor-off state independently. |
| Recovery | While listening, unplug USB, background the app, switch documents or start a normal take. Try capture during a take, export and stream. Cancel during a permission prompt. | No stale take or pending note is applied. Existing recording retains its route. Compare dropout count and render load to the same song without listening. Input activation can rebuild the graph. Pre-open the intended recording input before a live test. |
| Persistence | Save, close and reopen an applied scene. Inspect MIDI, modulation and spatial placement, then export MIDI. | Notes, route and position survive. The request, microphone audio and measured body data do not become part of this edit. MIDI export is a note check only. |

## Automation

Run the package tests with Swift 6.2 and build the app with Xcode 26. The CI package suites cover the detector, ring, cue validation, composition, scene, snapshot rejection and isolated render. Apple speech availability, permission prompts, model output quality, USB continuity and hardware response require the device checks above.

```sh
swift test --package-path EchoelStudio/Core --filter 'Voice(Composition|Cue|Scene)Tests'
swift test --package-path EchoelStudio/DSP --filter HumTrackerTests
swift test --package-path EchoelStudio/Engine --filter 'Voice(Audition|InputBuffer)Tests'
```
