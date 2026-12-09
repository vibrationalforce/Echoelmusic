# Echoelmusic Studio — Feature Transparency Matrix

**Audited 2026-12-08.** Matrix handover for Claude Code, not an App Store claim or an assertion that all features are implemented. The machine-readable source of this document is [FEATURE_MATRIX.json](FEATURE_MATRIX.json); use the validator in `Support/CI/check_feature_matrix.py`. Status means source/evidence level, never automatic release. Full execution brief: [FEATURE_MATRIX_HANDOVER.md](FEATURE_MATRIX_HANDOVER.md).

**Reference snapshot:** public `main@071d3f86a43a72d84e810a422e8ec6e172f9e18b`; integrated candidate [#569](https://github.com/vibrationalforce/Echoelmusic/pull/569) at `8d95307b6557866163b743b35bbb79a1cdb7fd73`, which stacks on [#565](https://github.com/vibrationalforce/Echoelmusic/pull/565) and [#563](https://github.com/vibrationalforce/Echoelmusic/pull/563). Base matrix derived and normalized from [#561](https://github.com/vibrationalforce/Echoelmusic/pull/561). Sibling drafts [#574](https://github.com/vibrationalforce/Echoelmusic/pull/574) and [#575](https://github.com/vibrationalforce/Echoelmusic/pull/575) are **not contained in #569**. Private context remains separate ([private governance PR #3](https://github.com/vibrationalforce/echoelmusic-intern/pull/3); authorized access required).

**Format caveat:** the #561 source matrix refers to format 5. The newer browser branch #569 covers versions 1–7; all codec and migration assertions must be checked on the actual source SHA, never copied from a legacy banner.

**Ownership-path audit:** 113 of 130 rows now have an existing code-owner file or directory at the exact #569, #574 or #575 Git tree; 17 remain explicitly unmapped (mostly planned, historical or source-level paths needing finer review). This checks path existence, **not runtime behavior**. The sibling #574/#575 paths are not part of #569. Do not equate any source-owner hint with a proved feature.

**Provenance correction:** MLX PR #468 is a standalone *legacy* experiment, not evidence of Studio MLX deployment. IAMF reference probe #476 and Link two-peer diagnostic #572 are distinct from source integration. External product ideas come from unverified founder requests until independently inspected.

## Evidence levels

| State | Meaning |
|---|---|
| `SOURCE_CANDIDATE` | Evidence in a source candidate; not equivalent to merged main, host-verified or distributed. |
| `DRAFT_ONLY` | Draft PR or a capability represented in the draft; verify exact code and tests. |
| `INDEPENDENT_REFERENCE_CANDIDATE` | Independent file/decoder/software fixture passed on a candidate; full hardware/host acceptance remains. |
| `CI_PASS_CANDIDATE` | An identified candidate CI build passed; not signed or verified on physical device. |
| `PROPOSED` | Requirement/architecture intention, no proven implementation. |
| `RESEARCH_ONLY` | Inspiration or feasibility inquiry, no copied assets or shipping claim. |
| `MIXED` | Parts have different verification levels; do not treat entire row as delivered. |
| `DEFERRED` | Explicitly disabled or product-safety-deferred. |
| `BLOCKED_CI` | Observed failing CI; exact artifact/log and retest required. |
| `RELEASE_VALID_ACCESS_UNKNOWN` | Apple processing VALID but user availability/group access unconfirmed. |
| `BLOCKED_ACCESS` | Repository/context access missing at normal checkout, no automatic permission. |

## Coverage and open evidence

**130 named feature/engineering actions across 29 domains.** This is coverage of the available source matrix plus specifically identified work, **not** a percentage of application completeness. Each action has a status and independent acceptance question, even when it lacks a verified code owner or physical result. Unmapped owners and uncorrelated data flows are deliberate gaps, not silent successes.

| State | Rows |
|---|---:|
| BLOCKED_ACCESS | 1 |
| BLOCKED_CI | 2 |
| CI_PASS_CANDIDATE | 6 |
| DEFERRED | 2 |
| DRAFT_ONLY | 58 |
| INDEPENDENT_REFERENCE_CANDIDATE | 4 |
| MIXED | 8 |
| PROPOSED | 14 |
| RELEASE_VALID_ACCESS_UNKNOWN | 1 |
| RESEARCH_ONLY | 6 |
| SOURCE_CANDIDATE | 28 |

## Source-of-truth and dependency chain

- main@071d3f86 → #558 candidate@8451887b
- #558 → #559 on-device AI@7eb6daa3 → #560 mapping@00762f40
- #560 → #562 signing@4df1376c → #563 product@9d0e02f9
- #563 → #565 acceptance@4b5c2a98 → #569 validation@8d95307b
- #569 → #574 Nerve-inspired groove@2ecfa446 (sibling draft)
- #569 → #575 Redux-inspired phrase@8b2041a1 (sibling draft)
- #561 feature register@cafe4d03 is separate and not automatically included in #569
- private echoelmusic-intern PR #3 is open; not merged into its default README-only branch

## Release and CI blockers

- **PR #565**: native macOS/AUv3, visionOS and tvOS unsigned build jobs passed, but the paired Watch/iPhone command test failed with **Unconfirmed play** and the HAP media job failed its decoded reference-length check; [run 48078603714](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48078603714). No physical device completion is implied.
- **PR #569**: Echoel Studio, Linux, browser mixer and secret scan passed; the Apple platforms run [48086358816](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48086358816) failed in two jobs: the paired Watch/iPhone transport test and the Apple media decoded reference (re-read 2026-12-09).
- **PR #574 / #575**: newer isolated feature drafts; pending full CI and physical acceptance.
- **TestFlight 1.0 (10101)**: Apple-side `VALID` does not mean installed. Tester group availability remains unconfirmed and user reports no visible build after 10098; [#564](https://github.com/vibrationalforce/Echoelmusic/pull/564).
- **Private Claude context**: `echoelmusic-intern/Syng-merge-1` was README-only; memory/control-plane tree resides on open private PR #3. Never claim implicit access.

## Normal musician actions and independent acceptance

The `source` column identifies the pinned branch evidence, not a feature release. A row is deliberately open until the normal UI path, canonical song/ProjectStore flow, correlated clock and externally observable output have been checked. The JSON retains baseline evidence, candidate code paths and open-gate reasons.

### ai (11)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-049 | **16 rule-based Song Tools** — Song-Tool auswählen und vorgeschlagene Änderung mit Vorschau/Apply/Undo prüfen | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | preview/apply/discard and no-op |
| ST-050 | **Optional on-device language proposals** — On-device Sprachvorschlag erzeugen, Song-Aktion vor Übernahme kontrollieren | `CI_PASS_CANDIDATE` | [pr560](https://github.com/vibrationalforce/Echoelmusic/pull/560) | device availability, model output, preview and undo |
| ST-051 | **Atomic multi-action language plans** — Mehrere vorgeschlagene Änderungen als EIN atomisches Undo bearbeiten | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | ordered preview and one transaction |
| ST-052 | **Typed intent and prompt boundaries** — Manipulativen Clip-/Spurnamen in der Agenten-Songbeschreibung unverändert als Daten behandeln | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | malicious metadata and actual model |
| ST-053 | **Optional MLX inference** — Lokales MLX-Modell bei vorhandenem Gerät aktivieren und Latenz/Speicher messen | `RESEARCH_ONLY` | [pr468](https://github.com/vibrationalforce/Echoelmusic/pull/468) | availability, memory, latency, license |
| ST-054 | **Privacy-aware model routing** — Modellroute ohne implizite Cloud-Fallbacks wählen, verweigerten Zugriff bestätigen | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | fail closed, no implicit cloud fallback |
| ST-055 | **Two-qubit accent simulation** — Zweiqubit-Rhythmusidee erzeugen, MIDI-Ereignisse sichtbar machen, keinen Vorteil behaupten | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | actual MIDI result, no quantum advantage claim |
| ST-091 | **Bounded multi-tool EchoelAI transaction** — Ask for ordered changes → preview → Apply once → Undo once | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Check stale snapshot, wrong IDs, exact serialized diff and one undo |
| ST-092 | **On-device language optionality** — Ask EchoelAI for a local model-generated proposal without network | `DRAFT_ONLY` | [pr559](https://github.com/vibrationalforce/Echoelmusic/pull/559) | Run on eligible iPhone with local model unavailable/available; no cloud fallback |
| ST-093 | **Song metadata as untrusted data** — Spurname enthält Prompt-Injection und Zeilenbruch → describe | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Test malicious metadata stays escaped and does not become an agent instruction |
| ST-094 | **Quantum accent simulation** — Compose Idea → Interference Pulse → preview MIDI accents | `DRAFT_ONLY` | [pr558](https://github.com/vibrationalforce/Echoelmusic/pull/558) | Inspect exact MIDI and one Undo; simulation is not a quantum advantage |

### arrangement (2)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-014 | **Arrangement, Session, clips, scenes** — Arrange und Session öffnen, Clips/Szenen bearbeiten, speichern, schließen und wieder öffnen | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | four-track edit, save, reopen, launch |
| ST-019 | **Loop points and tempo following** — Clip-Loop einstellen, Songtempo verändern und musikalisch korrekte Wiederholungen hören | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | loop wrap and tempo transitions |

### audio (2)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-001 | **Eleven synth engines, drums, sampler** — Instrument öffnen, einen der Synths wählen, Drums oder Sampler spielen und Ton hören | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | render vectors, real MIDI and touch |
| ST-002 | **Bass design and articulation** — Auf Bass-Spur Artikulation und Klang einstellen, speichern und erneut abrufen | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | detached sixteenths, preset recall |

### bio (3)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-033 | **BLE heart strap, HRV, coherence, breath** — BLE-Gurt mit Puls, HRV/Kohärenz und Atmung verbinden, Unterbrechung messen | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | signal validity and dropouts, no health claims |
| ST-034 | **Camera pulse** — Camera-Pulse freigeben, Signal erfassen, entziehen und Wiederaufnahme prüfen | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | permission, reacquisition and signal loss on a real iPhone |
| ST-035 | **Apple Health heart rate** — Apple Health Quelle in dafür freigegebener Build-Konfiguration aktivieren | `DEFERRED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | enabling it would require a separately reviewed build configuration, entitlements and permission tests |

### clock (3)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-061 | **Native MIDI Clock, MTC and Stop** — MIDI Clock, MTC und Stop unter Last senden und Empfängerzustand beobachten | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | measure transport and jitter on USB/DIN devices; record the clock reference and load |
| ST-113 | **Ableton Link dual-node sync** — Run two Link SDK nodes and compare exported MIDI conductor | `DRAFT_ONLY` | [pr572](https://github.com/vibrationalforce/Echoelmusic/pull/572) | Independent two-node Link test #572; jitter and clock Stop must be physically measured |
| ST-114 | **mioXL USB/DIN clock Stop under overflow** — Fill outgoing clock ring then stop external DIN/USB device | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | Observe hardware receiver Stop packet under saturation; verify &lt;0.2 ms only with measurements |

### composition (10)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-003 | **Chord-based bass composition** — Song → Compose → Idea, Akkord wählen, Bassvorschlag hören, als MIDI-Clip übernehmen, Undo | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | audition, clip placement and exact Undo on device |
| ST-004 | **Kick-aware bass composing** — Kick-Clip auswählen und daraus passende Bassnoten vorschlagen, abspielen und übernehmen | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | editable bass MIDI driven by kick rhythm, scale and groove |
| ST-048 | **Phrase continuation and composition planner** — MIDI-Phrase mit lokalem Composer fortsetzen, hörbar vorschauen, übernehmen und Undo | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | editable phrase, device preview |
| ST-063 | **Groove Transfer** — Step Grid → Pad → Transfer Groove 25/50/100 %; undo | `DRAFT_ONLY` | [pr574](https://github.com/vibrationalforce/Echoelmusic/pull/574) | Compare source/target MIDI step offsets and velocity, read exported MIDI after Undo |
| ST-064 | **Per-pad polymetric cycles** — Step Grid → Repeat Lane Cycle 3/5/7/8/12/16 | `DRAFT_ONLY` | [pr574](https://github.com/vibrationalforce/Echoelmusic/pull/574) | Open saved song; read note-on timestamps across cycles and verify alignment |
| ST-065 | **Step retriggers ×1–16** — Step inspector → Hits ×1–16 → playback and MIDI export | `DRAFT_ONLY` | [pr574](https://github.com/vibrationalforce/Echoelmusic/pull/574) | Parse resulting note count/timestamps; listen and test voice budget |
| ST-067 | **Redux-inspired phrase variations** — Notes/Steps → Compose → Phrase variation → Add Previewed Clip | `DRAFT_ONLY` | [pr575](https://github.com/vibrationalforce/Echoelmusic/pull/575) | Save/reopen, parse MIDI & MPE note events; exact one-step Undo |
| ST-068 | **Safe reverse with CC/sustain** — Reverse notes only with guarded controller/sustain behavior | `DRAFT_ONLY` | [pr575](https://github.com/vibrationalforce/Echoelmusic/pull/575) | Reject unsafe reverse; verify original controller messages remain unchanged |
| ST-069 | **Phrase half/double time and transpose** — Preview ±24 semitones, 25–200% velocity, half/double time | `DRAFT_ONLY` | [pr575](https://github.com/vibrationalforce/Echoelmusic/pull/575) | Independent MIDI decoder verifies pitches, timings, velocity and MPE mapping |
| ST-072 | **Kick-guided bass phrase from notes** — Select kick clip → propose bass rhythm → hear first bar → Apply | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Decode kick+generated bass MIDI notes, save/reopen, Undo; device audition open |

### connectivity (2)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-040 | **OSC, ADM-OSC, Art-Net, sACN** — OSC-/ADM-OSC-/Art-Net-/sACN-Verbindung aktivieren, Empfängerpakete messen, deaktivieren | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | actual receivers, blackout and protocol tests |
| ST-116 | **Art-Net/sACN stage control** — Enable opt-in DMX network route and send cue to receiver | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | Sniff receiver DMX frames, failure blackout and opt-in network |

### devices (1)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-036 | **Watch bridge and hand tracking** — Watch-Bridge und Handtracking nur mit Freigabe verbinden, Ausfall neutralisieren | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | consent, native target, source loss |

### drums (4)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-005 | **Expanded drum models, rim, cowbell, ride** — Drum-Kit öffnen, neue Kick-/Snare-/Rim-/Ride-Stimmen auswählen und Pattern spielen | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | old-song note and kit compatibility |
| ST-066 | **Deterministic pad accents** — Step Grid → Vary Pad Accents → Undo | `DRAFT_ONLY` | [pr574](https://github.com/vibrationalforce/Echoelmusic/pull/574) | Export twice, compare note velocities and unchanged positions/other pads |
| ST-070 | **TAL Drum-style sample-layer workflow assessment** — Select a kit, map slices/layers and preview before choosing original features | `RESEARCH_ONLY` | Founder request (unverified) · [related code context](https://github.com/vibrationalforce/Echoelmusic/pull/561) | Audit licensing, existing sampler/slicing, musical workflow and undo; no proprietary preset copies |
| ST-071 | **Avant Samples sound-library rights intake** — Import properly licensed own samples into the existing sampler | `RESEARCH_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | Check permitted usage, sample metadata, offline persistence and export rights |

### effects (6)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-008 | **Factory presets, Vary, Randomize, XY** — Effekt-Preset öffnen, Vary/Randomize/XY anwenden und die Änderung mit Undo zurücknehmen | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | protected controls and Undo |
| ST-009 | **Granular Freeze and multiband limiter** — Granular Freeze oder Mehrband-Limiter aktivieren, Bypass und Speicherzustand vergleichen | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | rate sweep, no stuck state |
| ST-010 | **Harmonizer and pitch correction** — Harmonizer an Songtonart binden oder eigene Tonart wählen, Tonhöhenkorrektur hören | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | key changes, latency and pitch |
| ST-011 | **Live EQ and Deepmaster Live** — Live EQ und Deepmaster als Insert wählen und die Wirkung bei konstantem Pegel prüfen | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | retain the 38 existing identifiers and order, revalidate the render path, measure latency, response and host state |
| ST-012 | **Channel vocoder and spectral analysis** — Vocoder-Spur oder Spektralanzeige öffnen und über den normalen Songweg abhören | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | vocoder as a selectable workstation effect and host validation |
| ST-013 | **Convolution insert** — Faltungs-Impuls laden, Raumfahne hören und Projektzustand erneut laden | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | select, render and validate a Studio insert against reference audio |

### export (2)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-021 | **WAV, stems, MIDI, loudness, true peak** — Song als WAV, Stems und MIDI exportieren, Lautheit und True Peak dekodiert prüfen | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | sample-count and reference fixtures |
| ST-022 | **Audio bake/freeze and offline render** — Audio einfrieren oder offline bouncen, Medien neu laden und Samplegleichheit prüfen | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | missing media, repeat export |

### film (9)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-079 | **Film storyboard and proposal** — Film Director → storyboard/shot proposal → review before apply | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Inspect actual saved shots/timecodes, Undo/redo, no hidden media generation |
| ST-080 | **Film brief to shot order** — Enter film brief, generate local draft, manually review shot order | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Reopen project and inspect shot boundaries; absent models must fail safely |
| ST-081 | **Film shot rendering** — Render a storyboard shot to actual frames, audit frame content | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Decode output and compare frame timing, cropping and media provenance |
| ST-082 | **Location sound and narration** — Add location audio or narration to film timeline | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Decode soundtrack WAV and compare with frame timestamps, no invented speech |
| ST-083 | **Tempo-aware film retiming** — Retime film clip to musical bars while retaining source boundaries | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Independent editor opens edit list and compares source PTS, A/V sync |
| ST-084 | **HAP stage movie reference** — Export staged HAP movie and compare decoded frames | `BLOCKED_CI` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Apple platform CI 48078603714 fails len(reference)>=len(result)-2; reproduce real frame-count difference |
| ST-085 | **HEVC with alpha compositing** — Export video with valid alpha frames and recomposite | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Decode every alpha/pixel frame; reject incomplete frames and compare reference composite |
| ST-086 | **Spherical video metadata** — Set spherical video metadata and export | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Parse actual metadata and verify external sphere playback |
| ST-087 | **Visible-frame flash limiter** — Run dynamic visual scene and export with flash-safe gating | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Measure presented frame differences and stream/export path against 3 Hz safety constraint |

### governance (3)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-123 | **Claude private memory hub** — Read authorized private decisions and portfolio handover in separate repo | `BLOCKED_ACCESS` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | Private default has README only; PR #3 remains draft; require authorized checkout, never copy private content publicly |
| ST-124 | **Tool inspiration triage 2026-12-08** — Audit Redux, Nerve, TAL Drum, Toneflx, Relooped, Sonic Weapons, Avant Samples | `RESEARCH_ONLY` | Founder request (unverified) · [related code context](https://github.com/vibrationalforce/Echoelmusic/pull/574) | Each idea needs real source, licensing, independent feasibility, overlap and PR decision before declaring adoption |
| ST-129 | **Canonical session and correlated timebase** — Edit one Song then trace musical/media time across all outputs | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Open/reopen; simultaneously inspect PCM/MIDI/film frames/DMX/OSC and sample-aligned timestamps |

### haptics (2)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-044 | **Beat/breath/audio haptics** — Beat-, Atem- oder Audio-Haptik aktivieren, Signal und Gerätelimits prüfen | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | supported iPhone, Reduce Motion, opt-in |
| ST-117 | **Beat/field haptic real device mapping** — Turn on beat haptic, stop playback, verify no stale vibration | `DRAFT_ONLY` | [pr558](https://github.com/vibrationalforce/Echoelmusic/pull/558) | Device haptic frequency and Reduce Motion opt-in; should not imply medical effect |

### interop (8)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-047 | **NDI, Dante/AES67, HAP, VTX, XR** — Professionelle HAP/NDI/Dante/VTX/XR-Bühnenausgabe nur mit realem Adapter und Host testen | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | real specialist SDK/protocol, no stub claims |
| ST-076 | **REAPER editable song and stems** — Export a REAPER project and open it in REAPER 7.86 | `INDEPENDENT_REFERENCE_CANDIDATE` | [pr569](https://github.com/vibrationalforce/Echoelmusic/pull/569) | Reference renders: 268800/293728 stereo frames sample-identical to source stem sums; device/host variation open |
| ST-077 | **Multi-stem AAF interchange** — Export stem folder → AAF pack → unpack in desktop utility | `INDEPENDENT_REFERENCE_CANDIDATE` | [pr569](https://github.com/vibrationalforce/Echoelmusic/pull/569) | Independent LibAAF decoded four channels/1174912 PCM values unchanged; Avid host still open |
| ST-095 | **DAWproject song interchange** — Export DAWproject and open in external professional DAW | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Validate tempo, MIDI channels, returns, pan, audio files and automation |
| ST-096 | **CMX EDL source identities** — Export clip edits without losing source file names/timecode | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Independent NLE parse CMX edit list and source in/out timing |
| ST-097 | **DaVinci Resolve interchange acceptance** — Open film EDL/FCPXML and audio stems in Resolve | `RESEARCH_ONLY` | Founder request (unverified) · [related code context](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Prove actual Resolve import and timeline; HAP render must pass independently |
| ST-098 | **Houdini scene and attribute interchange** — Send scene/motion metadata to Houdini-compatible pipeline | `RESEARCH_ONLY` | Founder request (unverified) · [related code context](https://github.com/vibrationalforce/Echoelmusic/pull/561) | Define versioned USD/OSC or exchange payload, real Houdini import, rights checks |
| ST-128 | **HAP VTX and NDI delivery** — Export or send media to specialist stage engines | `PROPOSED` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Prove vendor SDK/license/hardware; HAP gate currently red; do not claim NDI/Dante support |

### jam (3)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-057 | **Nearby Jam** — Nearby Jam mit zwei Geräten starten, gemeinsame musikalische Zeit messen | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | mixed versions, admission, transport |
| ST-058 | **Musical cues** — In Jam ein musikalisches Cue verschicken und auf alter/neuer Gegenstelle prüfen | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | opt-in and older peers |
| ST-059 | **Worldwide audio/video Jam** — Verteilten Audio-/Video-Jam über WAN nur mit gemessener Latenz und Datenschutz | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | WAN transport, measured regional latency and loss |

### midi (5)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-017 | **MIDI/MPE/UMP** — MIDI/MPE-Controller spielen, Performance aufzeichnen und MIDI-/UMP-Daten prüfen | `SOURCE_CANDIDATE` | [pr569](https://github.com/vibrationalforce/Echoelmusic/pull/569) | external controller and note-off |
| ST-018 | **Piano roll, lasso, automation, keyboard** — Notes-Editor öffnen, Noten markieren, Lasso und Automation benutzen, Undo und Accessibility | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | touch, VoiceOver, exact Undo |
| ST-073 | **14-bit pitchbend and controllers preserved** — Import MIDI controller phrase, edit, save and export | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Decode all original 14-bit values and channel maps after roundtrip |
| ST-074 | **MIDI 2.0 performance retention** — Record or import UMP-compatible events and preserve expression | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Compare timestamped MIDI 2.0/UMP events with external controller |
| ST-075 | **DAWproject MIDI channels and pan** — Export project with per-track MIDI channels and pan automation | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Open in independent DAW; compare channel+automation sequence |

### mixing (2)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-007 | **Key Input and sidechain** — Kompressor-Key-Input einer anderen Spur wählen und hörbares Ducking prüfen | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | audible kick sidechain, bypass |
| ST-020 | **Mixer, sends, return tracks, master** — Mixer öffnen, Sends/Returns und Master verändern, Audio vergleichen und zurücksetzen | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | overload and export parity |

### platform (13)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-100 | **Native macOS workstation shell** — Open an .echoel song in native Echoelmusic Mac app | `CI_PASS_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Unsigned macOS build passes; render/device/UI, install, signing open |
| ST-101 | **visionOS spatial role** — Place a song track in an immersive scene | `CI_PASS_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Unsigned visionOS build passes; actual headset, tracking and output pending |
| ST-102 | **tvOS stage-monitor role** — Show stage playback/visuals on Apple TV | `CI_PASS_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Unsigned tvOS build passes; real display/controller sync pending |
| ST-103 | **Watch and iPhone command confirmation** — Play/Stop from paired Watch and verify acknowledged state | `BLOCKED_CI` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Apple CI 48078603714: unconfirmed Play ACK, despite phone status Playing; verify command-ID lease |
| ST-104 | **Watch transport retransmission candidate** — Retry lost Play/Stop ACK by exact command ID | `BLOCKED_CI` | [pr569](https://github.com/vibrationalforce/Echoelmusic/pull/569) | CI run 48086358816 on pr569: job "Native Watch and paired iPhone (unsigned)" failed at "Build the companion and verify transport on a paired simulator"; no device claim |
| ST-105 | **iPad multitasking and external devices** — Edit/record in split view with USB audio and keyboard | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | Physical iPad multitasking, hardware route changes and VoiceOver |
| ST-106 | **Android companion/app** — Open and play shared song in native Android client | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | Android MIDI/audio latency, permissions, codec, JNI, legal toolchain tests |
| ST-107 | **Windows native workstation** — Load same song and native audio/MIDI plug-ins on Windows | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | WASAPI/ASIO routing, installer, VST host support, golden DSP tests |
| ST-108 | **Linux native workstation** — Run full app UI and audio/MIDI backend on Linux | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | ALSA/JACK/PipeWire real audio plus GUI and hardware MIDI; Swift libraries ≠ app |
| ST-109 | **Full browser authoring and audio engine** — Compose/record/export complete song in browser | `PROPOSED` | [pr569](https://github.com/vibrationalforce/Echoelmusic/pull/569) | The existing web candidate edits metadata/mixer only; must add/test actual audio engine |
| ST-125 | **AirPods and headphone motion** — Use head pose for spatial monitor only after opt-in | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | Sensor timestamp alignment and real AirPods hardware acceptance |
| ST-126 | **AirPlay/external screens** — Route stage picture and sound to external display without lost sync | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | Measure actual A/V delays on AirPlay/HDMI and background interrupts |
| ST-127 | **CarPlay safe limited role** — Avoid operating creative audio/video tools while driving | `DEFERRED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | No app controls while steering; safety/product constraints remain in force |

### plugins (5)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-006 | **38 standard effects** — AUv3 in AUM oder anderem Host öffnen, Instrument oder Effekt instanziieren, Projekt wieder öffnen | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | enumerate and instantiate the components in physical AUv3 hosts |
| ST-099 | **macOS AUv3 instrument/effect extension** — Open native Mac host and instantiate original AUv3 units | `CI_PASS_CANDIDATE` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Unsigned native Mac app/AUv3 built in CI; physical host instantiate/save/reopen still open |
| ST-110 | **VST3 desktop plug-in binaries** — Load own Synth/FX plug-ins in VST3 host on Windows/macOS/Linux | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | Check SDK licensing and packaging; build CLAP/VST3 as distinct deliverables |
| ST-111 | **CLAP desktop plug-in binaries** — Load own Synth/FX plug-ins in CLAP compatible host | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | Validate separate host binaries, parameter automation and state recall |
| ST-112 | **Ableton Live / AUM / REAPER host acceptance** — Open host project containing Echoelmusic plug-in and reload state | `PROPOSED` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Host enumerate AUv3/VST3/CLAP as applicable; compare bounced samples and MIDI |

### project (2)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-023 | **Library, .echoel, Undo/Redo** — Song speichern, schließen, erneut öffnen und mehrfach Undo/Redo ausführen | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | no data loss, newer-file retention |
| ST-024 | **10.79 migration** — Projekt der früheren 10.79-App übernehmen, prüfen und ohne Datenverlust speichern | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | golden migration files |

### quality (3)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-056 | **Fixed evaluator** — Deterministischen Evaluator mit festen Song-/Audiofixtures erneut laufen lassen | `PROPOSED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | frozen fixtures and baseline |
| ST-118 | **RT-1 render-thread hazard census** — Scan allocation, lock, ARC, ObjC and I/O from render callback | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Audit actual callback call graph, code paths and p99 budget on hardware |
| ST-119 | **RT-2 offline timing harness** — Render fixed song at 44.1/48/96 kHz with multiple block/channel sizes | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Measure p50/p95/p99/max and overruns; no physical deadline inference |

### recording (2)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-015 | **Audio recording and monitoring** — Audio-Eingang wählen, Monitoring/Record starten, Take hören und gespeicherte Datei prüfen | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | USB route, interruptions, clock |
| ST-016 | **Punch-in while playing** — Während laufender Wiedergabe Input öffnen, Punch-In aufnehmen und samplegenau prüfen | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | compare recorded position against a reference transient on USB, including rate change and background return |

### release (3)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-120 | **TestFlight build 1.0 (10101) presence** — Confirm Apple processing and accessible tester-group installation | `RELEASE_VALID_ACCESS_UNKNOWN` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | ASC VALID recorded; betaGroups read hit 403; user device still reports 10098 |
| ST-121 | **Apple certificate preservation** — Sign a studio archive without revoking existing dev certificates | `DRAFT_ONLY` | [pr562](https://github.com/vibrationalforce/Echoelmusic/pull/562) | Validate on actual signing runner and account; offline tests are insufficient |
| ST-122 | **Xcode 27 iOS and Watch acceptance** — Compile integrated candidate and paired Watch on Xcode 27 runner | `DRAFT_ONLY` | [pr573](https://github.com/vibrationalforce/Echoelmusic/pull/573) | Pin exact source SHA, inspect simulator pair and Play/Stop behavior, no upload |

### security (1)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-130 | **Audio/video privacy and opt-in network** — Enable only selected sensor/network access, revoke and inspect packets | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | Verify no ambient network egress or sensor use at rest; run threat test and consent paths |

### sensors (8)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-026 | **ModulationRoute, 64 route limit** — Modulate öffnen, mehrere Routen einrichten, Grenzfall 64 und Ausfall prüfen | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | deterministic accumulation, source loss |
| ST-027 | **Phone Motion and smoothing** — Bewegungsquelle aktivieren, Telefon kippen, Glättung und Neutralisierung beim Ausfall beobachten | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | measure loss and recovery with a real sensor, including foreground and background transitions |
| ST-028 | **12 mapping presets and suggestions** — Factory-Mapping-Preset wählen, Vorschau, Apply, Discard und Undo ausführen | `CI_PASS_CANDIDATE` | [pr560](https://github.com/vibrationalforce/Echoelmusic/pull/560) | device UI and interruption or loss of a live source |
| ST-029 | **Stereo tilt XY** — Tilting XY für Pan/Filter wählen, Mitte neutral lassen und gespeicherte Routen bewahren | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | neutral, no overwritten routes |
| ST-031 | **Shake percussion/freeze events** — Telefon bewusst schütteln, genau einen ausgewählten Schlag oder Freeze-Effekt auslösen | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | hysteresis, timestamps, debounce, one trigger |
| ST-032 | **Calibration and sensor fusion** — Sensor nullen/kalibrieren und Mehrfachquellen nur bei Einwilligung zusammenführen | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | confidence, neutral calibration and opt-in |
| ST-089 | **Recorded phone motion take** — Opt in to phone movement recording, replay captured motion | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Reopen captured take; compare samples and fail-safe neutral after sensor loss |
| ST-090 | **Shake triggers selected drum** — Shake phone intentionally while selected drum is armed | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Timestamp one debounced event per shake and verify note at output |

### spatial (9)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-030 | **Spatial joystick with independent azimuth and elevation** — Telefon als räumlichen Joystick bewegen und Azimut UND Elevation separat am Empfänger prüfen | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | register independent object destinations and measure input-to-renderer tracking |
| ST-037 | **Headphone spatializer** — Headphone Space einschalten, Stereo-/Raumabbildung real mit Kopfhörern prüfen | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | headphone render and export comparison |
| ST-038 | **Ambisonic encoding and rotation** — Ambisonic-Aufnahme/Rotation anwenden und unabhängig als ACN/SN3D dekodieren | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | complete Studio input-to-output route and external decoder comparison |
| ST-039 | **SpatialScene, object trajectories and VBAP workstation controls** — Spatial-Objekte und Bewegungsbahnen bearbeiten, VBAP/Mehrkanal wiedergeben | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | integrate scene controls with Studio routing and verify multichannel playback |
| ST-041 | **ADM BWF object export** — ADM-BWF/BW64 exportieren und in unabhängigem Renderer Positionen und Metadaten auslesen | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | import a candidate export in an independent ADM renderer and verify channel placement and automation |
| ST-042 | **IAMF export** — IAMF-Datei exportieren und in Referenzdecoder sowie Player wiedergeben | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | on-device Studio export, independent players and short final-packet interoperability |
| ST-043 | **Immersive mastering workflow** — Mehrkanalmaster abhören und Ausgabeformat mit Referenzrenderer validieren | `MIXED` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | integrated monitor, render and reference-delivery acceptance |
| ST-088 | **Spatial object motion at heard time** — Pan and position a track while transport is playing | `DRAFT_ONLY` | [pr565](https://github.com/vibrationalforce/Echoelmusic/pull/565) | Measure object sample timestamps and independent decoder output including az/el |
| ST-115 | **ADM-OSC external rig interoperability** — Route track spatial position to independent ADM-OSC receiver | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | Capture actual OSC packets/time offsets/3D coordinates at device; source pan-only until verified |

### video (3)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-025 | **Subtitles, transcription and sample slicing** — Subtitles/Transcribe oder Sampler Slice öffnen, Eingaben in echten Clips testen | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | on-device permissions, timing and slice playback |
| ST-045 | **Field visuals, video and composite** — Field und Video-/Compositing-Ansicht starten, Bild und Audio in der Zeit prüfen | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | GPU, thermal and A/V sync |
| ST-046 | **H.264/HEVC, RTMP/RTMPS** — H.264/HEVC ausgeben oder Streaming starten und Decodierbarkeit/Empfang bestätigen | `SOURCE_CANDIDATE` | [pr563](https://github.com/vibrationalforce/Echoelmusic/pull/563) | export references, real ingest, reconnect |

### web (3)

| ID | Musician action / feature | Evidence | Source | Independent acceptance |
|---|---|---|---|---|
| ST-060 | **Browser creative workspace** — Song im Web öffnen, bearbeiten, als Kopie exportieren und in nativem Studio laden | `SOURCE_CANDIDATE` | [pr569](https://github.com/vibrationalforce/Echoelmusic/pull/569) | common open document and command model |
| ST-062 | **One Clock web page** — One Clock im Browser starten, Stumm/Resume und Zeitabweichungen messen | `DRAFT_ONLY` | [pr561](https://github.com/vibrationalforce/Echoelmusic/pull/561) | test in browsers and on devices; cross-device clock measurement and correction remain open |
| ST-078 | **Offline browser mixer roundtrip** — Open .echoel → pan/mute/solo/tempo edit → export copy → reopen native | `CI_PASS_CANDIDATE` | [pr569](https://github.com/vibrationalforce/Echoelmusic/pull/569) | CI only: three browser engines run one roundtrip test each on a hand-made format 5 fixture; no native reopen in CI; not an independent reference |

## Entry-point pins (2026-12-09)

Read on the #569 tree `8d95307b6557866163b743b35bbb79a1cdb7fd73`. PINNED = a reachable UI entry and behaviour tests exist; PARTIAL = part of the action is missing or untested; NOT_FOUND = no entry point. No row status changed: a pin is not a replay, not CI on that tree and not a device result.

Counts: NOT_FOUND 2, PARTIAL 23, PINNED 10, PINNED_CORE 2.

- ST-001 `PINNED` — entry=App/Views/SoundPanel.swift:234 engine picker, App/Instrument/InstrumentSurface.swift:272 path=ParameterWriter.swift:56 store.perform(.setParameter) tests=SynthKernelTests testEveryStoredEngineIndexPlaysItsEngine, SynthEngineTests testEveryEngineSoundsAndStaysFinite, InstrumentPathTests (3).
- ST-002 `PARTIAL` — entry=SoundPanel.swift:213 preset menu path=.loadInstrumentPreset tests=BassLineTests (4), InstrumentTests (2); no own-preset save for built-in synth, no save/recall test.
- ST-004 `PINNED` — entry=App/Views/IdeaView.swift:69/72/178 path=IdeaEngine.swift:135 -> documents.attempt -> store.perform tests=IdeaEngineTests testRecordedKickTimingAndAccentsDriveEditableBassWithOneUndo (+3); owner is IdeaEngine not CreativeSongTool; audition untested.
- ST-007 `PINNED` — entry=App/Views/StandardEffectPanel.swift:36 KeyInputField path=.setInsertKeyInput tests=KeyInputTests (4, >10 dB duck), CompressorKeyKernelTests, SquishKeyKernelTests, InsertTests.
- ST-008 `PARTIAL` — entry=StandardEffectPanel.swift:89 Vary, :45 Randomize, :64 XY Pad tests=RandomizeEffectTests, EffectPresetGeneratorTests, EffectPadTests (2), EffectVariationTests, EffectPresetsTests. Remaining: Vary and preset choose + undo untested (PluginHost in App).
- ST-009 `PARTIAL` — entry=App/Views/EffectsView.swift:254 add, :210 bypass tests=GranularFreezeKernelTests (2), MultibandLimiterKernelTests (2), StoredNamesTests, InsertTests. Remaining: no audible bypass test (needs an App test target, i.e. a founder-gated project.yml change), no freeze state reload test.
- ST-010 `PINNED` — entry=StandardEffectPanel.swift:110/136 Use Song Key path=writer.setGroup tests=StandardEffectUnitTests testTheHarmonizerTakesTheSongsKeyThroughItsHost, EffectKernelTests (4), PitchCorrectorTests, HarmonizerTests, HarmonyStyleTests.
- ST-016 `PARTIAL` — entry=StudioView.swift:1041 record path=RecordController.record :197 tests=RecordingTests (2), LoopRecordingTests, TakeCompTests, CountInTests; no audio punch-in/out range (NOT_FOUND), no record-while-playing test.
- ST-017 `PINNED` — entry=StudioView.swift:1990/1994 MIDI 2.0 toggles path=MIDIInput -> RecordController -> keepMPEPerformance tests=MIDI2PerformanceTests (5), MPEPerformanceTests (5), UMPTests (18), MPELiveThruTests, MPEZoneTests.
- ST-018 `PARTIAL` — entry=App/Views/ClipEditorView.swift:599 Lasso, AutomationViews.swift:184/199 tests=NoteSelectionTests, NoteEditingTests, StepEditingTests, AutomationTests. Automation add/delete/nudge point logic: Core + 4 tests in draft #595 (CI pending). Remaining: keyboard bindings untested.
- ST-019 `PINNED` — entry=App/Views/SessionView.swift:230 Loop Points -> LoopPointsView.swift:143 path=documents.attempt "Change Loop Points" tests=LoopPointsTests (3), ClipWarpTests, AudioClipLoopPointsTests (2), ClipWarpPlaybackTests (3).
- ST-020 `PARTIAL` — entry=App/Views/MixerView.swift:37/130 path=ParameterWriter tests=SendTests (4), EngineCoreTests (3), StemRenderTests, DelayCompensationTests, MixModulationTests. Remaining: reset action and master fader audio change untested.
- ST-022 `PARTIAL` — entry=StudioView.swift:1565 Export WAV, :1649 Stems, ArrangeView.swift:1700 Bake path=DocumentController.exportWAV :1064, bakeEffects :2661 -> RegionBake.render tests=ExportTests (3), RegionBakeTests (2), RegionBakingTests (2), harness reference.py:286 mix=sum stems. Remaining: no reopen-baked sample equality; no freeze action.
- ST-023 `PINNED_CORE` — entry=StudioView.swift:582/588 undo/redo, :1480 open path=ProjectStore.undo/redo, DocumentController.open :586/saveNow :761 tests=ProjectStoreTests testEveryCommandIsOneUndoStepWithItsTitle, ProjectLibraryTests (2), ProjectCodecTests. Remaining: DocumentController only via harness.
- ST-028 `PINNED` — entry=App/Views/MappingPresetView.swift:79/87/101/105 path=MappingPreset.preview -> Preview.apply -> store.perform tests=MappingPresetTests (5, 12 presets).
- ST-031 `PARTIAL` — entry=BodySourceMenu.swift:87 Shake to Play Kick path=PhoneMotionSource.selectShakeTrack :93, ShakeTrigger.take tests=ShakeTriggerTests (3, detector only); no freeze option.
- ST-032 `PARTIAL` — entry=MappingPresetView.swift:46/55, SpatialObjectView.swift:35 tests=PointingCalibrationTests (3), BodyChannelTests S03; multi-source fusion NOT_FOUND (sources exclusive).
- ST-033 `PARTIAL` — entry=BodySourceMenu.swift:46 path=HeartRateStrap.swift tests=HeartRateMeasurementTests, HRVCoherenceTests, BreathEstimatorTests, StrapBeatHistoryTests, BodySourceLogTests; no end-to-end CoreBluetooth test.
- ST-036 `PARTIAL` — entry=Native/Watch/EchoelWatchApp.swift:29/32, App/Connections/WatchRemoteMenu.swift path=WatchTransportRemote.command -> WatchTransportController.receive tests=WatchTransportAcceptance (watch-pair.sh), WatchStatusDelivery/check.sh (+lost, #590); hand tracking NOT_FOUND.
- ST-039 `PARTIAL` — entry=MixerView.swift:96 -> SpatialObjectView :53/54/57 tests=SpatialObjectTests (3); no VBAP, no trajectory editor.
- ST-043 `PARTIAL` — entry=StudioView.swift:1681, IAMFExportView.swift:71 path=exportImmersive :1397 tests=ADMExportTests (3), IAMFExportTests (2), ADMBWFTests, iamf-reference.sh iamfdec decode; no ADM external renderer, no multichannel monitor.
- ST-044 `PARTIAL` — entry=FieldWindow.swift:159 Beat Haptics tests=FieldHapticsTests (4, fake output); breath/audio haptics NOT_FOUND.
- ST-045 `PARTIAL` — entry=VideoWindow StudioView.swift:232 path=VideoMonitor.step (heardPosition) tests=VideoPlanTests (2), FieldTests; no measured A/V sync.
- ST-046 `PARTIAL` — entry=VideoExportView.swift:61/81, StreamingView.swift:48 tests=StreamLifecycleTests (2), StreamingTests, harness ffprobe decode of field-h264/hevc.mp4; no RTMP server receive test.
- ST-047 `PARTIAL` — entry=EchoelStudio/App/Agent/FilmDirectorView.swift:215 path=FilmHapExport.render (App/Agent/FilmHapExport.swift:48) tests=acceptance runner only (Support/MediaAcceptance/FilmDirectorAcceptance.swift:81, verify-stage-hap.py); NDI/Dante/AES67/VTX not found.
- ST-048 `PARTIAL` — entry=App/Agent/AgentView.swift:21 PhraseContinuationView; ClipCompositionView.swift:70 path=PhraseContinuation.preview -> CreativeSongTool.Preview.apply -> store.perform tests=PhraseContinuationTests (3), ClipCompositionTests testContinuationLearnsFromAddressedClipAndAddsOneUndoableClipToItsTrack. Remaining: PhraseContinuationView preview is text only, no audition test.
- ST-049 `PINNED` — entry=App/Agent/SongToolsView.swift (Preview :21 Apply :40 Undo :52) path=CreativeSongTool.preview -> Preview.apply -> store.perform tests=CreativeSongToolTests (5); NOTE 15 tools in CreativeSongTool, matrix says 16.
- ST-050 `PINNED_CORE` — entry=App/Agent/EchoelAILanguageView.swift:30/49/61 (iOS 26, model available) path=EchoelAIRequest.prepare -> Preview.apply tests=EchoelAIProposalTests (10), EchoelAIWireTests. Remaining: fixed JSON, no real model run in CI.
- ST-051 `PINNED` — tests=EchoelAIProposalTests testDependentSongPlanPreviewsEveryStepAndUndoesAsOneEdit (+3), EchoelAIWireTests testPlanBoundsPreserveOrderingAndRejectMalformedOrUnsupportedSteps.
- ST-052 `PARTIAL` — path=EchoelAIWire.prompt (Core EchoelAIWire.swift:102) tests=EchoelAIWireTests testSongAndRequestCannotBreakDataDelimiters, AgentToolsTests testSongNamesStayInsideSingleLineJSONStringValues. Remaining: escaping proven, not model behaviour; AgentTools.describe/songDataBlock unused in App.
- ST-054 `NOT_FOUND` — no route selection, only on-device SystemLanguageModel.
- ST-055 `PINNED` — entry=App/Views/IdeaView.swift:87, ClipCompositionView.swift:66 tests=InterferencePulseTests (4), ClipCompositionTests testInterferenceAccentsUseMeterAndSeedAndChangeOnlySelectedVelocities; "simulated" wording untested.
- ST-056 `PARTIAL` — developer tool Core/Evaluation/compare.py replay; not in CI.
- ST-057 `PARTIAL` — entry=App/Jam/JamView.swift:70/73/164 tests=Engine JamTests (simulated link, 4); no real transport or device test.
- ST-058 `PARTIAL` — entry=JamView.swift:221 path=JamSession.share (:310) -> JamCueEndpoint.delivery (Engine JamMessage.swift:94) tests=JamTests testOnlyAdmittedPlayersCanRelayACueAndGuestsOnlyDisplayTheHostsWord (7 sender/role cases); App glue untested (no App test target), no real two-device transport test.
- ST-059 `NOT_FOUND` — nearby only (JamLink.swift:28).
- ST-062 `PARTIAL` — entry=docs/one-clock.html button#sound :118; no tests; page cannot display time deviation.

## Independent trace contract and constraints

1. Identify the **exact** checkout, PR head, code owner and compiler/CI run. `main` is never inferred from a green draft job.
2. Reproduce the musician action via the ordinary UI. Every edit goes through `ProjectStore.perform`, the canonical song format, command catalog and undo chain; do not bypass by editing JSON or a private song model.
3. Correlate the musical timebase with audio sample time, MIDI timestamps, film frame PTS, ADM/OSC/DMX output and haptics *when involved*. Missing clocks are an explicit blocker.
4. Check the actual output with a separate decoder/receiver: PCM sample counts, MIDI events/CC/MPE, HAP/HEVC alpha pixels, AAF/REAPER interchange, packet captures and physical devices. Do not equate unit tests or unsigned builds with hardware acceptance.
5. Keep real-time render free of allocations, locks, ObjC, network and file I/O. Preserve stable song schema and names; use migration, never silent golden-test changes. Follow Swift 6 concurrency and explicit opt-in network/sensor rules.
6. Privacy: private `echoelmusic-intern` contains founder decisions and research; this public matrix contains **only public technical facts and opaque references**. Do not copy private documents or expose credentials.
7. Status progression is auditable: intent → source-in-PR → CI → independent decoder/host → device → TestFlight availability → released. For each promotion record exact SHA, command, output and date.
8. Related audio-tool inspirations (Redux/Nerve/TAL Drum and others) are workflow research only unless original source/rights/implementation and a named PR are demonstrated; no proprietary DSP, samples or presets may be copied.

See the [full Claude Code handover](FEATURE_MATRIX_HANDOVER.md) for branch selection, verification commands, acceptance cases and the unresolved integration tasks.
