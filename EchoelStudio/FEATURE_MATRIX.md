# Echoelmusic Studio — feature and acceptance matrix

Audit: 2026-12-06. Technical register, not Store or website copy. Separate the frozen 10.79 app, current Studio, open candidates and delivered builds. Main at audit: 071d3f86. Integrated #558: 8451887b. EchoelAI #559: 7eb6daa3. Mapping #560: 5284602c; iOS Section fix: 4524d047. Last confirmed processed device baseline used in #558: 11.0.0 (10098). Candidate marketing version: 1.0; distribution of this candidate is not confirmed.

Evidence: S = Studio source; C = candidate PR; H = historical implementation; P = planned. Source and compile evidence are not device, host or distribution evidence. Verify current PR heads and checks before integration.

| Capability | Evidence | Acceptance required |
|---|---|---|
| Eleven synth engines, drums, sampler | S | render vectors, real MIDI and touch |
| Bass design and articulation | S | detached sixteenths, preset recall |
| Bass composition and kick relationship | P | editable MIDI, scale, groove, undo |
| Expanded drum models, rim, cowbell, ride | C #525 #527 #543 #558 | old-song note and kit compatibility |
| 38 standard effect cases | C #558 | registry and actual AUv3 host matrix |
| Key Input and sidechain | C #524 #558 | audible kick sidechain, bypass |
| Factory presets, Vary, Randomize, XY | C #535 #538 #542 #558 | protected controls and Undo |
| Granular Freeze and multiband limiter | C #529 #558 | rate sweep, no stuck state |
| Harmonizer and pitch correction | S/C #533 #549 | key changes, latency and pitch |
| Live EQ and Deepmaster Live | C #546 #547 | measured latency and response |
| Convolution, vocoder, spectral processing | H/P | portable kernels, measured DSP |
| Arrangement, Session, clips, scenes | S | four-track edit, save, reopen, launch |
| Audio recording and monitoring | S | USB route, interruptions, clock |
| Punch-in while playing | C #536 | no repeated rebuild, preserve position |
| MIDI/MPE/UMP | S | external controller and note-off |
| Piano roll, lasso, automation, keyboard | S/C #541 | touch, VoiceOver, exact Undo |
| Loop points and tempo following | C #526 #528 #558 | loop wrap and tempo transitions |
| Mixer, sends, return tracks, master | S | overload and export parity |
| WAV, stems, MIDI, loudness, true peak | S | sample-count and reference fixtures |
| Audio bake/freeze and offline render | S | missing media, repeat export |
| Library, .echoel, Undo/Redo | S | no data loss, newer-file retention |
| 10.79 migration | H/P | golden migration files |
| Lyrics/subtitles and sample slicing | S/H | actual reachability |
| ModulationRoute, 64 route limit | S | deterministic accumulation, source loss |
| Phone Motion and smoothing | S | actual sensors, stale sample recovery |
| 12 mapping presets and suggestions | C #560, five Linux regression tests passed on 5284602c | device UI and interruption or loss of a live source |
| Stereo tilt XY | C #555 #560 | neutral, no overwritten routes |
| Spatial joystick, azimuth/elevation | P | real registered spatial object destinations |
| Shake percussion/freeze events | P | hysteresis, timestamps, debounce, one trigger |
| Calibration and sensor fusion | S/H/P | confidence, neutral calibration and opt-in |
| BLE heart strap, HRV, coherence, breath | S | signal validity and dropouts, no health claims |
| Camera rPPG and HealthKit read | S | real devices, privacy, interruption |
| Watch bridge and hand tracking | H/P | consent, native target, source loss |
| Headphone spatializer | S | headphone render and export comparison |
| SpatialScene, trajectories, ambisonic/VBAP | H | recover proven math into Studio |
| OSC, ADM-OSC, Art-Net, sACN | S | actual receivers, blackout and protocol tests |
| Immersive master, ADM file, IAMF | H/C #476 | reference decoder/export conformance |
| Beat/breath/audio haptics | C #556 #558 | supported iPhone, Reduce Motion, opt-in |
| Field visuals, video and composite | S | GPU, thermal and A/V sync |
| H.264/HEVC, RTMP/RTMPS | S | export references, real ingest, reconnect |
| NDI, Dante/AES67, HAP, VTX, XR | H/P | real specialist SDK/protocol, no stub claims |
| Phrase continuation and composition planner | C #558 | editable phrase, device preview |
| 16 rule-based Song Tools | C #558 | preview/apply/discard and no-op |
| Optional on-device language proposals | C #559, eleven wire and four Core regression tests passed with #560 on 5284602c | device availability, model output, preview and undo |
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
| Universal clock/MTC/MIDI Stop | S/C #457 | overflow and hardware interop |

