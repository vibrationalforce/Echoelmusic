# Echoelmusic PR #736 — listening lab, 18 December 2026

**Evidence boundary:** PR #736 baseline 89f252b1f61e60fdf97852c3c6d7f0e4e5c258c3 (open draft at initial audit). This lab is an opt-in, founder-approved diagnostic integration. Do not treat its presence as a successful render or hearing test: check the exact Actions run, COMPLETE markers, metrics and validated summary. The only test inputs are procedural dry musical fixtures, not a human vocal recording. No change to production DSP, preset slots, Apple signing or release triggers.

## What was confirmed on the exact PR head

- PR: https://github.com/vibrationalforce/Echoelmusic/pull/736 (10 changed files, 463 additions, 16 deletions).
- 38 effects x two appended recipes = 76 factory sounds; 74 audio-effect recipes plus two envelope-follower modulation recipes. Squish and Deepmaster standalone banks untouched.
- Linux job https://github.com/vibrationalforce/Echoelmusic/actions/runs/50180437020/job/154751587381 — Engine 915 tests, zero failures.
- macOS job https://github.com/vibrationalforce/Echoelmusic/actions/runs/50180436781/job/154751589372 — Engine 1,040 tests, zero failures; VocalChainTests 8 tests, zero failures. The same workflow's iPhone/iPad app job succeeded. This is not a physical device acceptance.
- Apple platform run https://github.com/vibrationalforce/Echoelmusic/actions/runs/50180435267 — failed in the native Watch and paired iPhone simulator job; other listed jobs succeeded.
- `VocalChainTests.testStudioChainsRenderDistinctAudioWithHeadroomOnTheSamePhrase` uses only 8,000 active frames at 48 kHz (~167 ms) in a 24,000-frame buffer (0.5 seconds) with two sine partials and a short hiss. It checks finite output, absolute samples below unity, nontrivial output, and differences between chains. It does NOT measure musical performance, full hall tails, LUFS, intersample peaks, mono fold-down, performance budget, or subjective quality.
- Linked fader recipe round-trip, 300/600 ms stereo echo, state/undo, names/slot ordering, AU parameter recall and reset are covered by existing tests. The host tests concern the shared Apple Audio Unit implementation, not separate VST3 binaries.

## Reproduce the actual DSP run (Mac or Linux, Swift 6.2 + Python 3)

Use a local repository with the exact PR commit already fetched. From the extracted lab folder:

    bash run.sh /path/to/Echoelmusic /path/to/new-results-folder

The runner uses a temporary detached git worktree. It adds the diagnostic file only to that worktree, generates identical-rate PCM24 inputs, runs the test in Release at 48 and 44.1 kHz, writes the reports outside the worktree and removes only its own temporary worktree. No checkout branch is switched, no source modifications to your original worktree, no remote write. Pass an alternate commit as the third argument only after checking it is the intended candidate. Do not mix results directories. The two Swift invocations are opt-in and do not permanently add a slow render to the normal test suite.

The isolated workflow runs only on pushes to codex/pr736-musical-dsp-audit and archives diagnostic evidence with seven-day retention. Its two jobs validate each sample rate separately. If the Swift build fails, retain the log and debug the lab; do not treat output files as a complete run. The test only writes COMPLETE after the 38 groups and six new vocal chains finish. Run review_results.py against the output only after BOTH complete. This verifies counts, 48 kHz WAV headers/length, and the reported matched active loudness tolerance; the Python code is not an independent loudness meter. An optional independent FFmpeg check can be run on each WAV:

    ffmpeg -i example.wav -af ebur128=peak=true -f null -
    ffmpeg -i example.wav -t 6.4 -af ebur128=peak=true -f null -

The second checks active-window LUFS; the first checks peak and full-file LUFS. The lab records estimated matched true peak from raw true peak + gain; independent analysis of written WAVs remains advisable.

### Musical input

4 bars of original 150 BPM breakbeat/electronic material and 6 seconds of silence. The five inputs (12.4 s, 24-bit PCM stereo) are a procedural formant-like melodic lead with pitched phrases and aperiodic consonant-like noise, drums, bass, stereo keys and an original mix. No samples, songs, private voice, or existing artist assets are reused. The voice is neither a human recording nor a realistic performance. Individual input peaks are normalized to -12 dBFS; a separate +6 dB level stress renders the same material at -6 dBFS. The sources naturally have different LUFS and crest factors.

Initial DRY fixture measurement (FFmpeg ebur128 peak=true; 48 kHz whole file):
- Vocal -20.6 LUFS, -12.0 dBTP
- Drums -29.5 LUFS, -11.8 dBTP
- Bass -18.2 LUFS, -12.0 dBTP
- Keys -22.3 LUFS, -12.0 dBTP
- Mix -25.4 LUFS, -11.8 dBTP

### Audio path and matching

