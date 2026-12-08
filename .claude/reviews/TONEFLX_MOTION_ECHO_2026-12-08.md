# ToneFLX research → Motion Echo: review handoff (2026-12-08)

> **Review artifact, not a released capability.** This note and the adjacent original mail patch make an earlier local implementation independently inspectable. Do not equate this Draft PR, a local test report, or a compiled package with a completed iPhone acceptance or TestFlight delivery.

## Exact source and status

- Repository: `vibrationalforce/Echoelmusic` (public). Product path: `EchoelStudio/`; the older app under `Sources/` is out of scope.
- Patch baseline: [Draft #569](https://github.com/vibrationalforce/Echoelmusic/pull/569), `codex/studio-release-validation-dec08` at **`8d95307b6557866163b743b35bbb79a1cdb7fd73`**. Do not assume this baseline is merged into `main`.
- `main` was observed at `071d3f86a43a72d84e810a422e8ec6e172f9e18b` on 2026-12-08. Recheck before any integration.
- Original **local** patch commit recorded in the mail header: `8bf69d7ca42fa0a1f8b908b6c81176e95be4931a`. GitHub returned *no commit found for SHA* when queried on 2026-12-08; this is **not** a remote PR or released build.
- Original patch to inspect: [`MOTION_ECHO_8bf69d7.patch`](./MOTION_ECHO_8bf69d7.patch). `git hash-object` expected: `ed8320b7a2d65a4f7cb3d483cc51050a7a71fabc`; SHA-256: `b3cf2f167c33327bd4a676a6ed8b80f0b3aab065c9e13e1fd5669690ba6e8ddd`. `git apply --stat` reported **11 files, 777 insertions, 11 deletions**.
- Every one of the **seven modified pre-existing file blobs** in this patch has been independently compared to its SHA on baseline `8d95307` and matched; the four new files were absent on that ref. This checks source identity, **not** successful patch application, Swift compilation, or behavior.
- Related private/ChatGPT Library preview: `Echoelmusic-Motion-Echo-150bpm.wav`, SHA-256 `23d42033a635534e4d7580cd3be5bb0d8dae8dca4ec0fd9723ba9d7265a712d6`. Its RIFF header and frames were independently read: **48,000 Hz, stereo, 24-bit PCM, 576,000 frames = 12.0 s**. It is not committed here; it cannot be assumed accessible to GitHub/Claude Code.

## External inspiration, not copied implementation

- [TONEFLX official product page](https://toneflx.com/): eight rearrangeable analog-style pedals (saturation, resampler, tape, chorus, tremolo, reverse, delay, reverb) and quick effect-chain exploration.
- [SoniX Audio tutorials](https://www.sonix.audio/toneflx-support): parameter edits and modulation; [vendor updates](https://www.sonix.audio/updates): global wet/dry, chain reorder and persistence-related fixes. These are **vendor feature descriptions**, not source-code evidence.
- Adopt only the **musician workflow pattern**: fast ideation, audition while the loop plays, explicit Apply/Discard, editable routing, predictable reopening. Do **not** copy proprietary presets, assets, algorithms, product names in the UI, or vendor code. No TONEFLX dependency is proposed.
- Echoelmusic's implementation is deliberately distinct: existing Tape and Delay components, a separate return bus, on-device phone tilt via existing `ModulationRoute`/`.motionTiltX`, deterministic preview and document commands. This is a fixed **rule-based creative idea**, not an AI model by itself; the optional EchoelAI language path may route a validated intent to it.

## Intended musician journey and implementation map

1. Open a song with an audio or instrument track. Navigate **EchoelAI → Rule-Based Tools → Motion Echo**, choose the track and **Create Preview**. A language request may select an explicit track but must not silently change the song.
2. While the existing transport plays, compare **Original**, **Phone Tilt**, and **Full Tilt**. Original uses the dry source (proposed Tape bypassed and echo return muted); Full Tilt is a sensor-free simulated maximum-right-tilt audition. The persisted Project and Undo stack remain unchanged during preview.
3. The idea creates a gentle Tape insert on the source, a 100% wet Delay insert on a **new return track**, a source-to-return send, and a `.motionTiltX` route. Full-right tilt corresponds to up to **25% linear send amplitude**; level/no sensor yields no added echo feed. Existing motion routes on other tracks must keep functioning.
4. Dotted-eighth delay at the playback tempo: `delaySeconds = 0.75 * 60 / bpm`; at **150 BPM**, this is **0.300 s = 14,400 samples at 48 kHz**. The resulting delay time is frozen on Apply; the patch rejects unsupported/out-of-range times instead of silently clamping.
5. **Apply** uses the prevalidated `Command` sequence through `ProjectStore`; a single **Undo** restores the original song. **Discard** never mutates the document. Save, reopen and offline export must preserve the exact insert states, routes, echo tails and gesture automation.

| File/area in original patch | Expected responsibility |
| --- | --- |
| `EchoelStudio/Engine/Sources/EchoelKernels/MotionEchoIdea.swift` | Deterministic plan, new IDs, Tape + Delay return, tempo conversion, 25% route and Full Tilt copy |
| `EchoelStudio/Core/Sources/EchoelCore/CreativeSongTool.swift` | Checked preview and Apply using the same Command sequence and document-generation guard |
| `EchoelStudio/Core/Sources/EchoelCore/EchoelAIProposal.swift` | Validated language intent routes to the specific track; no automatic commit |
| `EchoelStudio/App/Agent/{AgentView,EchoelAILanguageView,MotionEchoIdeaView}.swift` | User path, selector, preview modes, sensor toggle, Apply/Discard/Undo, status and accessibility |
| `EchoelStudio/App/Engine/AudioEngine.swift` | Temporary sound-only audition snapshot, async insert readiness, owner/generation lifecycle, original mix restoration |
| Core/Kernel/Engine tests listed in patch | Independent behavior claims that must run against the exact integrated head |

## Evidence levels — do not overclaim

| Claim | Evidence currently available | Verdict |
| --- | --- | --- |
| Vendor has eight pedals and instant chain exploration | Official TONEFLX page (2026-12-08 lookup) | **Source-verified** |
| Original code patch targets exact Draft #569 head | `base-commit` trailer and seven GitHub blob SHA matches | **Identity verified** |
| Patch applies, compiles and passes CI on a current branch | No fresh `git apply --check`, Xcode CI job or on-device log attached to this review | **Not yet independently verified** |
| 150 BPM dotted eighth predicts 14,400 frames | Recomputed from formula and 48 kHz; XCTest in patch checks sampled peak offset | **Arithmetic verified; execution pending** |
| WAV preview format is 48 kHz / 24-bit / stereo / 12 s | Independent RIFF decode of Library artifact | **File verified, musical acceptance not established by format alone** |
| 2,889 local tests with zero failures | Reported in previous working session, with no immutable runner logs attached here | **Reported only; rerun required** |
| Physical iPhone tilt, app screen, AUv3 host, shipping TestFlight | No dated physical-device evidence | **Open** |

## Required independent acceptance (complete each without relying on UI success text)

| ID | Musician action | Independently observed pass condition |
| --- | --- | --- |
| ME-01 | Preview Original, Phone Tilt, Full Tilt while song plays | Preview does not modify encoded Project or Undo state; only the intended mixed audio changes |
| ME-02 | Tilt left / center / right, remove sensor, background the app | Center and unavailable do not feed a stuck send; right feeds echo; no change to unrelated routes; safe recovery after resuming |
| ME-03 | Use 150 BPM at 48 kHz, then change tempo-map position and external clock | Direct-to-repeat offset 14,400 frames at 150 BPM; tempo-based delay calculated from actual sounding position; invalid values are rejected |
| ME-04 | Apply once, rename return bus, disable route, retry creation | Exactly one Tape/Return/Send set, no duplicate; new IDs stable; saved serialized song loads with expected route |
| ME-05 | Undo and Redo, close and reopen native `.echoel` song | One Undo removes the complete change; Redo reapplies; no opaque plugin state lost |
| ME-06 | Record right tilt across one audio event and level before the repeat | Decoded exported PCM contains the repeat at the expected sample, including tail after return to level; without recorded tilt it does not |
| ME-07 | Change window / stop / resume / fail insert loading / dismiss sheet | Audio restores source mix and excludes half-ready inserts; no stuck audition owner or surprise document mutation |
| ME-08 | Use VoiceOver, iPad, actual iPhone motion sensor, and hosted AUv3 | Controls operable; device behavior captured; host plugin interoperability unchanged |
| ME-09 | Check real-time safety and device CPU/latency | No render-thread allocation/lock/file I/O introduced; stable latency and no audible crackles under load |
| ME-10 | Ask EchoelAI for this effect on a named track | Model selects correct track or refuses ambiguities; no unauthorised network fallback, no silent song edit |

## Reproduction on a clean review worktree

Run from the repository root on the **exact** baseline `8d95307b6557866163b743b35bbb79a1cdb7fd73`. Review the original patch, then apply to a disposable worktree/branch, **not** to the Draft #569 branch itself:

```sh
git fetch origin codex/studio-release-validation-dec08
git switch --detach 8d95307b6557866163b743b35bbb79a1cdb7fd73
git hash-object .claude/reviews/MOTION_ECHO_8bf69d7.patch
git apply --check .claude/reviews/MOTION_ECHO_8bf69d7.patch
# Only after checking, use a throwaway worktree/branch before git apply:
git switch -c codex/review-motion-echo-local
git apply .claude/reviews/MOTION_ECHO_8bf69d7.patch
swift test --package-path EchoelStudio/Core --filter EchoelAIProposalTests
swift test --package-path EchoelStudio/Engine --filter MotionEcho
swift test --package-path EchoelStudio/Engine --filter DelayCompensationTests
swift test --package-path EchoelStudio/Core
swift test --package-path EchoelStudio/DSP
swift test --package-path EchoelStudio/Engine
python3 .claude/hooks/verify-after-edit.py --tree
```

On a Mac, additionally generate `EchoelStudio/project.yml` with XcodeGen, build the iOS Simulator target and unsigned iOS Release target using `EchoelStudio/CLAUDE.md` commands, and validate the 20-second launch smoke. On a real iPhone, record sensor motion and export a WAV, decode the PCM in a separate reader, and capture the exact installed build and device/OS. Run all relevant checks against the **same final commit SHA**. Any CI status for an older head is not sufficient.

## Review hazards and constraints

- Before adopting code, reconcile with current `ProjectStore.perform` generation semantics, global song tempo, all existing motion routes, `AudioEngine.publish` load/recovery, plugin return routing and real-time callback rules.
- The temporary full-tilt preview must not leak into MIDI, saved song, offline export or AUv3 host state. Closing a view, switching projects, or an audio device reset must cleanly end the audition.
- The send modulation must be bounded and smoothed; stale/unavailable sensor data must fail neutral, not stick at the last right-tilt value. Check actual `.motionTiltX` normalization and interpolation against device data.
- A clean synthetic test is not a physical sensor acceptance. A correct WAV header does not prove sample-aligned musical playback. The patch remains **candidate code** until tests and device gates pass.
- Do not change the frozen song format, source naming order, plugin IDs, signing, `.github/workflows/**`, `EchoelStudio/RELEASE`, or release markers in this documentation-review PR. No merge or TestFlight action follows automatically.
- Review outcome must explicitly say **pass / fail / blocked** for ME-01…ME-10, cite command/log/commit or device evidence, and list residual risks. Keep additions narrow; don't import the TONEFLX binary or proprietary assets.

## Sources

- Product: https://toneflx.com/
- Tutorials: https://www.sonix.audio/toneflx-support
- Change history: https://www.sonix.audio/updates
- Exact Studio reference PR: https://github.com/vibrationalforce/Echoelmusic/pull/569
- Repository policies: `CLAUDE.md` and `EchoelStudio/CLAUDE.md`
