# Claude Code — Echoelmusic Studio Feature Matrix Handover
**Working handover updated 2026-12-12. The tables below the current candidates retain the historical baseline.**

## Release integration · 12 December 2026

The [release checks](docs/RELEASE_CHECKS.md) cover the merged Studio, assistant, website, format inventory and platform tests. Run `bash EchoelStudio/Support/CI/release_checks.sh` from a checkout with history. Source coverage does not change device acceptance or make the storefront public.

## Input candidates · 11 December 2026

The product draft is #631. Workstation and instrument source is pinned at `1365377e`. Website draft #632 at `52eac2ca` opens the musician's own song in Browser Studio. The matrix covers 196 musician actions in 42 domains. Build 10101 predates these changes.

Loopmaker starts with incoming MIDI notes and rests (ST-195). Players can choose a key, change timbre on the XY pad and opt into pulse modulation. The generating modes are optional. The native Mac preview and WAV export can resolve a song's installed Audio Units in source (ST-196). Run `Native/Tests/check_mac_mix.py` with the built Mac app on an Apple runner. Native DAW audition and physical screen-reader and pulse tests remain open. The Linux desktop VST3 test host and the browser project mixer are separate from native workstation hosting on Windows, Linux and Android.

The website presents the workstation, instruments and effects. Direct sales are closed. The browser monitor, local EchoelAI rehearsal, streaming picker, Mixcloud preset and staged monitor route belong to #631. The monitor exports public viewing lists. Worldwide synchronized music-making is tracked separately in ST-059. Apple UI, physical displays, VoiceOver, actual provider playback, purchasing and payout acceptance are open. The matrix holds the individual acceptance conditions. Never treat a simulated provider response or a navigation link as a working commercial account.

Run the matrix validator and its unit tests, the Core/DSP/Engine package suites and Web/Tests/live_tools.py. For the website also run scripts/tests/site_navigation.py, beta_visitor_journey.py and direct_sale.py in Chromium, Firefox and WebKit. Social ownership, OAuth permissions and merchant verification belong in the private control-plane record. This public handover contains no account material.

EchoelAI is the shared entry for music, watching streams and show preparation. Further tasks include channel
dashboards, an editable announcement, collaboration and purchases. The browser test is
`EchoelStudio/Web/Tests/assistant.py`. Check the embedded chooser, file picker, system browser handoff,
VoiceOver and native sheet transitions on an iPhone. Actual remote broadcasting, worldwide song editing and
cross-store recovery retain their separate acceptance gates.

The source-grounded assistant and stereo/visual sketch are pinned at `a3cb642c` (ST-193/194).
Run `Web/Assistant/knowledge.py --verify-git`, `Web/Tests/test_owner_knowledge.py`, and
`Web/Tests/immersive_assistant.py` in Chromium, Firefox and WebKit from EchoelStudio.
Keep portfolios, owner registers and source-export caches outside public builds.

## Plug-in format target extension (2026-12-12)

The founder's request for the widest practical AUv3 audio/visual instrument, effect and MIDI suite, plus desktop audio and video format adapters, is indexed in [PLUGIN_FORMAT_MATRIX.md](PLUGIN_FORMAT_MATRIX.md) and its [JSON source](PLUGIN_FORMAT_MATRIX.json). All 196 indexed actions are mapped to primary target families and all 44 baseline Audio Unit registrations are retained alongside Loopmaker (eLmk), giving 45 identities. The 12 December ledger follows the combined Field controls. Each historical result stays bound to its original revision. Proposed modules are not allocated identities, builds, host verification or distribution claims. Run `python3 EchoelStudio/Support/CI/check_plugin_format_matrix.py` to check the pinned inventory and generated view before starting a format implementation; use `--write` only after re-auditing any changed inputs.

## Mission and stopping condition

Carry the musician's normal action from UI through `ProjectStore.perform`, the canonical serialized song, tempo/sample/media clocks and the correct audio/MIDI/video/spatial/haptic/network outputs, then prove it with independent decoding, actual receiver packets or device results. The **matrix is fully indexed** when every known action has a status and independent acceptance criterion; the **product is not complete** until those tests and actual platform deliveries pass. Never promote a row because a draft exists or a CI job was green.

1. Audit the current checkout and latest remote PR state before doing any work.
2. Run `python3 EchoelStudio/Support/CI/check_feature_matrix.py --paths` and `python3 EchoelStudio/Support/CI/test_feature_matrix.py`; correct matrix drift before coding features.
3. Read `EchoelStudio/FEATURE_MATRIX.json` (the one source) and `EchoelStudio/FEATURE_MATRIX.md` (its generated view; never edit it by hand, run `python3 EchoelStudio/Support/CI/feature_matrix_views.py --write` after changing the JSON), `EchoelStudio/CLAUDE.md` and the root `CLAUDE.md` plus `.claude/rules/*`.
4. Read private `echoelmusic-intern` **only if authorized and checked out**. Its default `Syng-merge-1` was README-only; pending private PR #3 has the memory and control plane. If absent, record inaccessible context. Do not publish, echo or infer private content.
5. For each row, check source ownership and exact candidate ref, then reproduce UI → song → clock → output, note independent evidence and device limit. Update rows only with dated test command, commit SHA and artifact. One bounded writer, reviewers read-only. Protected workflows, signing, release markers and merge require their own authorization.

