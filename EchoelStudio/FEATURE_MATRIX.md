# Echoelmusic Studio — Feature Transparency Matrix

<!-- GENERATED from FEATURE_MATRIX.json by Support/CI/feature_matrix_views.py — do not edit by hand. -->

**22 December 2026 · iPhone.** [10105 is VALID for internal testing](https://github.com/vibrationalforce/Echoelmusic/actions/runs/50901720433/job/157204572168). The [next candidate](https://github.com/vibrationalforce/Echoelmusic/commit/52ff560d54f730ad86f61bb0c9eba4fad01f982e) adds per-clip position, Arrange Only, direct track creation and loop selection. ST-014 and ST-019 have new package checks. Test on a phone with VoiceOver, Reduce Motion and external audio before reporting a performance result. The remaining rows retain their historical evidence.

**Repeat the offline loop rehearsal.** Run `bash EchoelStudio/Support/CI/loop-rehearsal.sh` on Linux with Swift 6.2.4. At 48 kHz and 256 frames per block, two hours of Bossa Nova exercise the Session source, cancellation and return over 899 wraps. Every block must contain finite samples, some signal and a peak below full scale. Measure iPhone deadlines, listening quality and USB recording separately.

**[Product vision and release decisions](PRODUCT_VISION.md)** · Draft #637. The latest bar-loop, live mapping and camera recovery policies passed local Core tests at `2de4dbde5`. The app controls and physical signal path still need Apple verification. Earlier candidate results below keep their original scope.

**Baseline 2026-12-12.** An evidence register for musicians and reviewers, not an App Store claim and not an assertion that the features work. The machine-readable source is [FEATURE_MATRIX.json](FEATURE_MATRIX.json); this page is generated from it by `Support/CI/feature_matrix_views.py`, and `Support/CI/check_feature_matrix.py` fails when the two differ.

[Product and release audit](PRODUCT_RELEASE_AUDIT_2026-12-12.md) covers the native code at `9d4bc335` and the [public site](https://echoelmusic.com/) at `5a33237f`. Historical device and source states below retain their original scope.

The release candidate starts at `main@8adc6e4b`. The [combined source](https://github.com/vibrationalforce/Echoelmusic/commit/acb2fb9bc21abaa2029485c94a1aae71ce22157e) includes #631 with Genesis, EchoelAI and touch controls, #612, #614, #622, #625–626, #628, #632–636. The feature rows retain their original evidence. The Field controls below were located again after integration. The website and product require separate distribution checks.

**Not a completion percentage.** Each action carries six separate dimensions. A step in one dimension never implies another: a file is not a feature, a green test is not a device result, and a VALID upload is not an installed app.

**Privacy boundary:** the private repository holds founder decisions and research. This public matrix holds only public technical facts and opaque references.

## Six dimensions per action

Every action is described in six dimensions. The states and their counts below are computed from the JSON; the rule that sets each state is written next to it.

### Implementation (`implementation`)

| State | Meaning | Rows |
|---|---|---:|
| `OWNER_PATH_ON_MAIN` | The mapped owner file exists on main; for a DOOR_FOUND row every door line also stands on main. A file is not the feature; see integration. | 159 |
| `OWNER_PATH_ON_CANDIDATE` | The mapped file or entry exists in the candidate tree pinned by the row. Shipping and device acceptance are recorded separately. | 12 |
| `DRAFT_UNMAPPED` | Draft work without a proven owner file on the candidate tree. | 3 |
| `PROPOSED` | Requirement or architecture intention only. | 13 |
| `RESEARCH` | Research or feasibility only; no implementation intended yet. | 5 |
| `DEFERRED` | Explicitly disabled or deferred for product safety. | 3 |
| `UNMEASURED` | Not measurable from this checkout (access missing). | 1 |

### Integration (`integration`)

| State | Meaning | Rows |
|---|---|---:|
| `ENTRY_PINNED` | A reachable UI entry, the canonical action path and behaviour tests were read in code. | 19 |
| `ENTRY_PARTIAL` | An entry exists, but part of the action or its tests is missing. | 45 |
| `DOOR_FOUND` | A door the musician can use was found in the referenced source: the title of a visible control, a Shortcuts action title, a VoiceOver action or a keyboard shortcut (file:line in the row). The path from it to the song and its tests is not traced. | 54 |
| `NO_ENTRY` | No entry point found for the musician action. | 5 |
| `NOT_TRACED` | The entry path has not been traced yet. Not a negative result. | 73 |

### Automated tests (`automated_tests`)

| State | Meaning | Rows |
|---|---|---:|
| `LINUX_CI_PASS_ON_CANDIDATE` | Every named test class lives in Core, DSP or Engine, and the Linux CI job on the #601 head passed. The app layer that calls them has no test target. | 45 |
| `TESTS_NOT_RESOLVED` | A test was named in the entry pin but no test class could be resolved to a file on the candidate. | 1 |
| `CI_FAILING` | A CI job covering this action failed on an earlier candidate; see release blockers. | 5 |
| `CI_PASS_EARLIER_CANDIDATE` | CI passed on an earlier candidate; not re-run on #601 for this action. | 4 |
| `NOT_TRACED` | No named test was traced to this action. | 124 |
| `BROWSER_ROUNDTRIP_PASS` | Chromium, Firefox and WebKit each passed the offline mixer fixture on the referenced PR revision. | 1 |
| `BROWSER_ACTION_PASS` | A browser exercised the listed musician action on local release-candidate files. Provider boundaries may use intercepted responses and are described in the row. | 7 |
| `LOCAL_PACKAGE_PASS` | Named Swift package tests passed on Linux on the stated product source. Native app UI and Apple hardware require separate acceptance. | 8 |
| `NATIVE_TEST_PENDING` | The executable acceptance test exists and still needs an Apple runner result on the named source. | 1 |

### Independent validation (`independent_validation`)

| State | Meaning | Rows |
|---|---|---:|
| `FILE_REFERENCE_HOST_OPEN` | A separate decoder or reference read the output file on a candidate; host and device remain. | 2 |
| `NONE` | No independent check of the result yet. | 190 |
| `BROWSER_OUTPUT_READ` | A separate reader decoded media, reopened an exported file or inspected actual browser focus, navigation or intercepted provider requests. | 4 |

### Device / host (`device_host_acceptance`)

| State | Meaning | Rows |
|---|---|---:|
| `PASS_EARLIER_BUILD` | Passed on a device or in a host with an earlier TestFlight build; not repeated on the current candidate. | 0 |
| `PARTIAL_EARLIER_BUILD` | Partly passed on a device with an earlier build. | 9 |
| `FAIL_EARLIER_BUILD` | Failed on a device with an earlier build; a fix has to be re-checked on a device. | 3 |
| `NEVER_TESTED_ON_RECORD` | No device or host result recorded for any build. | 184 |

### Distribution (`distribution`)

| State | Meaning | Rows |
|---|---|---:|
| `OWNER_PATH_IN_UPLOADED_BUILD` | The owner file existed in the source of VALID build 10101 (iOS, internal group, installation unconfirmed); for a DOOR_FOUND row every door line also stood there. A file is not proof the feature was in it. | 102 |
| `NOT_IN_UPLOADED_BUILD` | The owner file or a required DOOR_FOUND entry was absent from the source of historical build 10101. Later builds need a new comparison. | 51 |
| `NOT_DISTRIBUTED` | Proposed, research, deferred or unmapped: not in any build. | 38 |
| `TESTFLIGHT_GROUP_OFFER` | Apple reports an eligible tester group for each checked device category of this iOS build. | 1 |
| `FIX_NOT_IN_BUILD` | The named uploaded build predates the change for this action. | 4 |

## Device and host history

Results from devices and host apps, each with its TestFlight build and, where recorded, the source commit. `current_candidate` is separate: the #601 candidate has not been built for a device, so a result on an earlier build says nothing about it, and `NEVER_TESTED_ON_RECORD` means no result for any build was found.

Current candidate: `NOT_TESTED` 196.

| Date | Build | ID | Commit | Device / host | Verdict | What was observed |
|---|---|---|---|---|---|---|
| by 2026-10-21 | 10009 | ST-024 | UNMEASURED | iPhone, standalone | `FAIL` | In builds 10004 to 10009 the import of songs from the earlier app found nothing (no shared App Group). Not re-checked on a device since the App Group returned. |
| 2026-11-06 | 10062 | ST-143 | `1f94906fe` | iPhone, Bluetooth output | `PARTIAL` | Read from the diagnostics log; the visible Show Render Load control did not exist in this build. One 10 s window: render load peak 0.017, no gaps. Only one window. |
| 2026-11-06 | 10063 | ST-143 | `7f4093721` | iPhone, Bluetooth output | `PARTIAL` | Read from the diagnostics log; the visible Show Render Load control did not exist in this build. 10 min: render load peak at most 0.041, no gaps; after an interruption the engine ran again in 0.19 s. |
| 2026-11-10 | 10068 | ST-112 | `ad833f29a` | iPhone, in AUM | `PARTIAL` | The synth loaded in AUM with its name; the demo paused. |
| 2026-11-10 | 10069 | ST-001 | `d79780338` | iPhone, in AUM | `PARTIAL` | The Echoelmusic synth loaded in AUM and played for 40 s without a pause; the engine menu listed all engines, only one was played. Drums and sampler were not tried in a host. |
| 2026-11-10 | 10069 | ST-112 | `d79780338` | iPhone, in AUM | `PARTIAL` | The synth played in AUM without a pause and showed its controls. One of the extension's units in one host; reloading a saved host project was not tried; Ableton Live and REAPER not tried. |
| 2026-11-12 | 10073 | ST-131 | `46373a055` | iPhone, standalone | `FAIL` | Only Apple's units were listed; installed units of other makers were missing. |
| 2026-11-12 | 10073 | ST-164 | `46373a055` | iPhone, standalone | `FAIL` | No preview of a sample before import. |
| 2026-11-19 | 10083 | ST-141 | `1d14bc587` | iPhone, standalone | `FAIL` | During a 16-bar recording session the Flow tempo wandered. |
| 2026-11-20 | 10084 | ST-006 | `d96b3d805` | iPhone, standalone | `FAIL` | Under every effect 'Loading…' never cleared and Compare stayed grey. |
| 2026-11-20 | 10084 | ST-164 | `d96b3d805` | iPhone, standalone | `FAIL` | The sample preview in the sampler import did not play. |
| by 2026-11-25 | 10085 | ST-019 | `9bca3e127` | iPhone, standalone | `FAIL` | A 132-BPM loop duplicated into a 120-BPM song played off the beat. |
| 2026-11-27 | 10088 | ST-001 | `5fa5220b9` | iPhone, standalone | `PARTIAL` | A 16-bar song with keys, two drum tracks and the sampler played through; not every synth engine was played. |
| 2026-11-27 | 10088 | ST-006 | `5fa5220b9` | iPhone, standalone | `PARTIAL` | The effect chain worked inside Echoelmusic. No Echoelmusic effect was loaded in another host. |
| 2026-11-27 | 10088 | ST-014 | `5fa5220b9` | iPhone, standalone | `PARTIAL` | A 16-bar arrangement played through; Session scenes were not exercised. |
| 2026-11-27 | 10088 | ST-019 | `5fa5220b9` | iPhone, standalone | `PARTIAL` | Two loops played at the song tempo; the song tempo was not changed during the test. |
| 2026-11-27 | 10088 | ST-020 | `5fa5220b9` | iPhone, standalone | `PARTIAL` | The mixer opened; sends, returns and the master were not exercised. |
| 2026-11-27 | 10088 | ST-045 | `5fa5220b9` | iPhone, standalone | `PARTIAL` | Field styles and full screen worked; video and compositing were not exercised. |
| 2026-11-27 | 10088 | ST-131 | `5fa5220b9` | iPhone, standalone, four AUv3 of other makers | `PARTIAL` | Instruments and effects of other makers were listed and loaded with their own interface, presets and full size; reloading a saved preset was not observed. |

## Legacy evidence summary

The single evidence label from the 2026-12-08 audit is kept for continuity; rows added on 2026-12-09 carry SOURCE_CANDIDATE in it. It summarises; the six dimensions above decide.

| State | Meaning | Rows |
|---|---|---:|
| `SOURCE_CANDIDATE` | Evidence in a source candidate; not equivalent to merged main, host-verified or distributed. | 149 |
| `DRAFT_ONLY` | Draft PR or a capability represented in the draft; verify exact code and tests. | 3 |
| `INDEPENDENT_REFERENCE_CANDIDATE` | Independent file/decoder/software fixture passed on a candidate; full hardware/host acceptance remains. | 2 |
| `CI_PASS_CANDIDATE` | An identified candidate CI build passed; not signed or verified on physical device. | 7 |
| `PROPOSED` | Requirement/architecture intention, no proven implementation. | 13 |
| `RESEARCH_ONLY` | Inspiration or feasibility inquiry, no copied assets or shipping claim. | 5 |
| `MIXED` | Parts have different verification levels; do not treat entire row as delivered. | 10 |
| `DEFERRED` | Explicitly disabled or product-safety-deferred. | 3 |
| `BLOCKED_CI` | Observed failing CI; exact artifact/log and retest required. | 3 |
| `RELEASE_VALID_ACCESS_UNKNOWN` | Apple processing VALID but user availability/group access unconfirmed. | 0 |
| `BLOCKED_ACCESS` | Repository/context access missing at normal checkout, no automatic permission. | 1 |

## Source-of-truth and dependency chain

- main@071d3f86 → #558 candidate@8451887b
- #558 → #559 on-device AI@7eb6daa3 → #560 mapping@00762f40
- #560 → #562 signing@4df1376c → #563 product@9d0e02f9
- #563 → #565 acceptance@4b5c2a98 → #569 validation@8d95307b
- #569 → #574 Nerve-inspired groove@2ecfa446 (sibling draft)
- #569 → #575 Redux-inspired phrase@8b2041a1 (sibling draft)
- #561 feature register@cafe4d03 is separate and not automatically included in #569
- #590 watch-lost-status@e673a817d (contains #569) → #601 release convergence
- #601 merges #600, #591, #596, #598, #593, #594, #595, #597, #589 (+#588), #574, #575, #592 (+#576); #599 cherry-picked
- #601 merges main @570a34402 (no conflicts) and adds B4 purpose strings, B5 output-latency history and three interaction fixes
- #601 head @ac78f1bdc is the integration baseline of this snapshot; main @570a34402 does not contain it
- PR #631 combines the EchoelAI and touch candidate, the local creator tools at 4b95a7c3 and Genesis from #620 at 178366a1. The acquisition website is reviewed separately in #632 at cc622375. Apple device, real provider and sale acceptance remain open.

## Release and CI blockers

- **#601 candidate** (measured on head `c3118019f`, 2026-12-09): Linux (Core, DSP, Engine), the offline browser mixer in three engines, the secret scan and, in Apple platforms run [48319764136](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48319764136), the shared libraries for macOS, tvOS, visionOS and watchOS, the native Mac app with AUv3, the tv and vision roles and the Apple media export with its decoded reference passed. The paired Watch/iPhone transport job failed: the iPhone kept reporting no installed companion, and the Watch's receipt reports handshakeFailed ("Expected a connected, stopped iPhone."). Through that run the workflow had 84 runs on any branch, 58 of them cancelled; the Watch job ran to an end in 25, failed in 24 (one of them inside a run cancelled afterwards) and passed once (run 48150655788), so it is flaky or regressed, not an environment constant. In Echoel Studio run [48319764768](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48319764768) Core + DSP + Engine passed; the App job built and launched on the iOS Simulator and was stopped by its 40-minute limit during the Release device build, as on `92ede7e0f` before it. The PR Build Check of the earlier app fails at `swiftlint lint --strict` (36,069 violations across the earlier app, none on a line #601 changes).
- **#569 (contained in #601)**: Apple platforms run [48086358816](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48086358816) failed in two jobs: the paired Watch/iPhone transport test and the Apple media decoded-reference check. On the #601 head the media check passed; the Watch transport job still fails.
- On the #611 head, the [Apple platform run](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48510089782) passed both the paired Watch/iPhone simulator test and the Apple media render/decoder. The integrated candidate requires its own platform run.
- **TestFlight.** On 2026-12-10, the [read-only Apple group check](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48526866147) returned verdict 0 for 1.0 (10101). It found a group offering the iOS build in each checked device category: iPhone/iPad, Apple silicon Mac and Apple Vision Pro. The report measures an offer to a group. Installation and native Mac or visionOS binaries require separate evidence.
- **Private context**: founder decisions live in a private repository. Never claim implicit access.

## Actions by domain

Columns: the six dimensions, then the legacy evidence label and the branch the evidence came from. A row stays open until the ordinary UI path, the canonical song flow, the clock and an externally observed output have been checked.

### accessibility (4)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-181 | **VoiceOver magic tap** — Play or stop with a two-finger double tap | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-182 | **Keyboard shortcuts in the note editor** — Select all, duplicate, copy and paste notes with the keyboard | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-183 | **Scroll past parameter tiles without editing the song** — Swipe up or down from a Master Effects value, then adjust one value deliberately and undo it. | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `FIX_NOT_IN_BUILD` | `SOURCE_CANDIDATE` | [pr630](https://github.com/vibrationalforce/Echoelmusic/pull/630) |
| ST-188 | **Use the public site menu with a keyboard on a short screen** — Reach Features, Artist and Support directly with keyboard or touch, then use the logo to return home. Search the matrix or open groups without scripts. | `OWNER_PATH_ON_CANDIDATE` | `ENTRY_PARTIAL` | `BROWSER_ACTION_PASS` | `BROWSER_OUTPUT_READ` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `SOURCE_CANDIDATE` | [pr641Website](https://github.com/vibrationalforce/Echoelmusic/pull/641) |

### ai (12)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-049 | **16 rule-based Song Tools** — Song-Tool auswählen und vorgeschlagene Änderung mit Vorschau/Apply/Undo prüfen | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-050 | **Optional on-device language proposals** — On-device Sprachvorschlag erzeugen, Song-Aktion vor Übernahme kontrollieren | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `CI_PASS_CANDIDATE` | [pr560](https://github.com/vibrationalforce/Echoelmusic/pull/560) |
| ST-051 | **Atomic multi-action language plans** — Mehrere vorgeschlagene Änderungen als EIN atomisches Undo bearbeiten | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-052 | **Typed intent and prompt boundaries** — Manipulativen Clip-/Spurnamen in der Agenten-Songbeschreibung unverändert als Daten behandeln | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-053 | **Optional MLX inference** — Lokales MLX-Modell bei vorhandenem Gerät aktivieren und Latenz/Speicher messen | `RESEARCH` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `RESEARCH_ONLY` | [pr468](https://github.com/vibrationalforce/Echoelmusic/pull/468) |
| ST-054 | **Privacy-aware model routing** — Modellroute ohne implizite Cloud-Fallbacks wählen, verweigerten Zugriff bestätigen | `PROPOSED` | `NO_ENTRY` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-055 | **Two-qubit accent simulation** — Zweiqubit-Rhythmusidee erzeugen, MIDI-Ereignisse sichtbar machen, keinen Vorteil behaupten | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-091 | **Bounded multi-tool EchoelAI transaction** — Ask for ordered changes → preview → Apply once → Undo once | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-092 | **On-device language optionality** — Ask EchoelAI for a local model-generated proposal without network | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr624](https://github.com/vibrationalforce/Echoelmusic/pull/624) |
| ST-093 | **Song metadata as untrusted data** — Spurnamen gelangen nur als Daten in die Anfrage an EchoelAI (EchoelAIWire.prompt), nie als Anweisung | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-094 | **Quantum accent simulation** — Compose Idea → Interference Pulse → preview MIDI accents | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr558](https://github.com/vibrationalforce/Echoelmusic/pull/558) |
| ST-193 | **Find a production answer from reviewed repository sources** — Search for Genesis, inspect the editable-preview explanation and open its pinned source. A private operator may add separately reviewed repository cards. | `OWNER_PATH_ON_CANDIDATE` | `ENTRY_PARTIAL` | `BROWSER_ACTION_PASS` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `SOURCE_CANDIDATE` | [pr631Knowledge](https://github.com/vibrationalforce/Echoelmusic/pull/631) |

### arrangement (2)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-014 | **Arrangement, Session, clips, scenes** — In Arrange Spuren anlegen und Clips platzieren, in Session die Position jedes Loops lesen und zur Timeline zurückkehren | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LOCAL_PACKAGE_PASS` | `NONE` | `PARTIAL_EARLIER_BUILD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-019 | **Loop points and tempo following** — Takt 5 bis 8 ohne Ziehen wiederholen und einen Clip im Songtempo abspielen | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LOCAL_PACKAGE_PASS` | `NONE` | `PARTIAL_EARLIER_BUILD` | `FIX_NOT_IN_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |

### audio (2)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-001 | **Eleven synth engines, drums, sampler** — Instrument öffnen, einen der Synths wählen, Drums oder Sampler spielen und Ton hören | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `PARTIAL_EARLIER_BUILD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-002 | **Bass design and articulation** — Auf Bass-Spur Artikulation und Klang einstellen, speichern und erneut abrufen | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |

### bio (3)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-033 | **BLE heart strap, HRV, coherence, breath** — BLE-Gurt mit Puls, HRV/Kohärenz und Atmung verbinden, Unterbrechung messen | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-034 | **Camera pulse** — Den Kamerapuls als freiwillige Steuerung nutzen und den Klang nach Signalverlust weiterspielen | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `LOCAL_PACKAGE_PASS` | `NONE` | `NEVER_TESTED_ON_RECORD` | `FIX_NOT_IN_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-035 | **Apple Health heart rate** — Apple Health Quelle in dafür freigegebener Build-Konfiguration aktivieren | `DEFERRED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `DEFERRED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |

### clock (3)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-061 | **Native MIDI Clock, MTC and Stop** — MIDI Clock, MTC und Stop unter Last senden und Empfängerzustand beobachten | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-113 | **Ableton Link dual-node sync** — Run two Link SDK nodes and compare exported MIDI conductor | `DRAFT_UNMAPPED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `DRAFT_ONLY` | [pr572](https://github.com/vibrationalforce/Echoelmusic/pull/572) |
| ST-114 | **mioXL USB/DIN clock Stop under overflow** — Fill outgoing clock ring then stop external DIN/USB device | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |

### collaboration (1)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-186 | **Hand a viewing list to another musician** — Export public watch links and reopen them in a second browser window. | `OWNER_PATH_ON_CANDIDATE` | `ENTRY_PARTIAL` | `BROWSER_ACTION_PASS` | `BROWSER_OUTPUT_READ` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `SOURCE_CANDIDATE` | [pr631LiveTools](https://github.com/vibrationalforce/Echoelmusic/pull/631) |

### commerce (2)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-189 | **Open direct checkout in one action** — Select the approved instrument offer from the site to enter hosted checkout. | `OWNER_PATH_ON_CANDIDATE` | `ENTRY_PARTIAL` | `BROWSER_ACTION_PASS` | `BROWSER_OUTPUT_READ` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `SOURCE_CANDIDATE` | [pr632Website](https://github.com/vibrationalforce/Echoelmusic/pull/632) |
| ST-190 | **Restore the same instrument purchase across supported clients** — Link a purchase to a portable identity and restore it from an independently installed client. | `PROPOSED` | `NO_ENTRY` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `PROPOSED` | [pr632Website](https://github.com/vibrationalforce/Echoelmusic/pull/632) |

### composition (17)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-003 | **Chord-based bass composition** — Song → Compose → Idea, Akkord wählen, Bassvorschlag hören, als MIDI-Clip übernehmen, Undo | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-004 | **Kick-aware bass composing** — Kick-Clip auswählen und daraus passende Bassnoten vorschlagen, abspielen und übernehmen | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-048 | **Phrase continuation and composition planner** — MIDI-Phrase mit lokalem Composer fortsetzen, hörbar vorschauen, übernehmen und Undo | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-063 | **Groove Transfer** — Step Grid → Pad → Transfer Groove 25/50/100 %; undo | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr574](https://github.com/vibrationalforce/Echoelmusic/pull/574) |
| ST-064 | **Per-pad polymetric cycles** — Step Grid → Repeat Lane Cycle 3/5/7/8/12/16 | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr574](https://github.com/vibrationalforce/Echoelmusic/pull/574) |
| ST-065 | **Step retriggers ×1–16** — Step inspector → Hits ×1–16 → playback and MIDI export | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | main |
| ST-067 | **Redux-inspired phrase variations** — Notes/Steps → Compose → Phrase variation → Add Previewed Clip | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr575](https://github.com/vibrationalforce/Echoelmusic/pull/575) |
| ST-068 | **Safe reverse with CC/sustain** — Reverse notes only with guarded controller/sustain behavior | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr575](https://github.com/vibrationalforce/Echoelmusic/pull/575) |
| ST-069 | **Phrase half/double time and transpose** — Preview ±24 semitones, 25–200% velocity, half/double time | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr575](https://github.com/vibrationalforce/Echoelmusic/pull/575) |
| ST-072 | **Kick-guided bass phrase from notes** — Select kick clip → propose bass rhythm → hear first bar → Apply | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-144 | **Key, scale, tuning system and concert pitch** — Set the song's key, scale, tuning system and A4 reference | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-145 | **Find Key** — Detect the key from the song's material | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-146 | **Style presets** — Pick a style preset for the song | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-147 | **Cycle Tones and Sky views** — Open Cycle Tones, tune the song to it, browse the Sky view | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-148 | **Note tools** — Quantize, swing, humanize, strum, revoice, legato and transpose notes | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-149 | **Euclidean rhythm and rotate** — Fill a step row with an Euclidean rhythm and rotate it | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-191 | **Generate and audition a seeded Genesis composition** — Open Genesis, audition variations, lock selected parts and commit the chosen composition. | `OWNER_PATH_ON_CANDIDATE` | `ENTRY_PARTIAL` | `LOCAL_PACKAGE_PASS` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `SOURCE_CANDIDATE` | [pr631Genesis](https://github.com/vibrationalforce/Echoelmusic/pull/631) |

### connectivity (2)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-040 | **OSC, ADM-OSC, Art-Net, sACN** — OSC-/ADM-OSC-/Art-Net-/sACN-Verbindung aktivieren, Empfängerpakete messen, deaktivieren | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-116 | **Art-Net/sACN stage control** — Enable opt-in DMX network route and send cue to receiver | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |

### devices (1)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-036 | **Watch bridge and hand tracking** — Watch-Bridge und Handtracking nur mit Freigabe verbinden, Ausfall neutralisieren | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `CI_FAILING` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |

### drums (4)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-005 | **Expanded drum models, rim, cowbell, ride** — Drum-Kit öffnen, neue Kick-/Snare-/Rim-/Ride-Stimmen auswählen und Pattern spielen | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-066 | **Deterministic pad accents** — Step Grid → Vary Pad Accents → Undo | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr574](https://github.com/vibrationalforce/Echoelmusic/pull/574) |
| ST-070 | **TAL Drum-style sample-layer workflow assessment** — Select a kit, map slices/layers and preview before choosing original features | `RESEARCH` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `RESEARCH_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-071 | **Avant Samples sound-library rights intake** — Import properly licensed own samples into the existing sampler | `RESEARCH` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `RESEARCH_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |

### editing (6)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-157 | **Audio warp modes, halve and double** — Change a region's warp mode and halve or double its tempo | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-158 | **Snap to hits** — Align edits to detected transients | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-159 | **Markers** — Add, rename and jump to markers | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-160 | **Follow playhead** — Let the arrangement follow playback | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-161 | **Linked duplicates, make unique, consolidate, split** — Duplicate a clip linked, make it unique, consolidate or split clips | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-162 | **Convert audio to MIDI** — Turn an audio region into notes | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |

### effects (6)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-008 | **Factory presets, Vary, Randomize, XY** — Effekt-Preset öffnen, Vary/Randomize/XY anwenden und die Änderung mit Undo zurücknehmen | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-009 | **Granular Freeze and multiband limiter** — Granular Freeze oder Mehrband-Limiter aktivieren, Bypass und Speicherzustand vergleichen | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-010 | **Harmonizer and pitch correction** — Harmonizer an Songtonart binden oder eigene Tonart wählen, Tonhöhenkorrektur hören | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `TESTS_NOT_RESOLVED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-011 | **Live EQ and Deepmaster Live** — Live EQ und Deepmaster als Insert wählen und die Wirkung bei konstantem Pegel prüfen | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-012 | **Channel vocoder and spectral analysis** — Vocoder-Spur oder Spektralanzeige öffnen und über den normalen Songweg abhören | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-013 | **Convolution insert** — Faltungs-Impuls laden; der Raum klingt im Export und nach Bake Effects (nicht bei der Wiedergabe), Song erneut laden | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |

### export (3)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-021 | **WAV, stems, MIDI, loudness, true peak** — Song als WAV, Stems und MIDI exportieren, Lautheit und True Peak dekodiert prüfen | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-022 | **Audio bake/freeze and offline render** — Audio einfrieren oder offline bouncen, Medien neu laden und Samplegleichheit prüfen | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-171 | **Spatial headphone mix export** — Export a headphone render of the spatial mix | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |

### film (9)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-079 | **Film storyboard and proposal** — Film Director → storyboard/shot proposal → review before apply | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-080 | **Film brief to shot order** — Enter film brief, generate local draft, manually review shot order | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-081 | **Film shot rendering** — Render a storyboard shot to actual frames, audit frame content | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-082 | **Location sound and narration** — Add location audio or narration to film timeline | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-083 | **Tempo-aware OTIO/EDL frames for warped audio** — OTIO/EDL exportieren, wenn eine gewarpte Audio-Region Tempowechsel überspannt; Quell- und Zielframes bleiben erhalten | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-084 | **HAP stage movie reference** — Export staged HAP movie and compare decoded frames | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `CI_FAILING` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `BLOCKED_CI` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-085 | **HEVC with alpha compositing** — Export video with valid alpha frames and recomposite | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-086 | **Spherical video metadata** — Set spherical video metadata and export | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-087 | **Visible-frame flash limiter** — Run dynamic visual scene and export with flash-safe gating | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |

### governance (3)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-123 | **Claude private memory hub** — Read authorized private decisions and portfolio handover in separate repo | `UNMEASURED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `BLOCKED_ACCESS` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-124 | **Tool inspiration triage 2026-12-08** — Audit Redux, Nerve, TAL Drum, Toneflx, Relooped, Sonic Weapons, Avant Samples | `RESEARCH` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `RESEARCH_ONLY` | [pr574](https://github.com/vibrationalforce/Echoelmusic/pull/574) |
| ST-129 | **Canonical session and correlated timebase** — Edit one Song then trace musical/media time across all outputs | `PROPOSED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `PROPOSED` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |

### haptics (2)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-044 | **Beat/breath/audio haptics** — Beat-, Atem- oder Audio-Haptik aktivieren, Signal und Gerätelimits prüfen | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-117 | **Beat/field haptic real device mapping** — Turn on beat haptic, stop playback, verify no stale vibration | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr558](https://github.com/vibrationalforce/Echoelmusic/pull/558) |

### instrument (4)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-134 | **Arpeggiator** — Turn on the arpeggiator and set pattern and rate | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-135 | **Wavetable from a file or built-in shapes** — Load an audio file as a wavetable or pick a built-in shape | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-136 | **On-screen play surfaces** — Play Keyboard, Hex Keyboard, Drum Pads, Slice Pads or Chords on the screen | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-137 | **Field note grid** — Play notes on the Field grid and move its range | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |

### interop (11)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-047 | **NDI, Dante/AES67, HAP, VTX, XR** — Professionelle HAP/NDI/Dante/VTX/XR-Bühnenausgabe nur mit realem Adapter und Host testen | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `CI_FAILING` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-076 | **REAPER editable song and stems** — Export a REAPER project and open it in REAPER 7.86 | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `FILE_REFERENCE_HOST_OPEN` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `INDEPENDENT_REFERENCE_CANDIDATE` | [pr569](https://github.com/vibrationalforce/Echoelmusic/pull/569) |
| ST-077 | **Multi-stem AAF interchange (desktop script)** — Stems am Rechner mit scripts/export-studio-aaf.py (pyaaf2) als AAF verpacken; die App selbst schreibt kein AAF | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `FILE_REFERENCE_HOST_OPEN` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `INDEPENDENT_REFERENCE_CANDIDATE` | [pr569](https://github.com/vibrationalforce/Echoelmusic/pull/569) |
| ST-095 | **DAWproject song interchange** — Export DAWproject and open in external professional DAW | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-096 | **CMX EDL source identities** — Export clip edits without losing source file names/timecode | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-097 | **DaVinci Resolve interchange acceptance** — Open film EDL/FCPXML and audio stems in Resolve | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | main |
| ST-098 | **Houdini scene and attribute interchange** — Send scene/motion metadata to Houdini-compatible pipeline | `RESEARCH` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `RESEARCH_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-128 | **HAP VTX and NDI delivery** — Export or send media to specialist stage engines | `PROPOSED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `PROPOSED` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-174 | **OTIO timeline export** — Export the timeline for Resolve as OpenTimelineIO | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-175 | **Subtitle export** — Export subtitles as SRT or WebVTT | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-176 | **Share song file** — Share the song file; recorded body takes are left out unless phone motion is included on purpose | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |

### jam (3)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-057 | **Nearby Jam** — Nearby Jam mit zwei Geräten starten, gemeinsame musikalische Zeit messen | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-058 | **Musical cues** — In Jam ein musikalisches Cue verschicken und auf alter/neuer Gegenstelle prüfen | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-059 | **Worldwide audio/video Jam** — Verteilten Audio-/Video-Jam über WAN nur mit gemessener Latenz und Datenschutz | `PROPOSED` | `NO_ENTRY` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |

### mastering (1)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-169 | **Mastering style** — Choose a mastering style for the master chain | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |

### media (5)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-163 | **Media browser with similar sounds** — Browse indexed sounds, find similar ones and import them | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-164 | **Sample preview before import** — Hear a sample before importing it | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `FAIL_EARLIER_BUILD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-165 | **Camera video take** — Record a video take in the app, set white balance and switch camera | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-166 | **Video import** — Import a video from Photos or Files | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-167 | **Video colour** — Auto-enhance a video region or match its colour to another | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |

### midi (10)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-017 | **MIDI/MPE/UMP** — MIDI/MPE-Controller spielen, Performance aufzeichnen und MIDI-/UMP-Daten prüfen | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr569](https://github.com/vibrationalforce/Echoelmusic/pull/569) |
| ST-018 | **Piano roll, lasso, automation, keyboard** — Notes-Editor öffnen, Noten markieren, Lasso und Automation benutzen, Undo und Accessibility | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-073 | **14-bit pitchbend and controllers preserved** — Import MIDI controller phrase, edit, save and export | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-074 | **MIDI 2.0 performance retention** — Record or import UMP-compatible events and preserve expression | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-075 | **DAWproject MIDI channels and pan** — Export project with per-track MIDI channels and pan automation | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-150 | **MIDI Learn** — Map a hardware control to a parameter or a scene | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-151 | **Follow MIDI clock and chase MTC** — Slave the transport to external MIDI clock or timecode | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-152 | **Network MIDI sessions** — Connect to a network MIDI session | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-153 | **Live MIDI thru** — Einen MIDI-1.0-Controller an einen getrennten Hardware-Ausgang durchreichen | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-154 | **Share clip as MIDI file** — Export one clip as a .mid file | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |

### mixing (4)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-007 | **Key Input and sidechain** — Kompressor-Key-Input einer anderen Spur wählen und hörbares Ducking prüfen | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-020 | **Mixer, sends, return tracks, master** — Mixer öffnen, Sends/Returns und Master verändern, Audio vergleichen und zurücksetzen | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `PARTIAL_EARLIER_BUILD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-168 | **Mix analysis** — Analyse the mix, read suggestions and apply a master chain | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-170 | **Vocal chain preset** — Insert the vocal chain on a track | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |

### onboarding (1)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-180 | **Learn guide** — Open the built-in guide | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |

### platform (14)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-100 | **macOS song mix preview and export window (unsigned)** — Open an .echoel song in native Echoelmusic Mac app | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `CI_PASS_EARLIER_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `CI_PASS_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-101 | **visionOS spatial role** — Richtung und Abstand einer Spur in einem volumetrischen Fenster setzen (im Song gespeichert); kein Immersive Space | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `CI_PASS_EARLIER_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `CI_PASS_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-102 | **tvOS stage-monitor role** — Transportposition, Tempo und einen gesendeten Film auf Apple TV zeigen | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `CI_PASS_EARLIER_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `CI_PASS_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-103 | **Watch and iPhone command confirmation** — Play/Stop from paired Watch and verify acknowledged state | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `CI_FAILING` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `BLOCKED_CI` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-104 | **Watch transport retransmission candidate** — Retry lost Play/Stop ACK by exact command ID | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `CI_FAILING` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `BLOCKED_CI` | [pr569](https://github.com/vibrationalforce/Echoelmusic/pull/569) |
| ST-105 | **iPad multitasking and external devices** — Edit/record in split view with USB audio and keyboard | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-106 | **Android companion/app** — Open and play shared song in native Android client | `PROPOSED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-107 | **Windows native workstation** — Load same song and native audio/MIDI plug-ins on Windows | `PROPOSED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-108 | **Linux native workstation** — Run full app UI and audio/MIDI backend on Linux | `PROPOSED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-109 | **Full browser authoring and audio engine** — Compose/record/export complete song in browser | `PROPOSED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `PROPOSED` | [pr569](https://github.com/vibrationalforce/Echoelmusic/pull/569) |
| ST-125 | **AirPods and headphone motion** — Use head pose for spatial monitor only after opt-in | `PROPOSED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-126 | **AirPlay/external screens** — Route stage picture and sound to external display without lost sync | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | main |
| ST-127 | **CarPlay safe limited role** — Avoid operating creative audio/video tools while driving | `DEFERRED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `DEFERRED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-178 | **Siri and Shortcuts actions** — Run play, stop, tempo, track, scene, key, mute and stem-export actions from Shortcuts | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |

### plugins (10)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-006 | **38 standard effects** — AUv3 in AUM oder anderem Host öffnen, Instrument oder Effekt instanziieren, Projekt wieder öffnen | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `PARTIAL_EARLIER_BUILD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-099 | **macOS AUv3 instrument/effect extension** — Open native Mac host and instantiate original AUv3 units | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `CI_PASS_EARLIER_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `CI_PASS_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-110 | **VST3 desktop plug-in binaries** — Load own Synth/FX plug-ins in VST3 host on Windows/macOS/Linux | `PROPOSED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-111 | **CLAP desktop plug-in binaries** — Load own Synth/FX plug-ins in CLAP compatible host | `PROPOSED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-112 | **Ableton Live / AUM / REAPER host acceptance** — Open host project containing Echoelmusic plug-in and reload state | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `PARTIAL_EARLIER_BUILD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `MIXED` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-131 | **Hosting other makers' AUv3 instruments and effects** — Load another maker's instrument or effect, open its interface, save a preset and reload the plugin | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `PARTIAL_EARLIER_BUILD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-132 | **A/B compare of effect settings** — Zwei Einstellungen eines Effekts oder Instruments während der Sitzung vergleichen (nicht im Song gespeichert) | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-133 | **Plugin pack purchase and restore** — Plugin-Seite öffnen (Kauf und Wiederherstellen erscheinen erst, wenn PluginUnlock.isOnSale true ist) | `DEFERRED` | `NO_ENTRY` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `DEFERRED` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-195 | **Play my own MIDI phrase through Loopmaker** — Load the instrument, play notes and rests, choose a manual key or use incoming MIDI, then move between sound worlds or enable heart-rate modulation. | `OWNER_PATH_ON_CANDIDATE` | `ENTRY_PARTIAL` | `LOCAL_PACKAGE_PASS` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `SOURCE_CANDIDATE` | [pr631WorkstationHost](https://github.com/vibrationalforce/Echoelmusic/pull/631) |
| ST-196 | **Preview and export my song with installed Audio Units on macOS** — Open my .echoel song with active AU instruments or track and master effects, listen to the preview and export the mix. | `OWNER_PATH_ON_CANDIDATE` | `ENTRY_PARTIAL` | `NATIVE_TEST_PENDING` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `SOURCE_CANDIDATE` | [pr631WorkstationHost](https://github.com/vibrationalforce/Echoelmusic/pull/631) |

### project (2)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-023 | **Library, .echoel, Undo/Redo** — Song speichern, schließen, erneut öffnen und mehrfach Undo/Redo ausführen | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-024 | **10.79 migration** — Einen 10.79-Take (Import 10.79 Take…) oder einen Song der früheren App aus der App Group übernehmen, prüfen und speichern | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `FAIL_EARLIER_BUILD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |

### quality (5)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-056 | **Fixed evaluator** — Deterministischen Evaluator mit festen Song-/Audiofixtures erneut laufen lassen | `OWNER_PATH_ON_MAIN` | `NO_ENTRY` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-118 | **RT-1 render-thread hazard census** — Scan allocation, lock, ARC, ObjC and I/O from render callback | `PROPOSED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `PROPOSED` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-119 | **RT-2 offline timing harness** — Render fixed song at 44.1/48/96 kHz with multiple block/channel sizes | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-143 | **Render load meter and device stability** — Show the render load while playing; playback resumes after an interruption | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `PARTIAL_EARLIER_BUILD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-179 | **Self-test report and diagnostics sharing** — Run the self-test and share a report | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |

### recording (4)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-015 | **Audio recording and monitoring** — Audio-Eingang wählen, Monitoring/Record starten, Take hören und gespeicherte Datei prüfen | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-016 | **Punch-in while playing** — Während laufender Wiedergabe aufnehmen und die Aufnahme samplegenau prüfen (kein Punch-In-Bereich) | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-155 | **Take lanes and comping** — Record several takes and comp them | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-156 | **Loop record** — Record repeatedly over the loop range | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |

### release (3)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-120 | **TestFlight build 1.0 (10101) presence** — Confirm Apple processing and accessible tester-group installation | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `TESTFLIGHT_GROUP_OFFER` | `MIXED` | main |
| ST-121 | **Apple certificate preservation** — Sign a studio archive without revoking existing dev certificates | `DRAFT_UNMAPPED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `DRAFT_ONLY` | [pr562](https://github.com/vibrationalforce/Echoelmusic/pull/562) |
| ST-122 | **Xcode 27 iOS and Watch acceptance** — Compile integrated candidate and paired Watch on Xcode 27 runner | `DRAFT_UNMAPPED` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `DRAFT_ONLY` | [pr573](https://github.com/vibrationalforce/Echoelmusic/pull/573) |

### security (1)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-130 | **Audio/video privacy and opt-in network** — Enable only selected sensor/network access, revoke and inspect packets | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |

### sensors (8)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-026 | **ModulationRoute, 64 route limit** — Ein Live-Signal einem Klangparameter zuordnen und die Tiefe direkt ändern | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `LOCAL_PACKAGE_PASS` | `NONE` | `NEVER_TESTED_ON_RECORD` | `FIX_NOT_IN_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-027 | **Phone Motion and smoothing** — Bewegungsquelle aktivieren, Telefon kippen, Glättung und Neutralisierung beim Ausfall beobachten | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-028 | **12 mapping presets and suggestions** — Factory-Mapping-Preset wählen, Vorschau, Apply, Discard und Undo ausführen | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `CI_PASS_CANDIDATE` | [pr560](https://github.com/vibrationalforce/Echoelmusic/pull/560) |
| ST-029 | **Stereo tilt XY** — Tilting XY für Pan/Filter wählen, Mitte neutral lassen und gespeicherte Routen bewahren | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-031 | **Shake percussion/freeze events** — Telefon bewusst schütteln, genau einen ausgewählten Schlag oder Freeze-Effekt auslösen | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-032 | **Calibration and sensor fusion** — Sensor nullen/kalibrieren und Mehrfachquellen nur bei Einwilligung zusammenführen | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-089 | **Recorded phone motion take** — Opt in to phone movement recording, replay captured motion | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-090 | **Shake triggers selected drum** — Schütteln spielt die Kick des gewählten Drum-Kits (Shake to Play Kick) | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |

### sound design (1)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-192 | **Save, reopen and morph Genesis Sound DNA** — Save a layered recipe, reopen it, change a morph position and replay the result. | `OWNER_PATH_ON_CANDIDATE` | `ENTRY_PARTIAL` | `LOCAL_PACKAGE_PASS` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `SOURCE_CANDIDATE` | [pr631Genesis](https://github.com/vibrationalforce/Echoelmusic/pull/631) |

### spatial (9)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-030 | **Spatial joystick with independent azimuth and elevation** — Telefon als räumlichen Joystick bewegen und Azimut UND Elevation separat am Empfänger prüfen | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-037 | **Headphone spatializer** — Headphone Space einschalten, Stereo-/Raumabbildung real mit Kopfhörern prüfen | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-038 | **Ambisonic encoding and rotation** — IAMF-Export (FOA) mit Soundfield-Rotation (IAMFExportView); keine Ambisonic-Aufnahme | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-039 | **SpatialScene, object trajectories and VBAP workstation controls** — Spatial-Objekte und Bewegungsbahnen bearbeiten, VBAP/Mehrkanal wiedergeben | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-041 | **ADM BWF object export** — ADM-BWF/BW64 exportieren und in unabhängigem Renderer Positionen und Metadaten auslesen | `OWNER_PATH_ON_MAIN` | `ENTRY_PINNED` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-042 | **IAMF export** — IAMF-Datei exportieren und in Referenzdecoder sowie Player wiedergeben | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-043 | **Immersive mastering workflow** — Mehrkanalmaster abhören und Ausgabeformat mit Referenzrenderer validieren | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-088 | **Spatial object motion at heard time** — Pan and position a track while transport is playing | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) |
| ST-115 | **ADM-OSC external rig interoperability** — Route track spatial position to independent ADM-OSC receiver | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |

### stage (1)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-177 | **Light show cues and DMX** — Build a cue list, place timeline cues, render DMX and share it as CSV | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |

### streaming (3)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-184 | **Rehearse social account and show setup with EchoelAI** — Prepare a fictional channel, review the show title, start, stop and reset the rehearsal. | `OWNER_PATH_ON_CANDIDATE` | `ENTRY_PARTIAL` | `BROWSER_ACTION_PASS` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `SOURCE_CANDIDATE` | [pr631LiveTools](https://github.com/vibrationalforce/Echoelmusic/pull/631) |
| ST-185 | **Watch multiple streams on a second screen** — Add a video, a YouTube watch link and a Twitch channel. Choose when to connect each player. | `OWNER_PATH_ON_CANDIDATE` | `ENTRY_PARTIAL` | `BROWSER_ACTION_PASS` | `BROWSER_OUTPUT_READ` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `SOURCE_CANDIDATE` | [pr631LiveTools](https://github.com/vibrationalforce/Echoelmusic/pull/631) |
| ST-187 | **Find a destination and set up Mixcloud** — Search Add Destination, select Mixcloud and review the required key and transport. | `OWNER_PATH_ON_CANDIDATE` | `ENTRY_PARTIAL` | `LOCAL_PACKAGE_PASS` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `SOURCE_CANDIDATE` | [pr631LiveTools](https://github.com/vibrationalforce/Echoelmusic/pull/631) |

### transport (5)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-138 | **Click and count-in** — Set click level, click sound and count-in bars | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-139 | **Tempo calculator with tap** — Tap a tempo and convert note values to milliseconds | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-140 | **Tempo and meter changes** — Add tempo and time-signature changes along the song | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-141 | **Follow Pulse tempo (Flow)** — Let the song tempo follow the pulse in small steps | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `FAIL_EARLIER_BUILD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-142 | **Headphone offset calibration** — Measure and set the output latency offset | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |

### video (3)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-025 | **Subtitles, transcription and sample slicing** — Subtitles/Transcribe oder Sampler Slice öffnen, Eingaben in echten Clips testen | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-045 | **Field visuals, video and composite** — Field und Video-/Compositing-Ansicht starten, Bild und Audio in der Zeit prüfen | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `PARTIAL_EARLIER_BUILD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |
| ST-046 | **H.264/HEVC, RTMP/RTMPS** — H.264/HEVC ausgeben oder Streaming starten und Decodierbarkeit/Empfang bestätigen | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `LINUX_CI_PASS_ON_CANDIDATE` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) |

### visual (3)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-172 | **Field meter looks** — Show the phase, partials, spectrum and scope looks | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-173 | **Kaleidoscope and blend** — Mirror a Field look and blend it with another | `OWNER_PATH_ON_MAIN` | `DOOR_FOUND` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `OWNER_PATH_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr601](https://github.com/vibrationalforce/Echoelmusic/pull/601) |
| ST-194 | **Pan my own mono WAV across a stereo field** — Choose a local mono 16-bit PCM WAV of up to 60 seconds, select a direction, audition, then save stereo PCM in the browser. | `OWNER_PATH_ON_CANDIDATE` | `ENTRY_PARTIAL` | `BROWSER_ACTION_PASS` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_DISTRIBUTED` | `SOURCE_CANDIDATE` | [pr631Knowledge](https://github.com/vibrationalforce/Echoelmusic/pull/631) |

### web (3)

| ID | Musician action / feature | Impl. | Integr. | Tests | Indep. | Device / host | Distr. | Evidence | Source |
|---|---|---|---|---|---|---|---|---|---|
| ST-060 | **Browser creative workspace** — Song im Web öffnen, bearbeiten, als Kopie exportieren und in nativem Studio laden | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr569](https://github.com/vibrationalforce/Echoelmusic/pull/569) |
| ST-062 | **One Clock web page** — Die Seite one-clock.html erklärt die gemeinsame Uhr; sie misst keine Zeitabweichung | `OWNER_PATH_ON_MAIN` | `ENTRY_PARTIAL` | `NOT_TRACED` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `SOURCE_CANDIDATE` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) |
| ST-078 | **Offline browser mixer roundtrip** — Open .echoel → pan/mute/solo/tempo edit → export copy → reopen native | `OWNER_PATH_ON_MAIN` | `NOT_TRACED` | `BROWSER_ROUNDTRIP_PASS` | `NONE` | `NEVER_TESTED_ON_RECORD` | `NOT_IN_UPLOADED_BUILD` | `CI_PASS_CANDIDATE` | [pr629](https://github.com/vibrationalforce/Echoelmusic/pull/629) |

## Entry-point pins

Rows ST-001 to ST-130 were read on the #569 tree, which #601 contains: PINNED = a reachable UI entry and behaviour tests exist; PARTIAL = part of the action is missing or untested; NOT_FOUND = no entry point. Rows from ST-131 on were added on 2026-12-09 from the #601 tree and carry DOOR_ONLY: a door was found, nothing behind it was traced. A pin is not a replay, not CI on that tree and not a device result. SoundPanel line numbers and DOOR_ONLY references in StudioView and EffectsView follow the current source. Historical revisions and test results remain tied to their original scope.

Counts: DOOR_ONLY 54, NOT_FOUND 4, PARTIAL 32, PINNED 13, PINNED_CORE 6.

- ST-001 `PINNED` — entry=App/Views/SoundPanel.swift:301 engine picker, App/Instrument/InstrumentSurface.swift:272 path=ParameterWriter.swift:56 store.perform(.setParameter) tests=SynthKernelTests testEveryStoredEngineIndexPlaysItsEngine, SynthEngineTests testEveryEngineSoundsAndStaysFinite, InstrumentPathTests. World Rhythms is a separate sampler draft. Open Sound → Drums or Sampler → World Rhythms (App/Views/SoundPanel.swift:115). In WorldRhythmView, preview a cycle, add a new eight-pad kit or append notes to an existing sampler. WorldRhythmTests, WorldPercussionTests, WorldKitTests, WorldKitExpressionTests and WorldRhythmRenderTests cover parts of this path. Earlier CI, device and upload results exclude this draft.
- ST-002 `PARTIAL` — entry=App/Views/SoundPanel.swift:282 preset menu path=.loadInstrumentPreset tests=BassLineTests, InstrumentTests; no own-preset save for built-in synth, no save/recall test
- ST-004 `PINNED` — entry=App/Views/IdeaView.swift:78 Bass rhythm path=IdeaEngine.swift:135 -> documents.attempt -> store.perform tests=IdeaEngineTests; audition untested
- ST-007 `PINNED` — entry=App/Views/StandardEffectPanel.swift:36 KeyInputField path=.setInsertKeyInput tests=KeyInputTests (4, >10 dB duck), CompressorKeyKernelTests, SquishKeyKernelTests, InsertTests
- ST-008 `PARTIAL` — entry=StandardEffectPanel.swift:89 Vary, :45 Randomize, :64 XY Pad tests=RandomizeEffectTests, EffectPresetGeneratorTests, EffectPadTests, EffectVariationTests undo of Vary and of a chosen preset untested; EffectPresetsTests (macOS-only EchoelHostTests) covers choose and Vary
- ST-009 `PARTIAL` — entry=App/Views/EffectsView.swift:256 add, :210 bypass tests=GranularFreezeKernelTests, MultibandLimiterKernelTests, StoredNamesTests, InsertTests no audible bypass test, no freeze state reload test
- ST-010 `PINNED` — entry=StandardEffectPanel.swift:110/136 Use Song Key path=writer.setGroup tests=EffectKernelTests, PitchCorrectorTests, HarmonizerTests, HarmonyStyleTests; StandardEffectUnitTests (song key through the host) runs only in the macOS EchoelHostTests
- ST-013 `PARTIAL` — entry=App/Views/EffectsView.swift:33, App/Views/EffectsView.swift:60 tests=ConvolutionRenderTests renders only in export and Bake Effects, never live
- ST-014 `PARTIAL` — App/Views/ArrangeView.swift:347 Link Clip at End → Arranging.appendClip → DocumentController.attempt. App/Views/SessionView.swift:265 Read Loop Position → SessionLoopPosition using LaunchReport.tick and heardTick. Physical play, return, save and reopen.
- ST-016 `PARTIAL` — entry=StudioView.swift:1084 record path=RecordController.record tests=RecordingTests, LoopRecordingTests, TakeCompTests, CountInTests; no audio punch-in/out range (NOT_FOUND), no record-while-playing test; the named tests do not test punch-in
- ST-017 `PINNED` — entry=StudioView.swift:2057/2042 MIDI 2.0 (UMP) toggles path=MIDIInput -> RecordController -> keepMPEPerformance tests=MIDI2PerformanceTests, MPEPerformanceTests, UMPTests, MPELiveThruTests, MPEZoneTests
- ST-018 `PARTIAL` — entry=App/Views/ClipEditorView.swift:621 Lasso tests=NoteSelectionTests, NoteEditingTests, StepEditingTests, AutomationTests, AutomationPointEditsTests keyboard bindings untested
- ST-019 `PINNED` — entry=App/Views/SessionView.swift:243 Loop Points -> LoopPointsView.swift:143 path=documents.attempt "Change Loop Points" tests=LoopPointsTests, ClipWarpTests, AudioClipLoopPointsTests, ClipWarpPlaybackTests
- ST-020 `PARTIAL` — entry=App/Views/MixerView.swift:210 (fader) and :128 (master), sends App/Views/MixerChannelDetail.swift:81 behind :243 (Details) path=ParameterWriter tests=SendTests, EngineCoreTests, StemRenderTests, DelayCompensationTests, MixModulationTests reset action and master fader audio change untested
- ST-021 `PARTIAL` — entry=StudioView.swift:1623 Export WAV, :1625 Export Stems, :1629 Export MIDI tests=ExportTests loudness and true peak not decoded by an independent tool
- ST-022 `PARTIAL` — entry=StudioView.swift:1623 Export WAV, :1625 Export Stems, ArrangeView Bake path=DocumentController.exportWAV, bakeEffects :2678 -> RegionBake.render tests=ExportTests, RegionBakeTests, RegionBakingTests no reopen-baked sample equality; no freeze action
- ST-023 `PINNED_CORE` — entry=StudioView.swift:590/588 undo/redo, :1512 open path=ProjectStore.undo/redo, DocumentController.open, saveNow tests=ProjectStoreTests, ProjectLibraryTests, ProjectCodecTests DocumentController only via harness
- ST-026 `DOOR_ONLY` — door=App/Views/ModulationViews.swift:163, App/Views/MixerChannelDetail.swift:125, App/Views/MixerChannelDetail.swift:123 → Modulation.newRoute → setModRoute → EngineSnapshot Check direct access and status with VoiceOver and large text on iPhone. Verify real sensor loss and recovery during playback.
- ST-028 `PINNED` — entry=App/Views/MappingPresetView.swift:79/87/101/105 path=MappingPreset.preview -> Preview.apply -> store.perform tests=MappingPresetTests (5, 12 presets)
- ST-031 `PARTIAL` — entry=BodySourceMenu.swift:87 Shake to Play Kick path=PhoneMotionSource.selectShakeTrack :93, ShakeTrigger.take tests=ShakeTriggerTests (3, detector only); no freeze option
- ST-032 `PARTIAL` — entry=MappingPresetView.swift:46/55, SpatialObjectView.swift:35 tests=PointingCalibrationTests, BodyChannelTests S03; multi-source fusion NOT_FOUND (sources exclusive)
- ST-033 `PARTIAL` — entry=BodySourceMenu.swift:46 path=HeartRateStrap.swift tests=HeartRateMeasurementTests, HRVCoherenceTests, BreathEstimatorTests, StrapBeatHistoryTests, BodySourceLogTests; no end-to-end CoreBluetooth test
- ST-034 `DOOR_ONLY` — door=App/Body/BodySourceMenu.swift:57 Real hardware must distinguish poor signal from a stalled capture. Confirm neutral modulation during loss, recovery after interruption, explicit failure on exhaustion and a clean manual restart.
- ST-036 `PARTIAL` — entry=Native/Watch/EchoelWatchApp.swift:29/32, App/Connections/WatchRemoteMenu.swift path=WatchTransportRemote.command -> WatchTransportController.receive tests=WatchTransportAcceptance (watch-pair.sh), WatchStatusDelivery/check.sh (+lost, #590); hand tracking NOT_FOUND
- ST-039 `PARTIAL` — entry=MixerChannelDetail.swift:89 behind MixerView.swift:243 (Details) -> SpatialObjectView :53/54/57 tests=SpatialObjectTests; no VBAP, no trajectory editor
- ST-041 `PINNED_CORE` — path=ADM export tests=ADMExportTests no host import recorded
- ST-043 `PARTIAL` — entry=App/Views/StudioView.swift:1742 path=DocumentController.exportImmersive :1413 tests=ADMExportTests the Apple iamfdec reference decode runs only in the macOS media job and failed on #569
- ST-044 `PARTIAL` — entry=FieldWindow.swift:159 Beat Haptics tests=FieldHapticsTests (4, fake output); breath/audio haptics NOT_FOUND
- ST-045 `PARTIAL` — entry=VideoWindow StudioView.swift:233 path=VideoMonitor.step (heardPosition) tests=VideoPlanTests, FieldTests; no measured A/V sync
- ST-046 `PARTIAL` — entry=VideoExportView.swift:61/81, StreamingView.swift:48 tests=StreamLifecycleTests, StreamingTests, harness ffprobe decode of field-h264/hevc.mp4; no RTMP server receive test
- ST-047 `PARTIAL` — entry=EchoelStudio/App/Agent/FilmDirectorView.swift:215 path=FilmHapExport.render (App/Agent/FilmHapExport.swift:48) tests=acceptance runner only (Support/MediaAcceptance/FilmDirectorAcceptance.swift:85, verify-stage-hap.py); NDI/Dante/AES67/VTX not found
- ST-048 `PARTIAL` — entry=App/Agent/AgentView.swift:21 PhraseContinuationView; ClipCompositionView.swift:75 path=PhraseContinuation.preview -> CreativeSongTool.Preview.apply -> store.perform tests=PhraseContinuationTests, ClipCompositionTests PhraseContinuationView preview is text only, no audition test
- ST-049 `PINNED` — entry=App/Agent/SongToolsView.swift (Preview :21 Apply :40 Undo :52) path=CreativeSongTool.preview -> Preview.apply -> store.perform tests=CreativeSongToolTests; NOTE 15 tools in CreativeSongTool, matrix says 16
- ST-050 `PINNED` — entry=App/Agent/EchoelAILanguageView.swift:31/50/62 tests=EchoelAIProposalTests, EchoelAIWireTests door compiled only with the FoundationModels SDK on iOS 26 (AgentView canImport/#available); whether the 10101 SDK compiled it in is not recorded
- ST-051 `PINNED` — entry=App/Agent/EchoelAILanguageView.swift:31 Create Preview tests=EchoelAIProposalTests door compiled only with the FoundationModels SDK on iOS 26
- ST-052 `PARTIAL` — path=EchoelAIWire.prompt (Core EchoelAIWire.swift:102) tests=EchoelAIWireTests testSongAndRequestCannotBreakDataDelimiters, AgentToolsTests testSongNamesStayInsideSingleLineJSONStringValues escaping proven, not model behaviour; AgentTools.describe/songDataBlock unused in App
- ST-054 `NOT_FOUND` — no route selection, only on-device SystemLanguageModel
- ST-055 `PINNED` — entry=App/Views/IdeaView.swift:93 Interference Pulse tests=InterferencePulseTests, ClipCompositionTests ClipCompositionView door not in 10101
- ST-056 `NOT_FOUND` — developer tool (Core/Evaluation, compare.py); no musician entry and no workflow runs it
- ST-057 `PARTIAL` — entry=App/Jam/JamView.swift:70/73/164 tests=Engine JamTests (simulated link, 4); no real transport or device test
- ST-058 `PARTIAL` — entry=JamView.swift:221 path=JamSession.share (:310) tests=JamTests (4, names only); no test of JamSession.share itself App glue untested (no App test target); no real two-device transport test
- ST-059 `NOT_FOUND` — nearby only (JamLink.swift:28)
- ST-061 `PINNED_CORE` — path=EngineCore clock ring tests=ClockStopOverflowTests no hardware receiver observed
- ST-062 `PARTIAL` — entry=docs/one-clock.html button#sound :118; no tests; page cannot display time deviation
- ST-074 `PINNED` — entry=StudioView.swift:2057/2042 MIDI 2.0 (UMP) toggles tests=MIDI2PerformanceTests same owner and entry as ST-017
- ST-075 `PARTIAL` — entry=App/Views/StudioView.swift:1783 Export DAWproject tests=DAWprojectExportTests no host import of the exported file recorded
- ST-087 `PINNED_CORE` — path=App/Media/VideoExport.swift VideoFlashCells tests=VideoFlashCellsTests, ExportFlashGainsTests video monitor presentation (VideoFramePresentationTests) not in Linux packages
- ST-090 `PARTIAL` — entry=App/Body/BodySourceMenu.swift:87 Shake to Play Kick same door as ST-031
- ST-091 `PARTIAL` — entry=App/Agent/EchoelAILanguageView.swift:31 Create Preview tests=EchoelAIProposalTests same path as ST-051
- ST-092 `PARTIAL` — entry=App/Views/StudioView.swift:593 transport AI, App/Views/StudioView.swift:1519 Song menu, App/Agent/EchoelAILanguageView.swift:31 Create Preview same path as ST-050
- ST-093 `PINNED_CORE` — path=EchoelAIWire.prompt tests=AgentToolsTests, EchoelAIWireTests same path as ST-052
- ST-094 `PINNED` — entry=App/Views/IdeaView.swift:93 Interference Pulse tests=InterferencePulseTests, ClipCompositionTests same capability as ST-055
- ST-095 `PARTIAL` — entry=App/Views/StudioView.swift:1783 Export DAWproject tests=DAWprojectExportTests no host import recorded
- ST-096 `PARTIAL` — entry=App/Views/StudioView.swift:1759 tests=EDLExportTests Resolve import not observed
- ST-097 `DOOR_ONLY` — door=App/Views/StudioView.swift:1842, App/Views/StudioView.swift:1852 Resolve import of the exported files not observed
- ST-114 `PINNED_CORE` — path=EngineCore clock ring tests=ClockStopOverflowTests no mioXL or other DIN/USB device observed
- ST-126 `DOOR_ONLY` — door=App/Field/FieldWindow.swift:390 A/V delay on the external display not measured
- ST-131 `DOOR_ONLY` — door=App/Views/SoundPanel.swift:136, App/Views/PluginBrowser.swift:140, App/Views/PluginInterfaceView.swift:78, App/Views/PluginInterfaceView.swift:143 path from this door to store.perform and its tests not traced
- ST-132 `PARTIAL` — entry=App/Views/CompareRow.swift:87 A/B buttons (labelled by side) path=DeviceComparison.toggle tests=DeviceComparisonTests comparisons live for the session only; the buttons carry no fixed label text
- ST-133 `NOT_FOUND` — door=App/Views/StudioView.swift:1676 lists the plugins; Buy and Restore Purchases sit inside if sale.isOn and never show while PluginUnlock.isOnSale is false not on sale
- ST-134 `DOOR_ONLY` — door=App/Views/ArpeggiatorSection.swift:25, App/Views/ArpeggiatorSection.swift:34 path from this door to store.perform and its tests not traced
- ST-135 `DOOR_ONLY` — door=App/Views/SoundPanel.swift:356, App/Views/SoundPanel.swift:365 path from this door to store.perform and its tests not traced
- ST-136 `DOOR_ONLY` — door=App/Views/PlayKeysView.swift:128 Keyboard and Chords surfaces have no own door; path to store.perform and tests not traced
- ST-137 `DOOR_ONLY` — door=App/Field/FieldGridView.swift:260 path from this door to store.perform and its tests not traced
- ST-138 `DOOR_ONLY` — door=App/Views/StudioView.swift:745, App/Views/StudioView.swift:774 path from this door to store.perform and its tests not traced
- ST-139 `DOOR_ONLY` — door=App/Views/StudioView.swift:1656, App/Views/TempoCalculatorView.swift:126 path from this door to store.perform and its tests not traced
- ST-140 `DOOR_ONLY` — door=App/Views/SongFrameSection.swift:27, App/Views/SongFrameSection.swift:51 path from this door to store.perform and its tests not traced
- ST-141 `DOOR_ONLY` — door=App/Views/StudioView.swift:1686 path from this door to store.perform and its tests not traced
- ST-142 `DOOR_ONLY` — door=App/Views/StudioView.swift:1677 path from this door to store.perform and its tests not traced
- ST-143 `DOOR_ONLY` — door=App/Views/StudioView.swift:1680 path from this door to store.perform and its tests not traced
- ST-144 `DOOR_ONLY` — door=App/Views/StudioView.swift:1927, App/Views/StudioView.swift:1934 path from this door to store.perform and its tests not traced
- ST-145 `DOOR_ONLY` — door=App/Views/StudioView.swift:1662, App/Views/KeyFinderView.swift:67 path from this door to store.perform and its tests not traced
- ST-146 `DOOR_ONLY` — door=App/Views/StyleView.swift:94 path from this door to store.perform and its tests not traced
- ST-147 `DOOR_ONLY` — door=App/Views/StudioView.swift:88, App/Sky/CycleTonesView.swift:418 path from this door to store.perform and its tests not traced
- ST-148 `DOOR_ONLY` — door=App/Views/ClipEditorView.swift:674, App/Views/ClipEditorView.swift:902 path from this door to store.perform and its tests not traced
- ST-149 `DOOR_ONLY` — door=App/Views/StepGridView.swift:128, App/Views/StepGridView.swift:148 path from this door to store.perform and its tests not traced
- ST-150 `DOOR_ONLY` — door=App/Views/StudioView.swift:663 path from this door to store.perform and its tests not traced
- ST-151 `DOOR_ONLY` — door=App/Views/StudioView.swift:2075, App/Views/TimecodeMenu.swift:60 path from this door to store.perform and its tests not traced
- ST-152 `DOOR_ONLY` — door=App/Views/StudioView.swift:2095, App/Views/StudioView.swift:2108 path from this door to store.perform and its tests not traced
- ST-153 `DOOR_ONLY` — door=App/Views/StudioView.swift:2159 path from this door to store.perform and its tests not traced
- ST-154 `DOOR_ONLY` — door=App/Views/ClipMIDIShareButton.swift:16 path from this door to store.perform and its tests not traced
- ST-155 `DOOR_ONLY` — door=App/Views/TakeLanesView.swift:95, App/Views/TakeLanesView.swift:94 path from this door to store.perform and its tests not traced
- ST-156 `DOOR_ONLY` — door=App/Views/StudioView.swift:716 Loop toggle plus Record; path to store.perform and its tests not traced
- ST-157 `DOOR_ONLY` — door=App/Views/RegionEditView.swift:172, App/Views/RegionEditView.swift:163 path from this door to store.perform and its tests not traced
- ST-158 `DOOR_ONLY` — door=App/Views/ArrangeView.swift:361 path from this door to store.perform and its tests not traced
- ST-159 `DOOR_ONLY` — door=App/Views/ArrangeView.swift:919, App/Views/ArrangeView.swift:1038 path from this door to store.perform and its tests not traced
- ST-160 `DOOR_ONLY` — door=App/Views/ArrangeView.swift:272 path from this door to store.perform and its tests not traced
- ST-161 `DOOR_ONLY` — door=App/Views/ArrangeView.swift:1562, App/Views/ArrangeView.swift:1566 path from this door to store.perform and its tests not traced
- ST-162 `DOOR_ONLY` — door=App/Views/ArrangeView.swift:1969 path from this door to store.perform and its tests not traced
- ST-163 `DOOR_ONLY` — door=App/Views/MediaBrowserView.swift:271, App/Views/MediaBrowserView.swift:93 path from this door to store.perform and its tests not traced
- ST-164 `DOOR_ONLY` — door=App/Views/MediaBrowserView.swift:523, App/Views/SoundPanel.swift:223, App/Views/SoundPanel.swift:500 SamplerFileChoiceTests covers destination validation. PreviewPlayerTests covers offline playback. Actual Files access and the complete route require an Apple build and iPhone.
- ST-165 `DOOR_ONLY` — door=App/Views/CameraTakeView.swift:90, App/Views/CameraTakeView.swift:116 path from this door to store.perform and its tests not traced
- ST-166 `DOOR_ONLY` — door=App/Views/TrackListView.swift:364, App/Views/TrackListView.swift:365 path from this door to store.perform and its tests not traced
- ST-167 `DOOR_ONLY` — door=App/Views/RegionColorView.swift:102, App/Views/RegionColorView.swift:109 path from this door to store.perform and its tests not traced
- ST-168 `DOOR_ONLY` — door=App/Views/MixAnalysisView.swift:52 path from this door to store.perform and its tests not traced
- ST-169 `DOOR_ONLY` — door=App/Views/EffectsView.swift:155 path from this door to store.perform and its tests not traced
- ST-170 `DOOR_ONLY` — door=App/Views/EffectsView.swift:310 path from this door to store.perform and its tests not traced
- ST-171 `DOOR_ONLY` — door=App/Views/StudioView.swift:1813 path from this door to store.perform and its tests not traced
- ST-172 `DOOR_ONLY` — door=App/Field/FieldWindow.swift:310, App/Field/FieldWindow.swift:346 Meter picker found in the Metal and fallback menus. Replay and output validation remain open.
- ST-173 `DOOR_ONLY` — door=App/Field/FieldWindow.swift:302, App/Field/FieldWindow.swift:296 path from this door to store.perform and its tests not traced
- ST-174 `DOOR_ONLY` — door=App/Views/StudioView.swift:1852 path from this door to store.perform and its tests not traced
- ST-175 `DOOR_ONLY` — door=App/Views/StudioView.swift:1871, App/Views/StudioView.swift:1875 path from this door to store.perform and its tests not traced
- ST-176 `DOOR_ONLY` — door=App/Views/StudioView.swift:1610, App/Views/StudioView.swift:1618 path from this door to store.perform and its tests not traced
- ST-177 `DOOR_ONLY` — door=App/Connections/LightShowView.swift:179, App/Connections/LightShowView.swift:186 path from this door to store.perform and its tests not traced
- ST-178 `DOOR_ONLY` — door=App/Intents/StudioIntents.swift:190, App/Intents/StudioIntents.swift:219 path from this door to store.perform and its tests not traced
- ST-179 `DOOR_ONLY` — door=App/Views/ReportView.swift:71, App/Views/ReportView.swift:93 path from this door to store.perform and its tests not traced
- ST-180 `DOOR_ONLY` — door=App/Views/StudioView.swift:1728 path and LearnGuideTests not traced to this door
- ST-181 `DOOR_ONLY` — door=App/Views/StudioView.swift:160 path from this door to store.perform and its tests not traced
- ST-182 `DOOR_ONLY` — door=App/Views/ClipEditorView.swift:640, App/Views/ClipEditorView.swift:1461 path from this door to store.perform and its tests not traced

## Independent trace contract and constraints

1. Identify the **exact** checkout, PR head, code owner and compiler/CI run. `main` is never inferred from a green draft job.
2. Reproduce the musician action via the ordinary UI. Every edit goes through `ProjectStore.perform`, the canonical song format, command catalog and undo chain.
3. Correlate the musical timebase with audio sample time, MIDI timestamps, film frame PTS, ADM/OSC/DMX output and haptics *when involved*. Missing clocks are an explicit blocker.
4. Check the actual output with a separate decoder or receiver. Do not equate unit tests or unsigned builds with hardware acceptance.
5. Keep real-time render free of allocations, locks, ObjC, network and file I/O. Preserve the stable song schema; migrate, never silently change a golden test.
6. Privacy: this public matrix contains **only public technical facts and opaque references**. Do not copy private documents or expose credentials.
7. Promotion is per dimension and auditable: record the exact SHA, build, command, output and date for each step. A device result names its build; a result on an earlier build never promotes the current candidate.
8. Audio-tool inspirations are workflow research only unless source, rights, implementation and a named PR are demonstrated; no proprietary DSP, samples or presets are copied.

See the [technical handover](FEATURE_MATRIX_HANDOVER.md) for branch selection and verification commands. TestFlight group availability and installation on hardware have separate evidence.
