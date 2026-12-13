# TAL-Drum — Drum Rack and Sampling research

**Date:** 2026-12-08 · **Status:** RESEARCH / REVIEW REQUIRED — not implemented, not a shipping claim.
**Reference:** [TAL-Drum official product and change history](https://tal-software.com/products/tal-drum), accessed 2026-12-08; manufacturer version 4.2.1 (2026-12-08).
**Echoelmusic baseline:** `main@071d3f86a43a72d84e810a422e8ec6e172f9e18b` (confirmed via GitHub branch API). Code inspection only; no compilation, audio measurements, device test or third-party host test. Other branches and private planning documents were not audited here. Reconcile against current integrated Studio and its feature matrix before implementing.
**Purpose:** Founder requested integration of useful TAL-Drum capabilities and preservation of the findings for review. This is one shared rhythm/sampling workstream, not a second application or a clone.

## 1. Reference evidence and decisions

The vendor page describes the following capabilities; quantities refer to TAL-Drum, not Echoelmusic. The vendor's feature statements are not independently benchmarked.

| ID | Reference capability | Proposed Echoelmusic action |
|---|---|---|
| DR-01 | 64 pads; 8 mappings per pad; velocity layers and overlapping velocity crossfades | Native banked rack, bounded layer selection, per-pad stable identity and multiple sample references |
| DR-02 | 64 voice groups, up to 16 voices per group; choke; sequential/random cycling | Configurable voice groups, deterministic allocation and round-robin; click-safe release and voice stealing; global voice budget independent of pad count |
| DR-03 | Up to 16 stereo outputs | Reuse the mixer and route registry; stable bus identities, per-pad level/pan/sends, optional spatial placement; expose host buses only after host capability negotiation |
| DR-04 | Automatic and tempo-grid slicing, MIDI transfer, pitch detection, key tracking | Extend existing Slice to Pads; editable start/end, loop, reverse, transpose, pitch confidence; generate ordinary editable MIDI clip through the canonical command path |
| DR-05 | Multiple stretch modes including transient-oriented, smooth and vintage cycle processing | Evaluate existing warp/stretch implementations first; original transient/smooth/cycle processors or compatible licensed specialists; no proprietary algorithm or trademarked emulation claim |
| DR-06 | Sample/mapping EQ, AHDSR, LFO and spline-shaped envelopes; low-rate and reduced-bit processing | Reuse current DSP/parameter catalogue. Add mapping-level destinations with bounded modulation cost, explicit gain staging and safe smoothing. Add missing hold/shape semantics only after audit |
| DR-07 | Recording from input/sidechain; trimming, normalization, rendering individual pads and sample batches | Reuse recording and media store; explicit input permission, source choice, non-destructive edits, offline bounce to pad/asset and export with undo |
| DR-08 | Drag/drop, multiple selection, 16/32/64-pad views, naming/color, preview, meters, pad presets, browser favorites | Touch-first rack plus accessible edit/preview controls; document edits in one transaction, previews never commit; support keyboard/drag-drop where available |
| DR-09 | Common sample formats, Battery 4 and RX2 imports; SFZ support in changelog; kit/sample export | Native portable kit manifest and owned/referenced media; prioritize WAV/AIFF and verified decoder support. Evaluate SFZ subset; Battery/RX2 only with lawful, documented, licensed interoperability and explicit unsupported-field reports |

Desktop plugin formats listed by vendor: VST/VST3, AU, AAX, CLAP on supported Windows/macOS/Linux configurations. No iOS AUv3 release is advertised on that page. Echoelmusic should share its own native kernel between app and existing AUv3 extension; other platforms/formats remain separate capability and SDK/license gates. No new JUCE/CLAP dependency is requested by this document.

## 2. Source-grounded baseline

Paths below refer to the pinned commit. A source finding is not device or delivery evidence.

- [DSP Sampler.swift](../../EchoelStudio/DSP/Sources/EchoelDSP/Sampler.swift): `SampleBuffer` holds immutable mono/interleaved stereo frames. `Sampler` has 16 default preallocated voices, one sample, slicing, one-shot/gate, envelope and voice-steal/end fades. Its voices currently average stereo to mono. Preserve existing behavior for old songs rather than silently changing the mix.
- [SamplerKernel.swift](../../EchoelStudio/Engine/Sources/EchoelKernels/SamplerKernel.swift): shared sampler kernel, bounded sample handoff, note handles by channel/key; render copies a mono buffer to left and right. This is a confirmed stereo-output limitation despite stereo media storage.
- [DrumKit.swift](../../EchoelStudio/DSP/Sources/EchoelDSP/DrumKit.swift): eight synthesized drum pieces, tune/decay/level and closed-hat choke of open hat. General-purpose sample layering/voice groups are not implemented by this kit.
- [Instrument.swift](../../EchoelStudio/Core/Sources/EchoelCore/Instrument.swift): `InstrumentSettings` stores a single optional sample MediaID and optional slices. Multiple independent media layers per pad are not represented here.
- [BreakSlicing.swift](../../EchoelStudio/Core/Sources/EchoelCore/BreakSlicing.swift): `SampleSlice.maximumCount = 16`, note 36 onwards, start/tune/reverse; strict validation. `BreakSlicing` creates commands and can write the break pattern as MIDI.
- [SliceSection.swift](../../EchoelStudio/App/Views/SliceSection.swift), [BreakOnsets.swift](../../EchoelStudio/App/Media/BreakOnsets.swift), [PlaySurface.swift](../../EchoelStudio/Core/Sources/EchoelCore/PlaySurface.swift), [StepGridView.swift](../../EchoelStudio/App/Views/StepGridView.swift): existing musician surfaces for slicing, pads, onset analysis and step editing; extend instead of introducing a disconnected sequencer.
- [Modulation.swift](../../EchoelStudio/Core/Sources/EchoelCore/Modulation.swift): existing body, breath, coherence, motion tilt/rotation/energy, LFO, macro, MIDI CC, weave and envelope sources; route limit 64 in this baseline. Missing/disabled source contributes zero. Reuse this contract, benchmark capacity before extension.
- [Bitcrusher.swift](../../EchoelStudio/DSP/Sources/EchoelDSP/Bitcrusher.swift), [OwnPlugins.swift](../../EchoelStudio/Core/Sources/EchoelCore/OwnPlugins.swift), [EffectKernel.swift](../../EchoelStudio/Engine/Sources/EchoelKernels/EffectKernel.swift): existing bitcrusher, saturation and other shared effects. Do not fork the same DSP.
- [AgentTools.swift](../../EchoelStudio/Core/Sources/EchoelCore/AgentTools.swift): existing drum-pattern command vocabulary; extend via validated commands and preview, not direct writes.
- [Studio laws](../../EchoelStudio/CLAUDE.md) and [format contract](../FORMAT.md): canonical document mutation through ProjectStore.perform; new commands need apply/catalog/tests, stored names frozen, migration if incompatible, no real-time allocation/lock/ObjC/I/O, one AUv3 extension. Follow actual current Studio `Project` model; do not introduce legacy DMMWProject as a parallel store.

Searches for general rack RoundRobin and voiceGroup did not establish an integrated equivalent. This is not a repository-wide proof of absence. Multi-output, import compatibility, stretch, recording and host paths require additional targeted inspection. The legacy `docs/dev/FEATURE_STATUS.md` explicitly excludes Studio; never treat it as the Studio acceptance matrix.

## 3. Proposed implementation order — review against current matrix first

| Slice | Musician workflow and deliverable | Acceptance evidence |
|---|---|---|
| R1 | Import a stereo sample; trigger a pad; hear stereo image; keep old projects unchanged. Add explicit stereo playback mode or compatible new device contract. | Decode L-only/R-only/dual-mono fixtures from live-like render and export; old golden projects preserve previous mono mix. Check note-on/off at block offsets, fades, no NaN/Inf. |
| R2 | Build a multi-sample kit, edit pad mappings, choose velocity ranges, layer/cycle, play open/closed hats; save and undo. Proposed ceilings 64 pads and 8 layers per pad. | Known PCM fixtures distinguish each selected layer; overlapping velocity gains checked; deterministic cycle/random seed across playback, seek and export with documented reset semantics; choke/steal bounded and click-safe. Reload kit/project including empty pad slots, verify missing media behavior. |
| R3 | Slice a break into a bank, drag/edit regions, tune/reverse, detect BPM/pitch, write pattern on the song grid. | Known transient and tempo fixtures; inspect MIDI timestamps and rendered sample positions; single atomic undo; verify up to 64 pads in Core/DSP/UI and validation, including boundary and corrupt values. |
| R4 | Route kick, snare, hats and other pads separately; export stems; monitor in supported host. Target up to 16 stereo buses where supported, not a required allocation on every device. | Decode each exported bus/stem, verify no signal leakage, gain/pan and summation, host bus configuration fallback, snapshot changes during playback; spatial placement follows one route registry. |
| R5 | Shape a sample with envelopes, filters, resampling, saturation and tempo-independent duration. | Impulse/frequency fixtures, envelope landmarks, bounded alias/noise character, duration/pitch error targets specified before implementation, bypass identity and click tests. Prepare stretch/cache off render thread and document latency. |
| R6 | Record/bounce/import/export a kit or pad; reopen on another device with assets intact. | Inspect actual audio headers/PCM and manifest references; cancellation, invalid files, path traversal, oversized assets, permission loss, missing sources; never overwrite original recording silently. |
| R7 | Control rack with MIDI, motion, body-derived modulation, optional haptics, and local composition assistance. | Capture input timestamps, observe expected parameter/note/audio/output changes, test calibration/neutral loss, transport stop, reconnection, bounded output and one-step undo. Local model proposes kit/pattern changes; deterministic tools alone are not AI. |
| R8 | Load shared instrument in supported AUv3 hosts; restore a host session and export. | Host restore, MIDI events, parameter automation, input and bus negotiation, device/host logs and decoded render. Preserve registered component/state compatibility; new target or format changes follow founder gates. |

Do not batch all slices into an unverified rewrite. Choose the first independently executable gap in the integrated branch, reproduce it, implement through the ordinary product path and repeat the same musician action. Document exact evidence and move to the next independent gap. Merge and release follow existing gates; no release-marker, workflow, signing or XcodeGen changes are authorized by this research entry.

## 4. Shared architecture and distinct Echoelmusic extensions

- One Core song document, media identity, command/undo door, parameter addresses and musical clock. Compile immutable bounded playback snapshots off the render thread; use one existing sample-accurate scheduler. A new kit schema needs a compatibility/migration decision and golden tests before changing storage. Stable identities are not array offsets.
- Shared DSP/Engine kernels for standalone and AUv3. Allocate fixed voice pools, buffer budgets and routing capacity at prepare time; loaded layers are references, not 512 simultaneously playing voices. Do not free last sample/snapshot owners on the render thread. Confirm overflow behavior and avoid audio-thread copying/ARC churn.
- For generative rhythms, evaluate existing probability, ratchet, swing, microtiming and polyrhythm paths against the current matrix; implement only missing capabilities. Keep results as ordinary MIDI/automation or reproducible seed-based proposals. Quantum-inspired algorithms must be described as classical simulation where applicable, not hardware quantum computation.
- On-device assistance may propose kit classification, sample matching, patterns and mappings, with preview, explicit apply/discard, one undo and validation against the current song. No external model dependency or automatic irreversible edit.
- Bio/motion are optional musical modulation sources: bounded depth, calibration, hysteresis/debounce for gestures, smoothing, neutral/no-op on stale/missing data. No raw pulse-to-clock control, no health claims. Live body/motion output is not assumed reproducible offline unless its authorized automation/input trace was explicitly captured.
- Reconcile with Redux/Nerve and other rhythm/sampling research before creating a new engine. Prioritize user workflows, not the number of competitor features.

## 5. Verification gate and reviewer checklist

- Re-read the current integrated product, private plan/board and feature matrix in authorized context. Check concurrent draft work; map each DR/R identifier to existing work rather than duplicating it.
- Run the appropriate Swift 6 Core/DSP/Engine tests on Linux/macOS, Apple CI and host/device acceptance as applicable. Measure 44.1/48/96 kHz at 64/128/256/1024/4096 frames, representative stereo and multibus configurations; capture p50/p95/p99/max render time, deadline misses, memory bounds, voice-steal behavior and sample-accurate timing. Establish per-device limits rather than claiming a fixed polyphony count or measured performance from this document.
- Compare live-like/offline audio independently; reopen saved projects, decode audio, inspect MIDI and output bus samples. Device checks remain OPEN until actually observed. Record commit, workflow/job, command, fixture, expected/observed output, and exact unresolved boundary.
- Keep commercial TAL software, samples, UI assets and proprietary implementation out of the repo. Use original DSP and cleared assets; assess third-party licenses and parser security. Do not treat manufacturer claims as measured equivalence.
- Before marking any matrix row complete, verify reachable musician workflow, persistence, independent output, tests and device/host coverage. No marketing claim from this research.

**Current disposition:** reference researched, source gaps identified, implementation and all runtime/device acceptance remain open. No source code, feature matrix, signing, release marker or workflow changed by this entry.