## Snapshot sources — never assume branch inheritance

| Layer | Exact source | Decision |
|---|---|---|
| Product baseline | `main@034665ba74aeed02d8570b29101f5e60408d1662` | does **not** contain the complete draft stack |
| Historical Studio matrix | [PR #561](https://github.com/vibrationalforce/Echoelmusic/pull/561) `cafe4d036cda6a9e46760e1ad483c0a3e239ab9e` | original 62 capability lines; old statements may predate later fixes |
| 1.0 product | [PR #563](https://github.com/vibrationalforce/Echoelmusic/pull/563) `9d0e02f95e15a306c2eef6aea031277685022467` | integration after #558/#559/#560 and #562 |
| Multimedia work | [PR #565](https://github.com/vibrationalforce/Echoelmusic/pull/565) `4b5c2a986dfdb59df7bfeaeb88b7fccdb6aaf305` | 315-file candidate; not merged |
| Integrated candidate | [PR #569](https://github.com/vibrationalforce/Echoelmusic/pull/569) `8d95307b6557866163b743b35bbb79a1cdb7fd73` | REAPER/AAF/Watch/browser additions; our documentation branch is stacked here |
| Drum groove work | [PR #574](https://github.com/vibrationalforce/Echoelmusic/pull/574) `2ecfa446d56faadc0fc5c2011e1e804bdbe09fe1` | sibling branch, NOT included in #569 |
| MIDI phrase work | [PR #575](https://github.com/vibrationalforce/Echoelmusic/pull/575) `8b2041a1051e2558542e2fb67b6096932a6b6efb` | sibling branch, NOT included in #569 |
| Release convergence | [PR #601](https://github.com/vibrationalforce/Echoelmusic/pull/601) `28295d2652c8e862e0d861708c1c29d173f71a86` | integrated candidate since 2026-12-09; contains #569, #574, #575, #576, #588–#600; does not contain main's #548, #551, #602 |
| Apple processing | [PR #564](https://github.com/vibrationalforce/Echoelmusic/pull/564) | build 10098 is version 11.0.0, build 10101 is version 1.0 (`MARKETING_VERSION` changed on the candidate branch), so TestFlight lists them under two versions; 10101 VALID, its tester-group step failed with HTTP 403, user installation unconfirmed |
| Private governance | [private PR #3](https://github.com/vibrationalforce/echoelmusic-intern/pull/3) | private access, no implicit default-branch context |

## Read the source before claims

The historical `docs/dev/FEATURE_MATRIX.md` is a v10 matrix. The present feature matrix is an **evidence ledger** for Studio. The original source feature register in #561 is preserved as provenance; entries in the new ledger are reclassified and expanded. Do not delete the older historical record or silently change `docs/FORMAT.md`. Format 5 on older candidate notes and format 6/7 on newer candidates need separate codec tests and explicit migrations.

## Critical CI evidence: rebuild and independently inspect

**PR #565 Apple run [48078603714](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48078603714):**
- Native macOS app and AUv3, visionOS/tvOS roles and shared libraries compiled unsigned; no real device acceptance.
- **Watch paired iPhone** job failed: original remote Play request timed out, UI showed `Playing on iPhone`, but command acknowledgement was `Unconfirmed play`. Trace exact command ID, lease, retry and transport state on paired devices. #569's Watch reconnection work and #573 runner probe cannot be presumed to fix it without passing the original acceptance.
- **Media reference** failed `EchoelStudio/Support/MediaAcceptance/verify-stage-hap.py` on `len(reference) >= len(result)-2`. Decode HAP frames, compare image sequence size and PTS; do not bless a rendered movie just because a file was created. Watch for encoder platform variation, but diagnose with actual image/reference output first.

**PR #569:** Linux + browser mixer + secret scan passed in the last observed PR snapshot; exact Apple build and host tests remain separate. REAPER project in REAPER 7.86 decoded sample-exact against source stereo stem sums (268,800 and 293,728 frames); AAF LibAAF independent reader verified four embedded channels and 1,174,912 PCM sample values; Avid Pro Tools / Media Composer still open. These are fixture-level assertions, not a universal compatibility guarantee.

**PR #574/#575:** rule-based groove/phrase composition in isolated drafts; do not mark as integrated until tested on a combined tree, reserialized, MIDI-decoded and round-tripped. Original ideas inspired by external software are implemented as own code, no copied samples/presets/source.

## Engineer-by-output matrix (what to observe)

| Musician result | Source/clock owners | Independent evidence |
|---|---|---|
| Compose/quantum idea | `IdeaEngine`, `CreativeSongTool`, `ProjectStore`, `TempoMap` | note-on pitch/velocity/timing/MPE export and one Undo; a two-qubit simulation makes no quantum-performance claim |
| Record and punch in | `RecordController`, `AudioEngine`, `InputRecorder` | decoded take PCM; sample-accurate playhead with permission, USB route change and background restart |
| Mix/master and AUv3 | Mixer, EchoelKernels/Host, AUv3 extension | PCM stem sum, loudness/TP, host enumerate, bypass, sample-rate changes, saved host project |
| Body/motion | opt-in sensor source, `ModulationInputs`, typed routes | actual motion/HR source validity, calibration/timeout neutrality; no health or therapy claims |
| Spatial and lighting | `SpatialObject`, ADM-OSC route, audio rendering, network senders | actual 3D XYZ/az/el and timestamp receiver capture; DMX packet and safe blackout; stereo pan ≠ full 3D |
| Film/VFX | `FilmStoryboard`, `VideoExportPlan`, `CheckedVideoFrames`, StageHap | decoded pixels/alpha/PTS, stable source names and NLE interchange; HAP CI currently red |
| On-device EchoelAI | typed song tools and on-device proposal model | model availability, no hidden network, preview/discard/apply, stale state rejection, bounded one-step Undo, hostile metadata remains data |
| Jam | `JamLink`/transport and correlated song time | two physical peers with differing versions, loss and rejoin, audible and protocol timing |
| Device ecosystem | native role targets + portable Core/DSP/Engine | exact unsigned compile vs signed binary vs device installation; on Android/Windows/Linux native app remains proposal |
| Release | Studio workflow, version and tester API | archive and plugin embed, App Store processing, tester group assignment, actual TestFlight install and device report |

## Platform honesty

- **iOS/iPadOS** app + single AUv3 extension exist on default; candidate #569 extends functionality; no blanket device certification.
- **macOS** native app and Mac AUv3 are draft unsigned build artifacts. Real DAW hosts and signing open.
- **watchOS** companion code exists in draft; paired Play/Stop ACK is a red acceptance test.
- **visionOS/tvOS** candidate native roles compile; hardware UX/visual/audio validation not proven.
- **Web** candidate browser editor adjusts song/track metadata, pan/mute/solo/initial tempo; it is **not** a browser DAW/audio engine.
- **Linux** portable package CI is not a distributable workstation. **Windows/Android** native applications are not proved.
- **VST3/CLAP** discussions or adjacent projects are not AUv3 binaries or a shipping format bridge; host/platform checks are separate.
- AirPods, AirPlay, external OSC/DMX, Ableton Link and mioXL/DIN performance require receiver/hardware evidence.
- CarPlay has no creative-interaction role while driving.

## Ralph loop: finite per-row progression

```text
1. Capture exact SHA and source/permission boundary.
2. Reproduce the normal musician action.
3. Name the first observable failing edge (UI / document / timebase / processor / output).
4. Write behavioral regression, patch one bounded cause.
5. Run exact build+tests and compare the external output to an independent reader.
6. If physical device/host absent: mark DEVICE_OPEN, preserve exact criterion, immediately take next independent row.
7. Update the row's six dimensions in the JSON with tested evidence (a device result goes into `device_host_acceptance.history` with date, build, commit, device, verdict, observation), regenerate the view, check validator, review diff.
8. Stop the integration cycle at an explicit release/signing/gated-file boundary. Do not invent green results or auto-merge.
```

**Definition of transparency done:** all known rows are uniquely listed (182 on 2026-12-09: the 130 of the earlier ledger plus 52 doors found in the #601 candidate) with musician action, evidence source, code-owner status or explicit missing mapping, exact candidate reference, status, independent acceptance and unresolved device/host gap. This does **not** mean these abilities are implemented or work. The machine ledger is designed for later measured updates; do not hardcode a success percentage.

## Six dimensions per row (schema v2, 2026-12-09)

Each row carries `dimensions` with exactly these keys: `implementation`, `integration`, `automated_tests`, `independent_validation`, `device_host_acceptance`, `distribution`. Every state used must be declared in `dimension_semantics`. `device_host_acceptance.current_candidate` stays `NOT_TESTED` until a device run of the current candidate exists; earlier builds go into `history`, so "never tested on a device" and "not yet tested on this candidate" stay different states. The validator fails when the Markdown is not exactly the rendering of the JSON. Rows added from the door inventory carry `ownership_check: PR601_TREE` and integration `DOOR_FOUND`: the title of a visible control (or a Shortcuts title, an accessibility label or action, or a keyboard shortcut) was found at the named file:line, nothing more; `check_feature_matrix.py --paths` checks that each line exists and carries a quoted title, an accessibility action or a keyboard shortcut. Such a row was set to on main, or in build 10101, only when every door line also stands there; a one-off migration outside this repository applied that rule on 2026-12-09, and neither the validator nor any script here checks it, so a later hand edit can break it unnoticed. Separately, the validator refuses a device result whose build is newer than `metadata.newest_valid_build`, whose date lies after the snapshot, that is out of build order, or (with `--paths`) whose commit did not change `EchoelStudio/RELEASE`; it runs in no workflow. Device results of earlier builds (10009 to 10088) are recorded per row with build and, where known, the source commit (one says UNMEASURED); none of them is a result for the current candidate.