Same `EffectKernel`, `EffectKernelPreset.factory`, `StandardEffectSettings`, `VocalChain` and `EchoelDSP.MixAnalyzer/LoudnessMeter` used by the production packages. For each of 38 effect groups test Initial + slots 2/3 using the same assigned input and Dry. The chain group uses Clean as existing reference, Dry plus the six new recipes. The actual stage settings are decoded from insert state for the chains. Time-following kernels get 150 BPM host beat per block. The test does not exercise all host automation/scheduling paths nor all source/setting combinations.

Each A/B group uses one active-region target at or below -23 LUFS; lower the whole group if necessary to leave estimated -1.2 dBTP after matching. Only constant gain is applied, no loudness limiter/no clipping/no dynamic gain. Match tolerance <=0.2 LU. The declared kernel latency is compensated in listening copies only; raw data retains genuine onset and reported latency. Six seconds of tail are available, not an assurance of full decay; flag the last-second RMS if above -60 dBFS. The raw DSP internal float peaks and overload-risk count remain visible even if the heard copy is attenuated. WAV copies at 48 kHz, metrics at both rates. WAVs are PCM24 without dither for repeatable diagnostics. Envelope follower is tested as transparent audio plus block-level modulation curves, not falsely advertised as audio color.

### Objective gates vs. artistic audition

| Item | Provisional gate or flag | Caveat |
|---|---|---|
| Render validity | No nonfinite samples (test throws) | finite output is not sonic quality |
| Raw headroom | flag > -1 dBTP or stage sample peak > -1 dBFS; count abs >= 1 | floating-point overload risk, not proof of clipping |
| Mono | flag negative correlation, negative low-frequency correlation, >3 dB mono loss relative to dry | deliberate creative FX need interpretation; compare low-end, vocals and mono fold |
| Performance | p99 >25% nominal buffer budget / max >100% flagged | 256 frames nominal, 128 at +6 dB stress; release build on host/CI, not iPhone callback, no scheduling or memory guarantees |
| Delay and tails | preserve 150 BPM, 6 s tail, latency metadata | long tails can exceed measured window |
| Loudness | common target per group, active mismatch >0.2 LU flagged | no hiding raw overloads |
| Candidate gate | actual stress rerender improves worst peak >=0.5 dB, reaches <=-1 dB and mono loss does not worsen >0.5 dB | only then eligible for human A/B; not release approval |

### Conservative candidates — not automatic preset changes

A candidate is generated only when a raw stress render flags headroom:
- For a new vocal chain with compressor, test a bounded shared grid of Level reductions of 15, 25, 35, 45, and 55 percentage points, clamped to zero, using its own threshold/makeup mapping; keep the other stage settings. Compare the same named variant at both rates and prefer the smallest reduction qualifying at both rates. This changes compression too and must be heard.
- For a new single effect with an explicit decibel output parameter, trim that output in its defined range by the measured excess, capped at 6 dB. Rerender. No candidate for a missing output parameter.
- Preserve Initial + Variation slots and IDs. Never alter Squish/Deepmaster's desktop factory programs or patch a recipe without evidence. Candidate settings, baseline and rerender evidence are written separately. Even an eligible candidate still requires human audition.
- Mono risks require audition (and usually a smaller wet amount/side width), not blanket stereo narrowing. The lab flags them and leaves production settings intact.

### Human listening and Accessibility checklist

Use the randomized key/scorecard, but do not claim a blind comparison until filenames are actually anonymized to the listener. Route all files through the same monitor chain without auto-normalization. In the DAW compare at identical positions, both stereo and mono, at low monitor level and at typical working level. Use a held-out recorded sung lead, rap/sibilants, spoken voice, kick/bass, busy breakbeat and stereo acoustic/keys in the next pass; no personal recordings go into public CI.

For each pair: fidelity to intended style; intelligibility; dynamics and transients; tail artifacts; musical value; mono; repeatability. 
Accessibility source check: Vocal Strip fields have touch-height, label, value, hint, adjustable VoiceOver action, and numeric pad. The chain menu announces replacement and one undo operation. The linked curves match the six new recipe positions per existing test. Still verify VoiceOver, Dynamic Type largest accessibility size, Switch Control, external keyboard, first small adjustment, safe behavior for missing/unloaded values, Undo, and AU host preset recall after close/reopen. The older 4 chains and arbitrary manually edited parameter pairs can deviate from the shared fader curve; behavior on first change is a follow-up regression risk. Do not simplify the alternative numeric entry or silently change saved preset numbers.

Studio / Plug-in Suite: the kernel test is shared-source evidence; Apple AUv3 actual render, plugin host latency compensation/automation and headroom in multi-instance live sessions require additional host/device testing. Separate desktop VST3/CLAP/etc implementations cannot inherit this verdict solely from a Swift test. On iPhone test 48 kHz/128-256 frames, multiple concurrent chains; budget p99 and max over at least 60 seconds, underruns, allocations, route changes and accessible operation. No release until physical acceptance.