## Apple ecosystem

| Platform or device | Evidence | Acceptance still required |
|---|---|---|
| iPhone, iOS 18+ | S, TestFlight | simulator, Release archive and physical devices |
| iPad, iPadOS 18+ | S, family 2 | multitasking, external keyboard, touch and interfaces |
| Eligible iOS/iPadOS 26+ | C #559 | real Foundation Models acceptance |
| macOS 15+ shared packages | S, host CI | native application and CoreAudio routing separate |
| Native macOS workstation | P | AppKit/window/document, audio session adapter, signing |
| Catalyst | P | separate app/extension compatibility build |
| iPad app on Apple silicon Mac | P | App Store Connect availability and installed host tests |
| visionOS 2+ libraries | C, SDK probe | native target, spatial controls, performance/signing |
| tvOS 18+ libraries | C, SDK probe | display/controller role, remote input and audio |
| watchOS 11+ libraries | C, first Xcode SDK build found a 32-bit media frame limit overflow; fix submitted | repeat SDK build, native companion, session transport and battery |
| AirPods/headphone motion | H/P | real tracking, routing and latency |
| AirPlay/external displays | S/P | actual audio/video route; no HomePod app claim |
| CarPlay | P/restricted | no creative interaction while driving |
| AUv3 instruments/effects | S/C | physical host matrix, state, rates, memory |
| Desktop VST3 | separate project | native host validation and shared DSP golden vectors |

The experimental workflow compiles EchoelEngine and its Core/DSP/kernel dependencies for macOS, visionOS, tvOS and watchOS, plus the macOS EchoelHost. It does NOT generate, sign, launch or distribute new apps for these platforms. Missing SDKs and build errors remain failures. Existing iOS app and AUv3 builds remain in studio.yml.

## Verification record

- The [Linux pull-request job for #560](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47675931016/job/146165615328) exercised 1,880 Core, 832 DSP and 800 Engine tests at the original candidate head `5284602c`. All 20 new regression cases passed. The full run recorded one skipped test and zero failures.
- The [initial Apple simulator build](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47675629136/job/146164637674) failed on the SwiftUI Section initializer. #560 head `4524d047` corrects the header and footer. Its [Apple build](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47677483437) and [Linux PR tests](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47677488248) had not yet finished at this checkpoint. The [secret scan](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47677488216) passed.
- The [initial watchOS SDK build](https://github.com/vibrationalforce/Echoelmusic/actions/runs/47676760276/job/146168230543) found that the one-day media frame limit overflowed a 32-bit Int. The correction keeps the existing limit on 64-bit platforms, bounds stored frame counts to the local Int width and compares decoded byte costs to the available budget in 64 bits. Boundary tests cover the frame limit and a stereo file one byte over a 32-bit budget. A new SDK build must verify the correction.

## Masterplan and gates

| Order | Work package | Exit criterion |
|---|---|---|
| P0 | Consolidate #558–#560 | Exact-head Apple/Linux checks, review preview/undo and route safety |
| P0 | TestFlight 1.0 | Verify Apple CI for the release commit. The current signing lane revokes team development certificates; resolve signing before triggering the upload. Record the build number and App Store Connect processing state VALID, then collect device acceptance. |
| P0 | RT-1 #447 / RT-2 #477 | Evidence map and render deadline measurements |
| P1 | Portable Apple libraries | Per-SDK results; no native app claim |
| P1 | Native macOS app and AUv3 | Platform adapters, host tests, signing |
| P1 | Plugin/DSP consolidation | Golden vectors, real hosts, stable identifiers |
| P2 | Physical/spatial intelligence | Real spatial targets, safe motion events, calibration |
| P2 | Bass composing / multi-action AI | Deterministic editable plans and atomic undo |
| P2 | Platform companions | Watch, TV and XR targets with role-specific UI |
| P3 | Remote collaboration and web | Authenticated bounded transport and common document format |
| P3 | Website and security | Only delivered capabilities claimed; independently verify public endpoint security |

One project, clock, parameter registry, route table and undo path. Model inference, sensor smoothing, file/network I/O and allocations are not render-callback work. Preserve stored names and plugin IDs. Never enable sensors, networking or sharing implicitly. Separate proposals from execution. Passing simulations and SDK builds are not physical measurements. Integrate specialist infrastructure instead of claiming compatibility from placeholders.
