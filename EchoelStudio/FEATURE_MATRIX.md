# Echoelmusic Studio — feature and acceptance matrix

The Studio 1.0 product candidate is [#563 at `9d0e02f95e15a306c2eef6aea031277685022467`](https://github.com/vibrationalforce/Echoelmusic/tree/9d0e02f95e15a306c2eef6aea031277685022467). Its Git tree is `36f06d38b30641836f79df78fd976b0d3fe0d9c4`. It preserves song format 5 and the app and AUv3 bundle IDs. The [signed Studio workflow](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47701353809/job/146245956482) uploaded 1.0 (10101) on December 6, 2026. App Store Connect reported `VALID` at 21:14:25 UTC for build `1e15804f-dcf1-4f7d-988f-c0e5a851afce`. App and AUv3 carry the same version and build. One manual dispatch on the tested commit performed the upload. The previous confirmed baseline was [11.0.0 (10098)](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47176834203/job/144529129105).

Audit date December 6, 2026. This register covers Studio source (S), candidate branches (C), historical code (H) and planned capabilities (P). Links within this file open the platform-probe branch. Use the [frozen product tree](https://github.com/vibrationalforce/Echoelmusic/tree/9d0e02f95e15a306c2eef6aea031277685022467/EchoelStudio) for runtime verification. The baseline main revision was `071d3f86`. The integration stack inherited the workstation candidate [#558](https://github.com/vibrationalforce/Echoelmusic/pull/558), on-device proposals [#559](https://github.com/vibrationalforce/Echoelmusic/pull/559) and mapping presets [#560](https://github.com/vibrationalforce/Echoelmusic/pull/560) at `00762f40`. The experimental SDK branch [#561](https://github.com/vibrationalforce/Echoelmusic/pull/561) carries this register.

| Capability | Evidence | Acceptance required |
|---|---|---|
| Eleven synth engines, drums, sampler | S | render vectors, real MIDI and touch |
| Bass design and articulation | S | detached sixteenths, preset recall |
| Chord-based bass composition | S. [Idea](App/Views/IdeaView.swift) offers an optional bass line and writes an editable clip with one Undo. [IdeaEngine](Core/Sources/EchoelCore/IdeaEngine.swift) derives notes from the chord and meter. | audition, clip placement and exact Undo on device |
| Kick-aware bass composing | P. The existing kick sidechain affects gain. The Idea generator does not use the kick pattern to place bass notes. | editable bass MIDI driven by kick rhythm, scale and groove |
| Expanded drum models, rim, cowbell, ride | C #525 #527 #543 #558 | old-song note and kit compatibility |
| 38 standard effects | C #558. The [extension manifest](Plugins/AUv3/Info.plist) registers 38 effect components. | enumerate and instantiate the components in physical AUv3 hosts |
| Key Input and sidechain | C #524 #558 | audible kick sidechain, bypass |
| Factory presets, Vary, Randomize, XY | C #535 #538 #542 #558 | protected controls and Undo |
| Granular Freeze and multiband limiter | C #529 #558 | rate sweep, no stuck state |
| Harmonizer and pitch correction | S/C #533 #549 | key changes, latency and pitch |
| Live EQ and Deepmaster Live | Separate drafts [#546](https://github.com/vibrationalforce/Echoelmusic/pull/546) and [#547](https://github.com/vibrationalforce/Echoelmusic/pull/547). The product registers neither xLEQ nor xDpL. | retain the 38 existing identifiers and order, revalidate the render path, measure latency, response and host state |
| Channel vocoder and spectral analysis | S. Studio contains [ChannelVocoder](DSP/Sources/EchoelDSP/ChannelVocoder.swift) and uses [SpectralPeaks in Field export](Engine/Sources/EchoelEngine/FieldExport.swift). | vocoder as a selectable workstation effect and host validation |
| Convolution insert | H/P | select, render and validate a Studio insert against reference audio |
| Arrangement, Session, clips, scenes | S | four-track edit, save, reopen, launch |
| Audio recording and monitoring | S | USB route, interruptions, clock |
| Punch-in while playing | C #563 adapts #536. The first input transition retains song time. Arming and subsequent takes reuse the open graph. Retry, manual Stop, seek and microphone permission have distinct paths. | compare recorded position against a reference transient on USB, including rate change and background return |
| MIDI/MPE/UMP | S | external controller and note-off |
| Piano roll, lasso, automation, keyboard | S/C #541 | touch, VoiceOver, exact Undo |
| Loop points and tempo following | C #526 #528 #558 | loop wrap and tempo transitions |
| Mixer, sends, return tracks, master | S | overload and export parity |
| WAV, stems, MIDI, loudness, true peak | S | sample-count and reference fixtures |
| Audio bake/freeze and offline render | S | missing media, repeat export |
| Library, .echoel, Undo/Redo | S | no data loss, newer-file retention |
| 10.79 migration | H/P | golden migration files |
| Subtitles, transcription and sample slicing | S. [Studio routes](App/Views/StudioView.swift) present Subtitles and Transcribe. The [sampler panel](App/Views/SoundPanel.swift) presents Slice for a loaded file. | on-device permissions, timing and slice playback |
| ModulationRoute, 64 route limit | S | deterministic accumulation, source loss |
| Phone Motion and smoothing | S. The [motion source](App/Body/PhoneMotionSource.swift) monitors sample counts every 250 ms, clears the four inputs after two consecutive unchanged intervals and resets smoothing. | measure loss and recovery with a real sensor, including foreground and background transitions |
| 12 mapping presets and suggestions | Six Linux regression tests passed at 00762f40, including protection of a newer-build route on the second XY target | device UI and interruption or loss of a live source |
| Stereo tilt XY | C #555 #560 | neutral, no overwritten routes |
| Spatial joystick with independent azimuth and elevation | P. The [ADM-OSC track adapter](Core/Sources/EchoelCore/ConnectionsMessages.swift) maps mixer pan to horizontal azimuth and fixes elevation at zero. | register independent object destinations and measure input-to-renderer tracking |
| Shake percussion/freeze events | P | hysteresis, timestamps, debounce, one trigger |
| Calibration and sensor fusion | S/H/P | confidence, neutral calibration and opt-in |
| BLE heart strap, HRV, coherence, breath | S | signal validity and dropouts, no health claims |
| Camera pulse | S. The camera pulse source runs after opt-in. | permission, reacquisition and signal loss on a real iPhone |
| Apple Health heart rate | Disabled in 1.0. The [source](App/Body/HealthHeartRate.swift) requires `ECHOEL_APPLE_HEALTH`. The [app entitlements](Support/App/EchoelStudio.entitlements) omit HealthKit. | enabling it would require a separately reviewed build configuration, entitlements and permission tests |
| Watch bridge and hand tracking | H/P | consent, native target, source loss |
| Headphone spatializer | S | headphone render and export comparison |
| Ambisonic encoding and rotation | S. [Ambisonics](DSP/Sources/EchoelDSP/Ambisonics.swift) encodes orders 0–3 and includes first-order sound-field rotation. | complete Studio input-to-output route and external decoder comparison |
| SpatialScene, object trajectories and VBAP workstation controls | H/P | integrate scene controls with Studio routing and verify multichannel playback |
| OSC, ADM-OSC, Art-Net, sACN | S | actual receivers, blackout and protocol tests |
| ADM BWF object export | S. [Song export](App/Views/StudioView.swift) reaches [DocumentController](App/Documents/DocumentController.swift) and [ADMExport](Engine/Sources/EchoelEngine/ADMExport.swift). [Tests](Engine/Tests/EchoelEngineTests/ADMExportTests.swift) check BW64, object positions from pan, channel layout and ADM metadata. | import a candidate export in an independent ADM renderer and verify channel placement and automation |
| IAMF export | C [#476](https://github.com/vibrationalforce/Echoelmusic/pull/476). A separate desktop probe packages first-order Ambisonics and checks playback with the AOMedia reference decoder. | on-device Studio export, independent players and short final-packet interoperability |
| Immersive mastering workflow | H/P | integrated monitor, render and reference-delivery acceptance |
| Beat/breath/audio haptics | C #556 #558 | supported iPhone, Reduce Motion, opt-in |
| Field visuals, video and composite | S | GPU, thermal and A/V sync |
| H.264/HEVC, RTMP/RTMPS | S | export references, real ingest, reconnect |
| NDI, Dante/AES67, HAP, VTX, XR | H/P | real specialist SDK/protocol, no stub claims |
| Phrase continuation and composition planner | C #558 | editable phrase, device preview |
| 16 rule-based Song Tools | C #558 | preview/apply/discard and no-op |
| Optional on-device language proposals | Eleven wire tests and six proposal tests passed at 00762f40, including replacements of existing notes | device availability, model output, preview and undo |
| Atomic multi-action language plans | P | ordered preview and one transaction |
| Typed intent and prompt boundaries | C #545 #559 | malicious metadata and actual model |
| Optional MLX inference | C #468/P | availability, memory, latency, license |
| Privacy-aware model routing | P | fail closed, no implicit cloud fallback |
| Two-qubit accent simulation | C #558 | actual MIDI result, no quantum advantage claim |
| Fixed evaluator | P #455 | frozen fixtures and baseline |
| Nearby Jam | S/C #558 | mixed versions, admission, transport |
| Musical cues | C #556 #558 | opt-in and older peers |
| Worldwide audio/video Jam | P | WAN transport, measured regional latency and loss |
| Browser creative workspace | P | common open document and command model |
| Native MIDI Clock, MTC and Stop | S. [EngineCore](Engine/Sources/EchoelEngine/EngineCore.swift) reserves clock queue capacity. [ClockStopOverflowTests](Engine/Tests/EchoelEngineTests/ClockStopOverflowTests.swift) cover Stop, restart and partial drains. | measure transport and jitter on USB/DIN devices; record the clock reference and load |
| One Clock web page | C [#457](https://github.com/vibrationalforce/Echoelmusic/pull/457) fixes mute/resume on the standalone page. | test in browsers and on devices; cross-device clock measurement and correction remain open |

## Apple ecosystem

| Platform or device | Evidence | Acceptance still required |
|---|---|---|
| iPhone, iOS 18+ | The [app job](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47689023953/job/146208052195) passed the iPhone 17 Pro simulator launch, AUv3 linkage check and unsigned device Release on 9d0e02f9. Signed TestFlight 1.0 (10101) is ASC VALID. | physical installation and device acceptance |
| iPad, iPadOS 18+ | S, family 2 | multitasking, external keyboard, touch and interfaces |
| Eligible iOS/iPadOS 26+ | C #559 | real Foundation Models acceptance |
| macOS 15+ shared packages | Core, DSP, kernels, Engine and EchoelHost compiled at 22656b36 | native application and CoreAudio routing separate |
| Native macOS workstation | P | AppKit/window/document, audio session adapter, signing |
| Catalyst | P | separate app/extension compatibility build |
| iPad app on Apple silicon Mac | P | App Store Connect availability and installed host tests |
| visionOS 2+ libraries | SDK build passed at 22656b36 | native target, spatial controls, performance/signing |
| tvOS 18+ libraries | SDK build passed at 22656b36 | display/controller role, remote input and audio |
| watchOS 11+ libraries | SDK build passed at 22656b36 after the 32-bit frame limit fix | native companion, session transport and battery |
| AirPods/headphone motion | H/P | real tracking, routing and latency |
| AirPlay/external displays | S/P | actual audio/video route; no HomePod app claim |
| CarPlay | P/restricted | no creative interaction while driving |
| AUv3 instruments/effects | S/C. The single [iOS extension](Plugins/AUv3/Info.plist) registers Synth, Drums, Sampler and a fourth identifier for earlier Synth sessions. It also declares 38 effects. | discovery and playback in physical hosts, project recall, rate changes and memory |
| Desktop VST3 | separate project | native host validation and shared DSP golden vectors |

The [platform probe](../.github/workflows/apple-platform-probe.yml) compiles shared libraries for four SDKs and also compiles EchoelHost on macOS. The [Studio target specification](project.yml) defines one iOS app and its iOS AUv3 extension for device families 1 and 2. Native macOS, watchOS, visionOS and tvOS app targets, signing and distribution are open. The platform probe is independent of the iOS TestFlight workflow.

## Verification record

- The [Linux pull-request job for #560](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47675931016/job/146165615328) exercised 1,880 Core, 832 DSP and 800 Engine tests at the original candidate head `5284602c`. All 20 new regression cases passed. The full run recorded one skipped test and zero failures.
- The [initial Apple simulator build](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47675629136/job/146164637674) failed on the SwiftUI Section initializer. The correction is in `4524d047` and its descendant `00762f40`.
- The [initial watchOS SDK build](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47676760276/job/146168230543) found that the one-day media frame limit overflowed a 32-bit Int. The correction keeps the existing limit on 64-bit platforms, bounds stored frame counts to the local Int width and compares decoded byte costs to the available budget in 64 bits. Boundary tests cover the frame limit and a stereo file one byte over a 32-bit budget. The [four-platform SDK run](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47677864520) passed at `186699a9`, including the native macOS Audio Unit host. The [Linux job](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47677864532/job/146171763698) passed both new boundary tests and recorded 3,513 passes and one skip.
- On `00762f40`, the [Linux push job](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47678040097/job/146172297984) counted 1,883 Core, 832 DSP and 800 Engine tests. In total 3,514 passed, the Metal shader test skipped on Linux and zero failed. All 23 cases covering the language wire format, proposals and mapping presets passed. Three exercise replacement of an existing Euclidean pattern, a padded replace flag and preservation of a future modulation curve when applying the two-route Tilt XY preset. The [secret scan](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47678044888) passed.
- On the [iOS app push job](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47678040107/job/146172299463), Xcode built the iOS simulator app, launched it on an iPhone 17 Pro simulator, checked AUv3 engine linkage and built the unsigned Release configuration for a generic iOS device. The earlier [platform branch app job](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47677864524/job/146171857552) still had the old Section initializer at `186699a9`. On `22656b36`, the [platform branch iOS app job](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47685356546/job/146195529298) successfully built and launched the simulator app, checked the AUv3 linkage and built the unsigned device Release.
- The [Apple push workflow](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47678040107) passed on the same release-candidate commit. The [macOS test job](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47678040107/job/146172299251) recorded 1,883 Core, 832 DSP and 920 Engine tests, all 3,635 passing. The job also built the packages for iOS.
- On platform snapshot `22656b36`, all four [SDK probe jobs](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47685356536) passed. The macOS job also compiled EchoelHost. The [Linux PR tests](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47685360946/job/146195542823) passed on the PR merge ref. The [Studio Apple push](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47685356546) also completed both the package and iPhone/iPad app jobs successfully on that platform snapshot.
- The [Linux push job](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47689023949/job/146207032532) on #563 passed 1,894 Core, 833 DSP and 823 Engine cases (3,550 passing). The Metal shader case skipped on Linux. The separate local Swift 6.2.3 Engine run rendered 2,184 blocks across 30 formats. Four blocks exceeded the 1.333 ms budget in the 96 kHz, 128-frame, 64-channel case on this shared Debug runner. Its p99 was 2.732 ms and maximum was 2.792 ms. Actual device deadlines and clock jitter require physical measurements.
- The [independent Anthropic review](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47689151135/job/146207408209) evaluated six public excerpts from `9d0e02f9` with `claude-opus-5-5`. The response found no concrete Tilt XY or follower defect in the excerpts and asked whether alternate note-replacement commands could evade destructive confirmation. A local Swift 6.2.3 behavioral probe exercised 24 valid proposals across the 16 tools. The six proposals that removed original note IDs all required destructive confirmation. Undo restored the complete starting document. This was a temporary validation probe. Real audio route changes still require device testing.

## Disposition of the original 59 open pull requests

The starting inventory contained 59 open PRs through #561. Each appears once below. #562 and #563 were added during the release pass. “Ancestor” means the exact opening PR head is reachable from `00762f40`. A port transfers selected behavior onto the candidate and leaves the original PR open. This table records product scope, independently of each PR's merge state.

| Opening PRs | Relationship to #563 | Product evidence or outstanding work |
|---|---|---|
| #523, #524, #525, #526, #527, #528, #529 | Exact heads already in ancestry | Four classic inserts, compressor Key Input, drum variants and rim, loop points and tempo following, multiband limiter. |
| #538, #540, #541, #542, #543 | Exact heads already in ancestry | Randomize, version 1.0, piano-roll editing, Squish programs and additional drum voices. The separately merged #537 XY work predates this inventory. |
| #549, #553, #558, #559, #560 | Exact heads already in ancestry | Variation fixtures, denied-start policy, integrated local EchoelAI, optional Apple model and twelve mapping presets. #563 further restricts envelope recommendations to a loaded active follower. |
| #458, #552, #555, #556, #557 | Earlier related application code | Background denial is handled on the release line. Nearby Jam wording, cues, haptics and navigation are in the integrated app. #560 provides tilt-pan through the preset system. The narrow #555 menu and #557 website diff have separate histories. |
| #533, #535, #539 | Harmonizer and effect work reconciled in #563 | Song-key support and the earlier effects remain. The port preserves instrument Undo, expands factory sounds, keeps factory preset numbers, restores isolated master-follower rendering and exposes the Warm/Clear choice. |
| #534, #536, #550 | Product changes integrated in #563 | Background transport and active monitoring, sample-position-preserving input transitions, and recording-aware instrument choice from Tracks. The candidate adds stale-permission and retry safeguards. |
| #545, #554 | Product changes integrated in #563 | Song text and error context are escaped on the agent path. About explains the playable motion controls. |
| #460, #462, #463, #464 | Selected acceptance and accessibility changes in #563 | Four audible equal-length stems, repeated sharing after missing media, saved regions retaining media, and VoiceOver adjustment guidance. |
| #461, #473, #474, #475 | Existing related features and separate experiments | The piano roll already uses the shared zoom control. Studio carries an editable composition planner and rule-based song tools. The separate ClipTrim, BodySignalMonitor, CreativeFilterMode and HandFilterBinding components are absent from the product. The existing planner uses a typed preview. |
| #477, #478, #479 | Tests and selected timing changes integrated in #563 | Thirty offline timing formats and tests for the five older device-check families. Local Field and light/OSC follow output latency. Streaming retains its render clock. The old #479 release marker was excluded. |
| #544, #546, #547 | Separate unfinished product candidates | Pitch edits on takes, Live EQ and Deepmaster Live require individual integration and validation. The EQ and mastering branches conflict with the current plugin registry and kernels. Their Apple push runs were cancelled. |
| #456, #457, #459, #468, #476 | Separate hosting, web, export or legacy work | Studio already declares Inter-App Audio and tests Apple Sampler playback. Third-party discovery needs a device. Existing OTIOZ/DAWproject writers package media. The general ZIP option, web clock, legacy MLX experiments and IAMF probe have separate delivery paths. |
| #448, #449, #450, #454, #467, #489, #491, #507, #519 | Repository, service and release-process proposals | Workflow hardening and order, human review policy, dependency updates, website privacy copy, Xcode 27 probe and build cadence. None serves as a native app target or tester delivery record. |
| #561 | Experimental SDK and matrix branch | Four SDK compilation jobs at `22656b36`, with separate iOS app checks. Product distribution uses #563. |

## Five physical acceptance checks for the product candidate

Record the build number, device, OS, audio route and observed outcome for each check. The offline acceptance cases can be repeated on a runner. Listening, physical motion, RF connections and third-party hosts need actual devices.

1. **Background playback and punch-in.** Play the 16-bar song, open the input, punch in and compare a reference transient with its placement. Repeat on a USB interface at a different rate. Lock and unlock, switch audio apps and interrupt playback. Verify that an ended take stays ended, the playhead respects a manual Stop or seek and a background remote Play leaves an idle microphone closed until an authorized foreground restore.
2. **Mapping, haptics and local outputs.** Preview and apply Tilt XY, return to neutral, drop the sensor signal and undo. Switch an Envelope Follower between loaded, bypassed and silent states. Compare opted-in haptics, Field and a physical OSC/light receiver against the heard beat. Record the transport route and measured offset.
3. **EchoelAI editing and persistence.** On a supported iPhone and an iPad, preview, discard, apply and undo a phrase or rhythm change. Save and reopen an older project. Repeat with the optional language model unavailable. Exercise VoiceOver, Reduce Motion and external keyboard navigation.
4. **Plugin and delivery round trip.** Open built-in instruments and representative effects in AUM or another physical AUv3 host. Open a third-party instrument inside Studio. Check preset recall, bypass, loop starts, note-off and state after reopening. Export the four stems and MIDI. Verify output lengths, content and clip placement in a second host.
5. **Nearby Jam.** Use two compatible physical devices. Check host admission, guest transport, optional cues and disconnect/rejoin, then repeat with one older supported build. Record both versions and any audible or transport discontinuity.

## Masterplan and gates

| Order | Work package | Exit criterion |
|---|---|---|
| P0 | Validate integrated #563 | Apple and Linux push CI and the secret scan passed on `9d0e02f9`. The [macOS package job](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47689023953/job/146227788461) passed all 3,673 tests after one timeout on the first runner. The [secret scan](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47689029253) also passed. |
| P0 | TestFlight 1.0 | The [Studio signing change in #562](https://github.com/vibrationalforce/Echoelmusic/pull/562) is in the [product archive workflow](https://github.com/vibrationalforce/Echoelmusic/blob/9d0e02f95e15a306c2eef6aea031277685022467/.github/workflows/studio-testflight.yml). The Studio lane preserves existing certificates and propagates setup failure before archive. A fresh runner can require an available development identity slot. [Release #101](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47701353809) archived and uploaded the app and embedded extension at 1.0 (10101). ASC reported `VALID`. The optional beta-group API read returned HTTP 403. The web view required an Apple Account sign-in. Assignment to an internal tester group and the offer on an actual device are unconfirmed. |
| P0 | RT-1 #447 and RT-2 #477 | The 30-case timing harness is in #563. The current engine acknowledges snapshot changes at the end of a render chunk. Update the old RT-1 ownership map for this revision and measure the last release during live rate changes and graph teardown. The reported render load takes its timestamp before the output-silence scan. |
| P1 | Portable Apple libraries | The four [SDK builds](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47685356536) passed at 22656b36. Native app targets and distribution have separate milestones. |
| P1 | Native macOS app and AUv3 | Platform adapters, host tests, signing |
| P1 | Plugin/DSP consolidation | Golden vectors, real hosts, stable identifiers |
| P2 | Physical/spatial intelligence | Real spatial targets, safe motion events, calibration |
| P2 | Bass composing / multi-action AI | Deterministic editable plans and atomic undo |
| P2 | Platform companions | Watch, TV and XR targets with role-specific UI |
| P3 | Remote collaboration and web | Authenticated bounded transport and common document format |
| P3 | Website and security | Only delivered capabilities claimed; independently verify public endpoint security |

One project, clock, parameter registry, route table and undo path. Model inference, sensor smoothing, file/network I/O and allocations are not render-callback work. Preserve stored names and plugin IDs. Never enable sensors, networking or sharing implicitly. Separate proposals from execution. Passing simulations and SDK builds are not physical measurements. Integrate specialist infrastructure instead of claiming compatibility from placeholders.
