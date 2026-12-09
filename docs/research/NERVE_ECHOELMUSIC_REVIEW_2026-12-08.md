# Nerve → Echoelmusic: integration evidence and independent review

**Status:** Review dossier / knowledge transfer, NOT a release claim.
**Date:** 2026-12-08.
**Repository:** [vibrationalforce/Echoelmusic](https://github.com/vibrationalforce/Echoelmusic).
**Target:** [Draft PR #574](https://github.com/vibrationalforce/Echoelmusic/pull/574) on branch **codex/nerve-groove-polymeter**, base branch **codex/studio-release-validation-dec08** (PR #569).
**Code commit audited before this document:** **2ecfa446d56faadc0fc5c2011e1e804bdbe09fe1**; base **8d95307b6557866163b743b35bbb79a1cdb7fd73**. Documentation commits change the head SHA; verify HEAD again before claiming any gate is green.

## 1. Sources, scope, and evidence hierarchy

- [Official Xfer Records Nerve product page](https://xferrecords.com/products/nerve) — source for vendor-described capabilities: step sequencer, up-to-16 slices in one pad, REX/RX2 and WAV/AIF imports, 22 pre-calculated sample-DSP types, groove extraction, per-pad pattern chains, live repeater with MIDI-out, filter/LFO/envelopes/sidechain, eight stereo output pairs.
- [Nerve manual overview](https://manuals.plus/m/7785ac76b6854a027182c46f58f47f0807418521e3a12ccb98fb8dd4bdb8f320) — secondary reproduction, useful for UX terminology but not proof of implementation, compatibility or licensing.
- [Echoelmusic founder product law](../dev/FOUNDER_PRODUCT_LAW.md), [Studio engineering laws](../../EchoelStudio/CLAUDE.md), [song format](../FORMAT.md), FormatGoldenTests and StoredNamesTests are binding for this work.
- **vendor-described ≠ code present ≠ CI passed ≠ independently observed output ≠ device verified ≠ shipped**.
- This is independent feature development, not a port or copy of Nerve's software, presets, samples, code, UI artwork or proprietary format implementation. Nerve's desktop VST/AU listing does not establish an iOS AUv3 release.

## 2. Feature matrix: source idea → canonical owner → observed reality

| Musician outcome / vendor inspiration | Echoelmusic evidence | Status in audited PR | Gap or independent proof |
|---|---|---|---|
| Play and edit drum pads | EchoelStudio/App/Views/StepGridView.swift; PlayKeysView.swift; Core/Sources/EchoelCore/StepEditing.swift | Existing step editor and live pad UI | Verify audible device and MIDI export |
| Slice imported audio into pads | Core/Sources/EchoelCore/BreakSlicing.swift; App/Views/SliceSection.swift | Existing slicing into at most 16 regions of **one** sampler file; optional written pattern | Not a proven 16-independent-sample pad rack; test sample boundaries and reopen |
| Extract/transfer per-step groove | Core/Sources/EchoelCore/GrooveEditing.swift, StepGridView.swift | **PR #574:** transfer timing and relative velocity from one MIDI pitch lane; strengths 25/50/100%; dense destination cells skipped | NOT extracted from imported WAV or REX; independently decode MIDI/timing and compare bounced sample onsets |
| Independent polymetric pad lengths | GrooveEditing.repeatLaneCycle | **PR #574:** repeat first 3/5/7/8/12/16 steps of one lane as materialized MIDI notes | Not per-pad *runtime pattern chains*. Later original notes of selected pad are replaced; Undo restores them |
| Fast step retrigger | Core/Sources/EchoelCore/StepDetail.swift, StepGridView inspector | **PR #574:** 1–16 scheduled hits per step, regular note events | Not Nerve's performance-triggered, groove-following live Repeater / hardware MIDI repeat |
| Pad-level variation | GrooveEditing.varyLaneAccents, StepGridView | **PR #574:** seeded bounded ±20% of existing velocity; per-pad, Undo | Variation seed exists in transient UI state; no persisted generative provenance / EchoelAI preview |
| Swing and beat timing | PlaybackPlan.swift, SongFrameSection.swift, Project.context | Already exists before PR | Exact sample clock, loop wrap, note off/on ordering and time signatures need explicit acceptance |
| Sound shaping / precalculated resynthesis | Existing EchoelDSP and sampler/effect blocks | No equivalent offline sample sculpt chain proven by this PR | Independent offline precompute/cache with audio comparison and memory/thermal limits |
| Per-pad filter, LFO, envelope, gate, pan | DSP instruments, automation/parameter addresses | Some general processing concepts exist; no end-to-end Nerve-like pad workflow proven | Owner and host-parameter audit required |
| Eight stereo pairs / separate pad output | Track.output and engine/mixer routing | Track output routing exists; **per-pad** multiout not established | Inspect host bus layout and test real external outputs |
| Per-pad pattern chains / unsynced launch | Clips, placements, session slots | Not implemented in PR #574 | Define canonical representation and migrations before coding |
| Hardware MIDI-out from live fills | MIDI tools + playback plan | Regular compiled events present; hardware receive not checked | Capture MIDI bytes, timestamps and stop under backpressure |
| REX/RX2 / Akai SND and factory library | No feature added in this PR | **Not implemented** | Check legal decoder/import feasibility; never import third-party library content |
| EchoelAI and sensor/bio groove control | Agent and modulation routes | No new EchoelAI tool or sensor driven operation in PR #574 | Use local proposal → preview → human apply → Undo; body data through consent/confidence gate |

## 3. What is concretely in PR #574

Pre-dossier changed code paths:
1. **EchoelStudio/Core/Sources/EchoelCore/GrooveEditing.swift** — MIDI-lane groove extraction + transfer; repeat lane cycle; bounded seeded accent changes.
2. **EchoelStudio/Core/Sources/EchoelCore/StepDetail.swift** — increases repeat range from 8 to 16.
3. **EchoelStudio/App/Views/StepGridView.swift** — visible musician entry points (Transfer Groove 25/50/100%, Repeat Lane Cycle, Vary Pad Accents, Hits 1–16).
4. **EchoelStudio/Core/Tests/EchoelCoreTests/GrooveAndCycleTests.swift** — regression cases, ProjectCodec round-trip and compiled PlaybackPlan events.

The core logic returns the existing Command types; the view uses ProjectStore.perform for one Undoable action. Clip.notes remains canonical, consumed by PlaybackPlan and the existing export path. No new song key, new dependency, registered plug-in target or render-thread change in this PR.

**CI evidence, exact code commit 2ecfa446d56faadc0fc5c2011e1e804bdbe09fe1:**
- Linux Core/DSP/Engine (push) [run 48124427663](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48124427663): SUCCESS.
- Linux Core/DSP/Engine (pull request) [run 48124434281](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48124434281): SUCCESS.
- [Secret scan 48124434300](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48124434300): SUCCESS.
- [Studio Apple platforms 48124434507](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48124434507) and [Echoel Studio 48124434282](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48124434282): QUEUED at observation; not green as of that check.
- These results are not on-device TestFlight evidence. No merge or TestFlight upload was performed in this work.

## 4. Independent acceptance: musician actions → observable outputs

To recheck: inspect branch, git HEAD and current PR diff; read CI job steps on that exact head. Run from repository checkout: **cd EchoelStudio/Core && swift test --filter GrooveAndCycleTests**. Record hardware, sample rate, buffer, tests, outputs and failures. Re-run after code changes.

| Gate | Action | Independent verdict required |
|---|---|---|
| NERVE-01 Groove | Make straight kick + off-grid accented hat in same MIDI clip. Transfer groove at 25%, 50%, 100%. | Decode actual note ticks, lengths and velocity; source unchanged; 100% reapply idempotent and no drift; audio onset comparison |
| NERVE-02 Sparse/dense | Use empty source steps, double hits inside destination step, another untouched pitch. | Source empties/dense destination preserved, note IDs and other pitches unchanged; no dropped hits |
| NERVE-03 Polymeter | Program first five steps of one pad and choose Repeat Lane Cycle 5; other pad independent. | Note tick repetition exact, other lane unchanged. Reopen ProjectCodec document; inspect compiled PlaybackPlan and MIDI bytes; Undo/Redo restores later pre-existing notes |
| NERVE-04 Retrigger | Select 16 hits for a single sixteenth step. Play, export MIDI, bounce audio. | 16 distinct note-ons with positive durations and legal note-off ordering, correct render timing and no stuck voices |
| NERVE-05 Variation | Run Vary Pad Accents twice on same seeded input; Undo. | Same seed gives same velocities; notes stay at same tick; ±20% bound; pitch/other pads unchanged; Undo gives identical project |
| NERVE-06 Persistence | Save, close and reopen song after each action. | Serialized song shape unchanged, no schema change, note ID/placement integrity; no false success messages |
| NERVE-07 Hosts and audio | Run pattern through own Drums, any available AUv3 host and exported WAV. | Decode actual audio samples and MIDI bytes, compare audible onsets with playback event grid; do not infer missing host support |
| NERVE-08 Device clock | iPhone/iPad and, if available, USB or network MIDI receiver; start/stop/loop while playing fills. | Receiver packet/timestamp trace, no stuck note, missed callback or sample-time jump; measured rather than asserted latency/jitter |
| NERVE-09 Accessibility | Navigate pad menu and step inspector via ordinary touch and VoiceOver. | All four actions discoverable, labeled and usable; no laggy view or broken accessibility rotor |

A unit test that checks in-memory notes is NOT proof of decoded WAV samples, an actual .mid file, plug-in hosting, MIDI output at a receiver, or a target-device session. The PR contains ProjectCodec and compiled-plan assertions but does not yet include all of those independent observations.

## 5. Reviewer hazards, corner cases, and required findings

- **Groove is extracted from existing MIDI pitch-lane notes**, not raw audio or Nerve's REX groove. Only one first cycle provides the template; source gaps preserve destination hits. Test source with ratchets, mismatched lengths and moving pitch bends.
- Groove changes timing within each grid cell; inspect end-of-clip clipping, potentially overlapping notes, note-off/on order at equal ticks, dynamics near velocity 1 and 127 and repeated application.
- **Polymeter is currently flattened into ordinary clip notes.** It may overwrite the selected pad's later manual variation (Undo recovers it). Do not advertise nondestructive or independently running per-pad chain state.
- Step repeat range is 1–16 per editing cell, NOT Nerve's live retrigger mode. Verify hardware MIDI notes separately.
- UI variation seed is view-local (@State) and may restart after reconstruction. Generated notes persist, but generated-intent history is not stored.
- Evaluate high note counts, tempo ramps, non-4/4 meters, wrap boundaries, empty clips, invalid values and integer overflow guards without assuming one sample rate.
- Confirm absolutely no file I/O, allocation, locks, ARC churn or framework calls were added in the render callback; RT audit and device telemetry are independent acceptance.
- REX/RX2 licensing, professional multi-out, external clock/timestamp export, AI proposal/preview, sample-offline DSP and iOS AUv3 hosting are separate proof gates.
- Do not use proprietary Xfer source, factory sounds, presets or sample packs. Public website and App Store may state only independently shipped capabilities.

## 6. Next reviewable implementation slices (NOT completed by this dossier)

1. Verify and correct PR #574 on its actual head, with extra tests for notes at velocity extremes, reapplication, edge clipping, loop wrap and device output.
2. Extract an editable Groove from the musician's owned WAV/AIF via real onset timing/level analysis; verify against decoded sample transients and add preview/undo.
3. Implement a true live, groove-following Repeater on the single musical/sample clock: MIDI-in controls, note events to local/host/hardware outputs, no render-thread allocation, safe stop/release/backpressure.
4. Represent independent pad pattern chains and transitions canonically; specify song format migration, undo, deterministic re-launch and backward reads before code.
5. Precompute original, nondestructive per-pad sample-shaping effects with deterministic cache keys, source retention, invalidation, quality/thermal tests.
6. Implement and measure pad-specific stereo routing only in supported AUv3 buses / hardware configurations; avoid assuming eight available outputs on an iPhone.
7. Expose existing deterministic operations to EchoelAI as **local proposals** with audible preview, explicit musician accept/reject, one Undo and zero implied medical benefit.
8. Investigate legally compatible import methods for extra sample formats; decline proprietary library/preset copying.

## 7. Handoff instruction: Claude Code / independent reviewer

Read root **CLAUDE.md**, **EchoelStudio/CLAUDE.md**, founder product law, this review dossier, and then the *actual* PR diff, current file lines and exact-head CI logs. **Do not trust the document as a proof of results.** For every feature above return exactly one status: **confirmed / disproved / needs device / not implemented**, supported by file:line and independently observed artifacts. Fix reproducible issues only in the normal product path, preserving one-door project edits, Swift 6 strict concurrency, render-thread safety, frozen song format and the existing branch/release gates. Add findings as review notes to [PR #574](https://github.com/vibrationalforce/Echoelmusic/pull/574). Do not merge or publish TestFlight as part of this review without separate release authorization.
