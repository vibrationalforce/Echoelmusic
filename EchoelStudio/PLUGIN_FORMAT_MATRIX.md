# Echoelmusic — Plug-in & format target matrix

<!-- Generated from PLUGIN_FORMAT_MATRIX.json and FEATURE_MATRIX.json. Do not edit by hand. -->

Audit: 2026-12-12. Source: `8adc6e4b087f999e13c22c9602c03b9e589d98a2`. Historical feature evidence: 2026-12-09.

Target crosswalk, not delivery evidence. Original six-dimensional ledger remains unchanged. Working product labels are proposals, not allocated AU/VST3 identities or marketing claims.

**Coverage:** 182 existing actions in 38 domains; 3 instruments, 40 effects and one legacy AU identity. All actions mapped exactly once to a primary target family.

Original evidence: [Feature matrix](FEATURE_MATRIX.md). Each status below refers only to the pinned historical ledger; not to a newly delivered plug-in.

## Formats

| Format | Platform | Priority | Contract |
|---|---|---|---|
| [AUv3](https://developer.apple.com/documentation/avfaudio/creating-an-audio-unit-extension) | iOS, iPadOS, macOS | P0 | Registered audio instruments and effects in source; add MIDI/generator/music-effect variants after acceptance. Visual editor is not a video-frame bus. |
| [VST3](https://github.com/steinbergmedia/vst3sdk) | macOS, Windows, Linux | P0 | Primary desktop audio adapter; stable processor/controller IDs and per-host validation; separate desktop test products do not prove full Studio parity. |
| [AUv2](https://developer.apple.com/documentation/audiotoolbox/auaudiounit) | macOS | P1 | Native legacy-compatible Audio Unit component for supported Mac hosts; preserve AU identities where appropriate and test duplicate registration. |
| [CLAP](https://github.com/free-audio/clap) | macOS, Windows, Linux | P2 | Optional additional native adapter, not core architecture dependency; separately verify host MIDI, state and automation. |
| [LV2](https://lv2plug.in/) | Linux; macOS/Windows where host and build support | P2 | Additional open audio adapter; verify LV2 state, ports, Atom/MIDI and UI. |
| [AAX](https://developer.avid.com/aax/) | macOS, Windows | P2 | Pro Tools SDK agreement, developer access and PACE signing required for shipping hosts; not implicitly authorized. |
| [OFX](https://openeffects.org/) | macOS, Windows, Linux per host | P1 | Actual image/video filter, generator and transition interface; verify pixel/time/alpha contract in each host. |
| [FxPlug](https://developer.apple.com/documentation/professional-video-applications/fxplug) | macOS | P2 | Native Final Cut Pro/Motion visual effect path; FxPlug 4 is not supported by Final Cut Pro for iPad. |
| [FFGL](https://github.com/resolume/ffgl) | macOS, Windows per host | P1 | Real-time VJ effect/source adapter; validate GPU context, texture ownership and frame timing. |
| [ISF](https://docs.isf.video/) | Supported shader hosts on desktop/mobile | P1 | Portable authored GLSL/JSON shader resources, not full audio plug-in binaries. |
| [Adobe SDK](https://developer.adobe.com/) | macOS, Windows per SDK/host | P3 | Separate Adobe effect integration feasibility; SDK/version/licensing and host acceptance open. |
| [VST2](https://helpcenter.steinberg.de/hc/en-us/articles/4409561018258-VST-2-Discontinued) | Legacy host only | EXCLUDED | Do not start new distribution under discontinued VST2; revisit only with lawful legacy rights and concrete need. |

## Registered AU identities

| Product | Manufacturer / type / subtype | Role | Target formats (not delivery) |
|---|---|---|---|
| Echoelmusic: Synth | `Echo/aumu/eSyn` | instrument | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Drums | `Echo/aumu/eDrm` | instrument | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Sampler | `Echo/aumu/eSmp` | instrument | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: EQ | `Echo/aufx/xEQ5` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Compressor | `Echo/aufx/xCmp` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Delay | `Echo/aufx/xDly` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Reverb | `Echo/aufx/xRvb` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Chorus | `Echo/aufx/xCho` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Phaser | `Echo/aufx/xPhs` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Flanger | `Echo/aufx/xFlg` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Limiter | `Echo/aufx/xLim` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Saturation | `Echo/aufx/xSat` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Tremolo | `Echo/aufx/xTrm` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Bitcrusher | `Echo/aufx/xBit` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Tape | `Echo/aufx/xTap` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Stereo Width | `Echo/aufx/xWid` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Ring Modulator | `Echo/aufx/xRng` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Frequency Shifter | `Echo/aufx/xFsh` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Pitch Correction | `Echo/aufx/xTun` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Harmonizer | `Echo/aufx/xHrm` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Granular | `Echo/aufx/xGrn` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Formant Filter | `Echo/aufx/xFmt` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Transient Designer | `Echo/aufx/xTrn` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Mid/Side | `Echo/aufx/xMSd` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Multiband Compressor | `Echo/aufx/xMbc` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Dynamic EQ | `Echo/aufx/xDEQ` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Multiband Clipper | `Echo/aufx/xMCl` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: De-Esser | `Echo/aufx/xDes` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Squish | `Echo/aufx/xSqh` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Deepmaster | `Echo/aufx/xDpm` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Duck | `Echo/aufx/xDck` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Envelope Follower | `Echo/aufx/xEnv` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Harmonics | `Echo/aufx/xHmc` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Whirltool | `Echo/aufx/xWhl` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Tube Stage | `Echo/aufx/xTub` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Granular Freeze | `Echo/aufx/xGFr` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Bus Compressor | `Echo/aufx/xBus` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Tube EQ | `Echo/aufx/xTEq` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Valve Compressor | `Echo/aufx/xVCp` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Console Channel | `Echo/aufx/xCon` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Multiband Limiter | `Echo/aufx/xMbL` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Live EQ | `Echo/aufx/xLEQ` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Deepmaster Live | `Echo/aufx/xDpL` | effect | AUv3, VST3, AUv2, CLAP, LV2, AAX |
| Echoelmusic: Synth (earlier sessions) | `Echo/aumu/echl` | legacy_alias | AUv3 |

## Proposed modules

Working labels; no new component identities allocated.

| ID | Module | Role | Scope |
|---|---|---|---|
| AV-01 | Echoelmusic Genesis | instrument + MIDI processor | Generative multitrack ideas, synth/sample/texture layers, deterministic seeds, preview/apply/undo |
| AV-02 | Echoelmusic Chord & Phrase | MIDI processor | Chord, bass, arpeggio, note, rhythm and tuning tools; actual event output in supported hosts |
| AV-03 | Echoelmusic Field | audio effect + visual UI / visual generator | Audio-reactive field, spectrum, particle/geometry views and safe visual modulation; separate video renderer |
| AV-04 | Echoelmusic Visual FX | visual effect / transition / AV UI | Colour, blend, kaleidoscope, feedback and time-based visual transformations; no AU video bus claim |
| AV-05 | Echoelmusic Bio & Motion | MIDI processor / music effect | Typed sensor modulation; companion and permissions, neutral fallback |
| AV-06 | Echoelmusic Spatial | audio effect | Binaural, object positioning, Ambisonics and measured layouts |
| AV-07 | Echoelmusic Workstation Instrument | instrument | Canonical song, transport, clips, instruments and mix inside host; scope limited by host/extension resources |
| AV-08 | Echoelmusic Workstation FX | music effect / audio effect | Audio-input processing with shared workstation controls; not unrestricted recursive plug-in host |
| AV-09 | Echoelmusic Analysis | audio effect / visual UI | Spectral, phase, LUFS/TP and signal analysis with bounded RT telemetry |
| AV-10 | Echoelmusic Vocoder & Convolution | audio effect candidates | Separate products only after original DSP, state, latency and host acceptance |
| AV-11 | Echoelmusic Stage | companion + visual renderer | Stage cues, projection and clocked external routing; networks outside real-time audio |

## All existing feature actions mapped to a primary target

Additional adapters may share an action, but the primary family is unique. Host support and OS permissions can narrow a proposed plug-in scope.

### Synth / Drums / Sampler (9)

Priority: P0. AUv3 instruments with audio-reactive, accessible editors; retain three existing products; expose engine presets before considering separately registered engine variants.

Target: AUv3, AUv2, VST3; other audio adapters gated per host

| ID | Feature | Historical evidence label |
|---|---|---|
| ST-001 | Eleven synth engines, drums, sampler | `SOURCE_CANDIDATE` |
| ST-002 | Bass design and articulation | `SOURCE_CANDIDATE` |
| ST-005 | Expanded drum models, rim, cowbell, ride | `SOURCE_CANDIDATE` |
| ST-066 | Deterministic pad accents | `DRAFT_ONLY` |
| ST-135 | Wavetable from a file or built-in shapes | `SOURCE_CANDIDATE` |
| ST-136 | On-screen play surfaces | `SOURCE_CANDIDATE` |
| ST-137 | Field note grid | `SOURCE_CANDIDATE` |
| ST-144 | Key, scale, tuning system and concert pitch | `SOURCE_CANDIDATE` |
| ST-164 | Sample preview before import | `SOURCE_CANDIDATE` |

### Genesis / MIDI & composition (25)

Priority: P1. MIDI processor and instrument variants; chord, bass, phrase, groove, arpeggio, Euclidean, tuning, note tools. Preview/apply/undo; preserve timing and note identity. Piano roll and audio-to-MIDI require dedicated UI/offline paths.

Target: AUv3 MIDI processor/instrument; VST3 event variants, CLAP/LV2, AUv2/AAX only if host accepts corresponding event contract

| ID | Feature | Historical evidence label |
|---|---|---|
| ST-003 | Chord-based bass composition | `SOURCE_CANDIDATE` |
| ST-004 | Kick-aware bass composing | `DRAFT_ONLY` |
| ST-017 | MIDI/MPE/UMP | `SOURCE_CANDIDATE` |
| ST-018 | Piano roll, lasso, automation, keyboard | `MIXED` |
| ST-048 | Phrase continuation and composition planner | `SOURCE_CANDIDATE` |
| ST-055 | Two-qubit accent simulation | `SOURCE_CANDIDATE` |
| ST-063 | Groove Transfer | `DRAFT_ONLY` |
| ST-064 | Per-pad polymetric cycles | `DRAFT_ONLY` |
| ST-065 | Step retriggers ×1–16 | `SOURCE_CANDIDATE` |
| ST-067 | Redux-inspired phrase variations | `DRAFT_ONLY` |
| ST-068 | Safe reverse with CC/sustain | `DRAFT_ONLY` |
| ST-069 | Phrase half/double time and transpose | `DRAFT_ONLY` |
| ST-072 | Kick-guided bass phrase from notes | `DRAFT_ONLY` |
| ST-073 | 14-bit pitchbend and controllers preserved | `DRAFT_ONLY` |
| ST-074 | MIDI 2.0 performance retention | `SOURCE_CANDIDATE` |
| ST-094 | Quantum accent simulation | `SOURCE_CANDIDATE` |
| ST-134 | Arpeggiator | `SOURCE_CANDIDATE` |
| ST-145 | Find Key | `SOURCE_CANDIDATE` |
| ST-146 | Style presets | `SOURCE_CANDIDATE` |
| ST-148 | Note tools | `SOURCE_CANDIDATE` |
| ST-149 | Euclidean rhythm and rotate | `SOURCE_CANDIDATE` |
| ST-150 | MIDI Learn | `SOURCE_CANDIDATE` |
| ST-153 | Live MIDI thru | `SOURCE_CANDIDATE` |
| ST-154 | Share clip as MIDI file | `SOURCE_CANDIDATE` |
| ST-162 | Convert audio to MIDI | `SOURCE_CANDIDATE` |

### Audio FX / creative processing (11)

Priority: P0. All existing 40 effects; additional vocoder/convolution after implementation evidence; same parameter meaning, presets and automation. Live alternatives for latency-sensitive use.

Target: AUv3, VST3, AUv2; CLAP, AAX, LV2 after independent acceptance

| ID | Feature | Historical evidence label |
|---|---|---|
| ST-006 | 38 standard effects | `SOURCE_CANDIDATE` |
| ST-007 | Key Input and sidechain | `SOURCE_CANDIDATE` |
| ST-008 | Factory presets, Vary, Randomize, XY | `SOURCE_CANDIDATE` |
| ST-009 | Granular Freeze and multiband limiter | `DRAFT_ONLY` |
| ST-010 | Harmonizer and pitch correction | `MIXED` |
| ST-011 | Live EQ and Deepmaster Live | `DRAFT_ONLY` |
| ST-012 | Channel vocoder and spectral analysis | `SOURCE_CANDIDATE` |
| ST-013 | Convolution insert | `DRAFT_ONLY` |
| ST-132 | A/B compare of effect settings | `SOURCE_CANDIDATE` |
| ST-169 | Mastering style | `SOURCE_CANDIDATE` |
| ST-170 | Vocal chain preset | `SOURCE_CANDIDATE` |

### Mix / mastering / analysis (4)

Priority: P0. Deepmaster and Deepmaster Live, mix/loudness analysis and master tools. Mixer inside workstation. Full-file normalization, stem export and freeze are offline operations, not promised as real-time insert behavior.

Target: AUv3 FX, VST3, AUv2; other audio adapters; standalone export

| ID | Feature | Historical evidence label |
|---|---|---|
| ST-020 | Mixer, sends, return tracks, master | `SOURCE_CANDIDATE` |
| ST-021 | WAV, stems, MIDI, loudness, true peak | `SOURCE_CANDIDATE` |
| ST-022 | Audio bake/freeze and offline render | `SOURCE_CANDIDATE` |
| ST-168 | Mix analysis | `SOURCE_CANDIDATE` |

### Echoelmusic workstation (20)

Priority: P1. Instrument and audio effect plug-in editions of the song workspace, clips, mixer, recording, media, editing, host transport and state. External AU hosting inside an AUv3 must be explicitly tested; never assume nested hosting or unrestricted background I/O.

Target: AUv3 instrument/music effect; VST3, AUv2; CLAP/AAX/LV2 only where the feature subset fits

| ID | Feature | Historical evidence label |
|---|---|---|
| ST-014 | Arrangement, Session, clips, scenes | `SOURCE_CANDIDATE` |
| ST-015 | Audio recording and monitoring | `SOURCE_CANDIDATE` |
| ST-016 | Punch-in while playing | `SOURCE_CANDIDATE` |
| ST-019 | Loop points and tempo following | `SOURCE_CANDIDATE` |
| ST-023 | Library, .echoel, Undo/Redo | `SOURCE_CANDIDATE` |
| ST-024 | 10.79 migration | `MIXED` |
| ST-131 | Hosting other makers' AUv3 instruments and effects | `SOURCE_CANDIDATE` |
| ST-138 | Click and count-in | `SOURCE_CANDIDATE` |
| ST-139 | Tempo calculator with tap | `SOURCE_CANDIDATE` |
| ST-140 | Tempo and meter changes | `SOURCE_CANDIDATE` |
| ST-142 | Headphone offset calibration | `SOURCE_CANDIDATE` |
| ST-155 | Take lanes and comping | `SOURCE_CANDIDATE` |
| ST-156 | Loop record | `SOURCE_CANDIDATE` |
| ST-157 | Audio warp modes, halve and double | `SOURCE_CANDIDATE` |
| ST-158 | Snap to hits | `SOURCE_CANDIDATE` |
| ST-159 | Markers | `SOURCE_CANDIDATE` |
| ST-160 | Follow playhead | `SOURCE_CANDIDATE` |
| ST-161 | Linked duplicates, make unique, consolidate, split | `SOURCE_CANDIDATE` |
| ST-163 | Media browser with similar sounds | `SOURCE_CANDIDATE` |
| ST-176 | Share song file | `SOURCE_CANDIDATE` |

### Bio / Motion / reactive control (16)

Priority: P1. Audio/MIDI/visual modulation from typed, opt-in input. Companion handles sensor access when supported; extension must work with neutral fallback, no implicit sensor or health access. Haptics require supported device. Deferred health features stay deferred.

Target: AUv3 MIDI/music effect/instrument as appropriate; desktop audio adapters; companion routing

| ID | Feature | Historical evidence label |
|---|---|---|
| ST-026 | ModulationRoute, 64 route limit | `SOURCE_CANDIDATE` |
| ST-027 | Phone Motion and smoothing | `SOURCE_CANDIDATE` |
| ST-028 | 12 mapping presets and suggestions | `CI_PASS_CANDIDATE` |
| ST-029 | Stereo tilt XY | `SOURCE_CANDIDATE` |
| ST-031 | Shake percussion/freeze events | `DRAFT_ONLY` |
| ST-032 | Calibration and sensor fusion | `MIXED` |
| ST-033 | BLE heart strap, HRV, coherence, breath | `SOURCE_CANDIDATE` |
| ST-034 | Camera pulse | `SOURCE_CANDIDATE` |
| ST-035 | Apple Health heart rate | `DEFERRED` |
| ST-036 | Watch bridge and hand tracking | `MIXED` |
| ST-044 | Beat/breath/audio haptics | `SOURCE_CANDIDATE` |
| ST-089 | Recorded phone motion take | `DRAFT_ONLY` |
| ST-090 | Shake triggers selected drum | `DRAFT_ONLY` |
| ST-117 | Beat/field haptic real device mapping | `SOURCE_CANDIDATE` |
| ST-125 | AirPods and headphone motion | `PROPOSED` |
| ST-141 | Follow Pulse tempo (Flow) | `SOURCE_CANDIDATE` |

### Spatial / immersive audio (10)

Priority: P1. Binaural, object panner, Ambisonics, VBAP and immersive mix candidates; actual layouts, buses and host support determine availability. ADM/IAMF exports remain distinct file paths.

Target: AUv3 FX, VST3, AUv2; AAX/CLAP/LV2 where channel maps proven; standalone export

| ID | Feature | Historical evidence label |
|---|---|---|
| ST-030 | Spatial joystick with independent azimuth and elevation | `DRAFT_ONLY` |
| ST-037 | Headphone spatializer | `SOURCE_CANDIDATE` |
| ST-038 | Ambisonic encoding and rotation | `SOURCE_CANDIDATE` |
| ST-039 | SpatialScene, object trajectories and VBAP workstation controls | `DRAFT_ONLY` |
| ST-041 | ADM BWF object export | `SOURCE_CANDIDATE` |
| ST-042 | IAMF export | `DRAFT_ONLY` |
| ST-043 | Immersive mastering workflow | `MIXED` |
| ST-088 | Spatial object motion at heard time | `DRAFT_ONLY` |
| ST-115 | ADM-OSC external rig interoperability | `SOURCE_CANDIDATE` |
| ST-171 | Spatial headphone mix export | `SOURCE_CANDIDATE` |

### Field / audiovisual / film VFX (20)

Priority: P1. Audio-reactive AUv3 editor and native visual workspace; generators, spectrum, particles, kaleidoscope, blend, colour and time-synchronised visuals. Actual video frame input/output requires native visual adapters. Camera, export, compositing, subtitles and film editing are not AU audio buses.

Target: AUv3 audio/MIDI + visual UI; VST3/AU/other audio adapters for AV UI; OFX, FxPlug, FFGL, ISF and Adobe feasibility for video/VJ; standalone media

| ID | Feature | Historical evidence label |
|---|---|---|
| ST-025 | Subtitles, transcription and sample slicing | `SOURCE_CANDIDATE` |
| ST-045 | Field visuals, video and composite | `SOURCE_CANDIDATE` |
| ST-046 | H.264/HEVC, RTMP/RTMPS | `SOURCE_CANDIDATE` |
| ST-079 | Film storyboard and proposal | `DRAFT_ONLY` |
| ST-080 | Film brief to shot order | `DRAFT_ONLY` |
| ST-081 | Film shot rendering | `DRAFT_ONLY` |
| ST-082 | Location sound and narration | `DRAFT_ONLY` |
| ST-083 | Tempo-aware OTIO/EDL frames for warped audio | `DRAFT_ONLY` |
| ST-084 | HAP stage movie reference | `BLOCKED_CI` |
| ST-085 | HEVC with alpha compositing | `SOURCE_CANDIDATE` |
| ST-086 | Spherical video metadata | `DRAFT_ONLY` |
| ST-087 | Visible-frame flash limiter | `SOURCE_CANDIDATE` |
| ST-147 | Cycle Tones and Sky views | `SOURCE_CANDIDATE` |
| ST-165 | Camera video take | `SOURCE_CANDIDATE` |
| ST-166 | Video import | `SOURCE_CANDIDATE` |
| ST-167 | Video colour | `SOURCE_CANDIDATE` |
| ST-172 | Field meter looks | `SOURCE_CANDIDATE` |
| ST-173 | Kaleidoscope and blend | `SOURCE_CANDIDATE` |
| ST-174 | OTIO timeline export | `SOURCE_CANDIDATE` |
| ST-175 | Subtitle export | `SOURCE_CANDIDATE` |

### Stage / clock / networking (15)

Priority: P2. Shared timebase, MIDI/OSC/DMX, stage projection and jam. Companion/service owns network and hardware; bounded queue into DSP. Never assume a host exposes video/network buses or zero WAN delay.

Target: Standalone/companion; audio and MIDI plug-in control endpoints only where host/permissions permit; visual adapters

| ID | Feature | Historical evidence label |
|---|---|---|
| ST-040 | OSC, ADM-OSC, Art-Net, sACN | `SOURCE_CANDIDATE` |
| ST-047 | NDI, Dante/AES67, HAP, VTX, XR | `MIXED` |
| ST-057 | Nearby Jam | `MIXED` |
| ST-058 | Musical cues | `SOURCE_CANDIDATE` |
| ST-059 | Worldwide audio/video Jam | `PROPOSED` |
| ST-061 | Native MIDI Clock, MTC and Stop | `SOURCE_CANDIDATE` |
| ST-062 | One Clock web page | `SOURCE_CANDIDATE` |
| ST-113 | Ableton Link dual-node sync | `DRAFT_ONLY` |
| ST-114 | mioXL USB/DIN clock Stop under overflow | `SOURCE_CANDIDATE` |
| ST-116 | Art-Net/sACN stage control | `SOURCE_CANDIDATE` |
| ST-126 | AirPlay/external screens | `SOURCE_CANDIDATE` |
| ST-128 | HAP VTX and NDI delivery | `PROPOSED` |
| ST-151 | Follow MIDI clock and chase MTC | `SOURCE_CANDIDATE` |
| ST-152 | Network MIDI sessions | `SOURCE_CANDIDATE` |
| ST-177 | Light show cues and DMX | `SOURCE_CANDIDATE` |

### EchoelAI / creative assistance (9)

Priority: P2. Local tool proposals outside the real-time thread; typed data boundary, preview/apply/undo, optional models, no hidden cloud fallback. Only bounded non-real-time operations in plug-in UI; keep full orchestration in workstation when necessary.

Target: Workstation UI and supported plug-in editors; no model inference in audio callback

| ID | Feature | Historical evidence label |
|---|---|---|
| ST-049 | 16 rule-based Song Tools | `SOURCE_CANDIDATE` |
| ST-050 | Optional on-device language proposals | `CI_PASS_CANDIDATE` |
| ST-051 | Atomic multi-action language plans | `SOURCE_CANDIDATE` |
| ST-052 | Typed intent and prompt boundaries | `SOURCE_CANDIDATE` |
| ST-053 | Optional MLX inference | `RESEARCH_ONLY` |
| ST-054 | Privacy-aware model routing | `PROPOSED` |
| ST-091 | Bounded multi-tool EchoelAI transaction | `SOURCE_CANDIDATE` |
| ST-092 | On-device language optionality | `SOURCE_CANDIDATE` |
| ST-093 | Song metadata as untrusted data | `SOURCE_CANDIDATE` |

### Session / media interoperability (8)

Priority: P2. Preserve song, note events, channels, timecode, frames and media identity in independent exports. Formats such as AAF, DAWproject, OTIO and NDI are interchange/transport, not audio plug-in formats.

Target: Native app/workstation bridges and format-specific import/export; not disguised as AUv3

| ID | Feature | Historical evidence label |
|---|---|---|
| ST-075 | DAWproject MIDI channels and pan | `DRAFT_ONLY` |
| ST-076 | REAPER editable song and stems | `INDEPENDENT_REFERENCE_CANDIDATE` |
| ST-077 | Multi-stem AAF interchange (desktop script) | `INDEPENDENT_REFERENCE_CANDIDATE` |
| ST-078 | Offline browser mixer roundtrip | `CI_PASS_CANDIDATE` |
| ST-095 | DAWproject song interchange | `SOURCE_CANDIDATE` |
| ST-096 | CMX EDL source identities | `SOURCE_CANDIDATE` |
| ST-097 | DaVinci Resolve interchange acceptance | `SOURCE_CANDIDATE` |
| ST-098 | Houdini scene and attribute interchange | `RESEARCH_ONLY` |

### Format / device adapters (17)

Priority: P0. Per-host adapter, platform builds, companion roles, project state and compatibility; watch/tv/vision/browser roles are not audio plug-in binaries. CarPlay deferral remains.

Target: iOS/iPadOS AUv3; macOS AUv3/AUv2/VST3; Windows/Linux VST3 and other appropriate adapters; device-specific native roles

| ID | Feature | Historical evidence label |
|---|---|---|
| ST-060 | Browser creative workspace | `SOURCE_CANDIDATE` |
| ST-099 | macOS AUv3 instrument/effect extension | `CI_PASS_CANDIDATE` |
| ST-100 | macOS song mix preview and export window (unsigned) | `CI_PASS_CANDIDATE` |
| ST-101 | visionOS spatial role | `CI_PASS_CANDIDATE` |
| ST-102 | tvOS stage-monitor role | `CI_PASS_CANDIDATE` |
| ST-103 | Watch and iPhone command confirmation | `BLOCKED_CI` |
| ST-104 | Watch transport retransmission candidate | `BLOCKED_CI` |
| ST-105 | iPad multitasking and external devices | `SOURCE_CANDIDATE` |
| ST-106 | Android companion/app | `PROPOSED` |
| ST-107 | Windows native workstation | `PROPOSED` |
| ST-108 | Linux native workstation | `PROPOSED` |
| ST-109 | Full browser authoring and audio engine | `PROPOSED` |
| ST-110 | VST3 desktop plug-in binaries | `PROPOSED` |
| ST-111 | CLAP desktop plug-in binaries | `PROPOSED` |
| ST-112 | Ableton Live / AUM / REAPER host acceptance | `MIXED` |
| ST-127 | CarPlay safe limited role | `DEFERRED` |
| ST-178 | Siri and Shortcuts actions | `SOURCE_CANDIDATE` |

### Release / quality / accessibility (18)

Priority: P0. Apply all governance, content rights, privacy, release, RT performance, accessibility, onboarding and diagnostics gates across every product. Preserve deferred commerce and safety decisions.

Target: All formats; no separate DSP products implied

| ID | Feature | Historical evidence label |
|---|---|---|
| ST-056 | Fixed evaluator | `DRAFT_ONLY` |
| ST-070 | TAL Drum-style sample-layer workflow assessment | `RESEARCH_ONLY` |
| ST-071 | Avant Samples sound-library rights intake | `RESEARCH_ONLY` |
| ST-118 | RT-1 render-thread hazard census | `PROPOSED` |
| ST-119 | RT-2 offline timing harness | `SOURCE_CANDIDATE` |
| ST-120 | TestFlight build 1.0 (10101) presence | `RELEASE_VALID_ACCESS_UNKNOWN` |
| ST-121 | Apple certificate preservation | `DRAFT_ONLY` |
| ST-122 | Xcode 27 iOS and Watch acceptance | `DRAFT_ONLY` |
| ST-123 | Claude private memory hub | `BLOCKED_ACCESS` |
| ST-124 | Tool inspiration triage 2026-12-08 | `RESEARCH_ONLY` |
| ST-129 | Canonical session and correlated timebase | `PROPOSED` |
| ST-130 | Audio/video privacy and opt-in network | `SOURCE_CANDIDATE` |
| ST-133 | Plugin pack purchase and restore | `DEFERRED` |
| ST-143 | Render load meter and device stability | `SOURCE_CANDIDATE` |
| ST-179 | Self-test report and diagnostics sharing | `SOURCE_CANDIDATE` |
| ST-180 | Learn guide | `SOURCE_CANDIDATE` |
| ST-181 | VoiceOver magic tap | `SOURCE_CANDIDATE` |
| ST-182 | Keyboard shortcuts in the note editor | `SOURCE_CANDIDATE` |

## Acceptance gates

- Preserve all existing AU type/subtype/manufacturer and VST3 processor/controller identities; allocate new IDs only with implementation. Keep old parameter addresses and project migrations.
- Use portable JUCE-free DSP/state and native adapters. Respect cross-repository licensing and approved integration boundary. No separate untracked DSP fork.
- Audio callbacks: no locks, heap, I/O, network, GPU waits, model inference or UI. Visual rendering consumes bounded, timestamped snapshots off audio thread; dropping visual frames must never interrupt audio.
- Measure sample latency, host compensation, realtime p50/p95/p99/max, sample rates and block sizes, MIDI/MPE/automation, state reload, sidechains, buses, silence and tails. Zero algorithmic latency only for proven paths; digital lookahead and spectral modes remain honestly labelled.
- AUv3 custom UI: touch targets at least 44x44 pt where practicable, scalable controls, exact values, VoiceOver, keyboard alternatives, Reduce Motion and flash limits. Render may continue when the editor closes; no assumed background visual display.
- Video/VJ adapters: validate pixel/alpha/color space, resolution, timestamp/PTS, GPU ownership, frame pacing, resize, state and export. Audio-feature input must be explicit, timestamped and host-supported or imported; no fictitious audio or video buses.
- Independent host/device acceptance per product/format/OS. Use AUM/Logic Pro for iPad/Cubasis/Loopy Pro where supported and Ableton Live/REAPER/Logic Pro/Bitwig/Pro Tools as appropriate; DaVinci Resolve/Motion/Resolume for visual interfaces. Record exact versions and observed output.
- Package actual binaries with version, architecture, minimum OS, commit, checksums, rollback and accurate release notes; no public availability claim from source registration or a green CI job. AAX access/signing and all licenses remain gates.
