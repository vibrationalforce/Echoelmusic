# Renoise Redux → Echoelmusic: Phrase-Instrument audit and verification

**Recorded:** 2026-12-08 (Europe/Berlin)  
**Purpose:** Reviewable evidence and acceptance gates for the musician-first Redux comparison. **Not a shipped-feature claim.**  
**Repository:** [vibrationalforce/Echoelmusic](https://github.com/vibrationalforce/Echoelmusic)  
**Integrated Studio baseline:** [Draft #569](https://github.com/vibrationalforce/Echoelmusic/pull/569), commit \`8d95307b6557866163b743b35bbb79a1cdb7fd73\` (base of #575).  
**Redux implementation:** [Draft #575](https://github.com/vibrationalforce/Echoelmusic/pull/575), implementation/test commit \`8b2041a1051e2558542e2fb67b6096932a6b6efb\`. This document is added afterward on the *same draft branch*; check the current PR head independently.  
**Status vocabulary:** \`SOURCE-VERIFIED\` (primary vendor/repo source examined), \`CODE-ONLY\` (implemented on a draft, not independently accepted), \`CI-PASS\` (specific workflow conclusion verified), \`DEVICE-PENDING\` (no physical target confirmation), \`OPEN\` (not implemented or not proven). None means shipped.

## 1. Primary sources — what Redux actually offers

References accessed **2026-12-08**:

1. [Renoise: Redux product](https://www.renoise.com/products/redux) — sample instrument + phrase sequencer; VST/AudioUnit on Windows/macOS/Linux; MIDI note output to a host; tracker notation; sample waveform edits/slicing; per-note sample modulation; eight macros; reusable presets and content libraries; audio imports including SFZ. **Do not infer iOS AUv3 or any specific VST *generation* from this page.**
2. [Renoise manual: Introduction to Redux](https://tutorials.renoise.com/wiki/Redux_main_screen) — Redux brings the Renoise sampler, phrase editor and MIDI output to a plug-in; compact performance view and fuller editor.
3. [Renoise manual: Phrase Editor](https://tutorials.renoise.com/wiki/Phrase_Editor) — phrase trigger from note/program input, per-instrument phrase storage, keymap versus program mode, phrase step/LPB/shuffle, and phrase scripting; notes that Redux phrases use **samples and MIDI out**, not Renoise's full internal plug-in playback path. The manual's **Renoise-only** pattern effect commands must not be attributed to Redux.
4. [Renoise manual: Sampler Waveform](https://tutorials.renoise.com/wiki/Sampler_Waveform) — sample slice markers and reconstituting slices as a phrase.
5. [Renoise manual: Recording and Editing Notes](https://tutorials.renoise.com/wiki/Recording_and_Editing_Notes) — Redux step-by-step MIDI note entry versus Renoise's full live recording.

**Design extraction, not replication:** Adopt the *user actions* and behavioral invariants, not Renoise source code, factory presets, bundled samples, artwork, proprietary formats, or branding. No redistribution rights are established by these links. Prefer original Echoelmusic implementation with existing Core/Engine/AudioUnit boundaries.

## 2. Repo evidence and feature matrix

Pin all evidence to the implementation revision above to avoid relying on changing \`main\`.

| ID | Musician-visible capability | Evidence in Echoelmusic | Verdict | What independent verification still means |
|---|---|---|---|---|
| RDX-01 | Import a break, slice to pads, recreate a groove as a MIDI clip | [\`App/Views/SliceSection.swift\`](../../EchoelStudio/App/Views/SliceSection.swift), \`BreakSlicing\`, \`BreakOnsets\` | SOURCE-VERIFIED in code | Decode resulting pads/notes, reopen song, render and compare onsets |
| RDX-02 | Adjust per-step timing dynamics, repeat hits and use Euclidean kit lanes | [\`App/Views/StepGridView.swift\`](../../EchoelStudio/App/Views/StepGridView.swift) | SOURCE-VERIFIED in code | Confirm rendered note starts, re-trigger count, velocities and Undo |
| RDX-03 | Generate a continuation from an existing monophonic MIDI clip | [\`Core/.../PhraseContinuation.swift\`](../../EchoelStudio/Core/Sources/EchoelCore/PhraseContinuation.swift), [tests](../../EchoelStudio/Core/Tests/EchoelCoreTests/PhraseContinuationTests.swift) | SOURCE-VERIFIED in code | Same seed produces same proposal; actual Apply → save/reopen/Undo |
| RDX-04 | Bake original phrase variants: transpose, speed 0.5×/1×/2×, note-order reverse, velocity scaling | [\`Core/.../ClipComposition.swift\`](../../EchoelStudio/Core/Sources/EchoelCore/ClipComposition.swift), [\`ClipCompositionView.swift\`](../../EchoelStudio/App/Views/ClipCompositionView.swift), [tests](../../EchoelStudio/Core/Tests/EchoelCoreTests/ClipCompositionTests.swift); #575 | CODE-ONLY on draft; Linux CI for implementation commit: CI-PASS | Verify actual MIDI bytes independently, listen on simulator/device, project reopening and stale-preview rejection |
| RDX-05 | Phrase changes only after Preview → Apply; one Undo step, original clip remains | \`CreativeSongTool.Preview\`, \`ProjectStore.perform\`, \`ProjectCodec\` and #575 tests | SOURCE-VERIFIED in code; CI-PASS for Linux at implementation commit | Verify on iPhone UI; no auto-commit on selection/AI suggestion |
| RDX-06 | Reuse ordinary phrase clips in arrangement/session and export MIDI | \`Project\`, \`Command\`, \`MIDIFile.data(forClip:in:)\`, \`SessionView\` | SOURCE-VERIFIED in code; phrase variation stores normal clips | Verify an actual launch and MIDI event stream; separate release checks |
| RDX-07 | One key or pad triggers a complete phrase (and transposes it on different keys) | \`LiveKeys\`, \`LiveArpeggio\`, \`MIDIInput\` exist, but **not a proven phrase-keymap trigger route** | **OPEN** | Seaboard/MPC MIDI note on/off → note events on intended instrument and exact clock, including held-key and disconnect behavior |
| RDX-08 | Keymap/program change switching, per-instrument phrase bank, safe restarts | Not part of #575; Redux's key/program model is vendor evidence, not Echoelmusic behavior | **OPEN** | Non-overlapping zones, no dropped note-offs, queue/backpressure, stop/restart and save/reopen |
| RDX-09 | Phrase-generated MIDI output into a different host instrument or physical MIDI endpoint | \`MIDIFile\`, \`MIDIMPEOutput\`, clock routing exist; #575 does **not** implement Redux-style live phrase MIDI routing | **OPEN** | Observe receiver timestamps, pairing/latency and note-off ownership, not a local success toast |
| RDX-10 | Reusable phrase **instrument** presets and sample-bank/preset packaging | \`InstrumentSettings\`/preset infrastructure exists; no proven phrase-bank-in-instrument schema in #575 | **OPEN** | Save/reopen instrument and song on two devices, backwards-compatible versioned storage |
| RDX-11 | Phrase macros, per-note modulation, tracker effect commands, SFZ multi-sample import | Redux offers them; existing Echoelmusic FX/sampler/modulation concepts must be independently scoped | **UNVERIFIED / OPEN** | Name specific core + render path and test before claiming parity |
| RDX-12 | Run the same phrase functionality inside Echoelmusic's AUv3 instruments | Existing \`EchoelStudio/Plugins/AUv3/\` exports instruments; #575 changes neither extension nor real-time render | **OPEN** | Third-party host AUv3 state save/reopen, offline bounce, note output capability by host |

### Boundaries already evident from the code

- **No new song schema:** #575 creates standard \`Clip\`/\`Note\`/\`ControlChange\` data via the regular command pipeline; no format-version bump is intended. A copied phrase is **not** the Redux \`.xrni\`/\`.xrnz\` format.
- **Not an audible full-phrase preview yet:** the Compose page displays proposal details and a list of note events; it can audition individual pitches. Do **not** tell musicians that the entire proposed phrase is auditioned in time before Apply without a separate end-to-end playback demonstration.
- **Fixed pad identity:** #575 rejects pitch transposition on drum tracks and sliced samplers; it cannot change the note address of a particular drum/slice.
- **Expression:** forward variants remap note-relative MIDI 2 pitch curves and MIDI 1 CC times; reverse rejects clips carrying controllers (including sustain) rather than silently altering their meaning. A note whose end crosses the source loop boundary is rejected.
- **MIDI export limitation:** ordinary Standard MIDI File 1 output represents channel MIDI events, not arbitrary *per-note* MIDI 2 expression. The existing \`MIDIFile.events\` skips \`.notePitchBend\` on its single-channel MIDI 1 track. The \`Note.pitchBends\` stored in the Echoelmusic document must **not** be claimed to survive this export.
- **No copied plugin/SDK:** Redux is a desktop VST/AU product, not an installed iOS AUv3. This contribution does not embed or license it.
- **AI accountability:** a generated variation is not the same as a verified on-device model output. In Echoelmusic every creative edit must remain an explicit proposal, then Apply/Discard/Undo; preserve deterministic seeds whenever variation randomness is used.

## 3. Concrete, independently observable acceptance gates

| Gate | Exact musician action | Independent oracle | Failure to prevent |
|---|---|---|---|
| G01 Core/codec | Compose a 2-note bass phrase, transpose +3 semitones, half-time and +25% velocity, Apply, Save/Reopen, Undo | Decode \`ProjectCodec\` and re-read resulting \`Note\` pitches, ticks, velocities; re-encode equivalence; one Undo returns *identical* project | Preview writes prematurely; changed source, duplicate IDs, lost CCs |
| G02 MIDI output | Export newly created phrase | Parse resulting SMF bytes via \`MIDIFileImport.read\`, compare note-on/off pitch/time/velocity against canonical notes | A non-nil export with wrong events; unsupported per-note bend promises |
| G03 Reverse/speed | Reverse two notes including a note-relative pitch curve; double speed | Compare exact starts/durations and remapped bend points; ensure no lost one-tick notes | Negative offsets, late note clipped, expression discontinuity |
| G04 Pad safety | Try transposition on a sliced sampler/drum kit, reverse a sustain-enabled clip | Operation must reject without changing \`ProjectStore.project\` or creating Undo | Wrong drum triggered, stuck sustain |
| G05 Host-synced phrase | Hold MIDI note 60, then note 63 on Seaboard/MPC while transport runs at a fixed BPM | Capture MIDI receiver events and 44.1/48/96 kHz offline audio/timestamp trace; +3 semitones without groove drift | A live mapping that only appears in UI but does not sound |
| G06 Stop/restart | Release one key, change live track, disconnect MIDI, stop transport mid-phrase | Every sounding pitch ends once; no stuck notes even under queue saturation; repeat at 64/128/256/1024/4096 frames | Lost stop/note-off, callback allocation, hold ownership mixup |
| G07 Session and persistence | Assign a phrase to scene, launch it with Launchpad, close/reopen song | Recorded session events, audible/rendered outcome and song serialization match | Phrase exists in editor but never reaches scheduler |
| G08 AUv3 and external host | Load Echoelmusic instrument in a compatible host, trigger phrase, save/reopen project | Recorded/decoded host audio and the host's persisted AU state; verify supported MIDI routing per host | Confusing standalone app behavior with a functional plug-in |
| G09 AI/scripting | Request deterministic musical variant twice, preview, discard first, apply second | Exact seed/content match; unchanged song on discard; saved and rendered results agree | Script playback changes on export or automatic unwanted edits |
| G10 Regression | Run source-free performance checks on every target, then launch on real device | \`swift test\`, unsigned Apple builds, independent device audio capture and diagnostic logs | Linux-only pass mistaken for TestFlight/real-device acceptance |

**Suggested first quick command** (repo root, Swift 6):  
\`swift test --package-path EchoelStudio/Core --filter ClipCompositionTests\`  
Then \`swift test --package-path EchoelStudio/Core\`, \`swift test --package-path EchoelStudio/Engine\` and inspect the CI job steps. Tests inside #575 cover G01–G04 at the Core boundary; G05–G10 **are not delivered by that PR**.

## 4. CI provenance — distinguish a green implementation commit from a new docs commit

Observed via GitHub Actions for **implementation commit** \`8b2041a1051e2558542e2fb67b6096932a6b6efb\` on 2026-12-08:

- **Linux**: [run 48124270139](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48124270139) — \`completed/success\` (build/tests as defined by that workflow).
- **Secret scan**: [run 48124270282](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48124270282) — \`completed/success\`.
- **Studio app/engine Apple**: [run 48124270145](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48124270145) — \`in_progress\` at observation; not claimed passed.
- **Native Apple platforms**: [run 48124270302](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48124270302) — \`queued\` at observation; not claimed passed.
- **Physical iPhone/iPad/Seaboard/MPC and TestFlight**: **DEVICE-PENDING**; no successful device test or TestFlight delivery inferred from GitHub CI.

These are a **dated observation** of a specific commit, not a standing badge for later heads. The doc commit must have its **own** checks read after publishing. To re-evaluate: open [PR #575 Files/Checks](https://github.com/vibrationalforce/Echoelmusic/pull/575/checks), record head SHA and each check's conclusion, then inspect failed/skipped job steps.

## 5. Next independent reviewer actions

1. **Check source claims against code, not this table**: inspect \`SliceSection\`, \`StepGridView\`, \`PhraseContinuation\`, \`ClipComposition\`, \`CreativeSongTool\`, \`ProjectStore\`, \`MIDIFile\`, \`LiveKeys\` and \`MIDIInput\` in the same commit.
2. **Confirm #575 is an enhancement to the existing normal Compose workflow**, not a second sequencer, new default autoplay path, unsupported VST3/iOS plugin claim or song-format change.
3. **Run G01–G04** on the exact head; when a test fails record the observable cause and attach its correction to a new commit. No acceptance on success text alone.
4. **For G05–G10** use explicit independent output or mark **DEVICE-PENDING/OPEN**; do not simulate away missing hardware or invent a new build.
5. **Before any merge or TestFlight upload**, require the actual Apple CI gates and relevant physical-device acceptance. Do not equate this document or a draft PR with release.

**Review ownership:** this document is a public-repository engineering evidence card for human and Claude Code review, not a new product guarantee or an instruction to merge. Keep musical actions and outcomes as the acceptance oracle. 
