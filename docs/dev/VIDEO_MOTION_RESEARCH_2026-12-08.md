# Video evidence → EchoelStudio implementation, 2026-12-08

**Repository baseline:** `main@071d3f86a43a72d84e810a422e8ec6e172f9e18b`
**Scope:** Only `vibrationalforce/Echoelmusic`, separate `codex/video-motion-exchange-dec08` Draft PR. Never merge, alter RELEASE, upload TestFlight or change protected workflows as part of this task.
**Evidence:** Metadata, public descriptions and subtitles from vidIQ; timestamped scene walkthroughs for Shorts AAtagrbBOto, 21LvkiDcMi0, sRAV-KCNso8 and long videos H9ggaQVg_no, LPnyYYv3GYU. Claims made by creators are not independently validated unless linked to original project documentation.
**Product rule:** The musician is the director. Proposals can be previewed, accepted and undone. A model's answer is data, never an executable command or evidence of successful playback/rendering.

## Implemented in this Draft (not yet a device-validated release)

1. `EchoelCore.MotionExportPlan`: versioned, deterministic JSON motion manifest. Frames derive exclusively from `TempoMap`, `VideoPlan`, `VideoExportPlan`, and the existing song `SubtitleCue` entries. No second clock or project format change.
2. `EchoelAI.add_video_caption`: on-device FoundationModels tool, with range and text validation, translated into `Command.placeSubtitles`. Goes through the existing `ProjectStore.perform` and turn's single Undo.
3. `Export Video → Share Motion Plan (JSON)`: deliberately opt-in file share. Excludes media paths and body recordings. This JSON is **not a video render**; source files require the musician's separate choice.
4. Core tests cover tempo-map alignment, selected ranges, caption validation, deterministic bytes, nonmutation, source IDs rather than local paths.

Do not claim these features shipped to users until the Draft's Linux + Apple CI and on-device acceptance pass.

## Review-Einstieg für Claude Code / unabhängige Prüfer

**Geltung:** Dieser Text ist ein Prüfregister, **kein** Nachweis für Release-Reife. Zuerst den tatsächlich ausgecheckten Branch und HEAD notieren: `git rev-parse --abbrev-ref HEAD && git rev-parse HEAD`. Für diesen Vorgang: [Draft #577](https://github.com/vibrationalforce/Echoelmusic/pull/577) auf `codex/video-motion-exchange-dec08`, Basis `main@071d3f86`. Nicht ungefragt auf `main` wechseln, nichts mergen, keine Signierung und kein TestFlight.

### Befundkarte: Musikeraktion → Prüfobjekt → unabhängige Beobachtung

| ID | Aktion im regulären Produkt | Kanonischer Pfad | Extern überprüfbarer Erfolg | Stand |
|---|---|---|---|---|
| MOT-01 | „Caption ab Takt 2 für einen Takt“ mit EchoelAI | `AgentSession.VideoCaptionTool → AgentTools.placeVideoCaption → Command.placeSubtitles → ProjectStore.perform` | `ProjectStore`-Undo stellt exaktes Vorher wieder her; gespeichertes Projekt enthält Cue nur nach Übernahme | Draft implementiert; Gerät/Undo/Reopen nicht abgenommen |
| MOT-02 | Videoexport-Sheet „Share Motion Plan (JSON)“ | `VideoExportView → MotionExportPlan.make → TempoMap/VideoPlan/Subtitles → JSONEncoder` | JSON per unabhängigem Decoder erneut lesen; identische Songdaten = byteidentisches JSON; keine Dateipfade oder Körperdaten | Core-Test implementiert; Geräte-Share nicht abgenommen |
| MOT-03 | Motion-Plan mit Tempoänderung oder Taktfenster | `TempoMap → VideoExportPlan.program → MotionExportPlan` | Start-/Endframe gegen Takt- und Videoframe-Position prüfen, Halb-Offenheit der Intervalle [start,end) kontrollieren | Core-Test implementiert |
| MOT-04 | JSON im Offline-Viewer öffnen | `tools/motion-preview/index.html` | Browser zeigt die Caption auf dem richtigen Frame; keine Netzwerkrequests, keine Skriptausführung aus JSON | Nur Platzhaltervorschau, kein Video-Decoding |
| MOT-05 | Ein Film mit Musik/Bio/Field exportieren | `VideoExport.write`, Field-Kompositor, später optionaler externer Adapter | MP4 tatsächlich dekodieren, Audio-Samples und Bildframes vergleichen, Blitzgrenze prüfen, geräteübergreifende Latenz messen | **Offen**: externer Renderer und Zielgerätetest |
| SEC-01 | Fremde GGUF-Modelle/Agent-Skills prüfen | Modellquelle/Hash, Chat-Template, angehängte Bytes, Tool-Rechte | Saubere, manipulierte **harmlose** Fixtures mit zweitem Scanner gegenprüfen; verdächtige Dateien niemals ausführen | **Offen**: Audit/Fixtures; kein Beleg für kompromittierte Echoelmusic-Modelle |

**Keine falschen Claims:** `MOT-01..04` sind unterschiedliche Stufen, `MOT-05` wurde nicht ausgeliefert. „Das Tool meldet Done“ ist keine Abnahme. Ein gespeicherter/reimportierter Song oder dekodiertes MP4 zählt, eine Chat-Antwort nicht.

### Reproduzierbarer CI-Fund und Korrektur

- Alter Head `20bd23c6db828f5f70dcc33919df1308343a2ba5`: [Linux-CI 48134980623](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48134980623), **failure**; `Test Core (Linux)`: 1 Fehler von 1.809 Tests (1 Skip). `MotionExportPlanTests.testShotReferencesMediaIDsButNotPrivatePaths` baute die Testdatei mit `path: "Private/Secret.mov"`, obwohl `Command.addMedia` nur Pfade innerhalb `Media/` akzeptiert. Vier andere Motion-Tests bestanden. DSP/Engine und der separate Secret-Scan bestanden in diesem Lauf.
- Korrektur in `0591b4a114ab1c2e494ca69befc7807789a82e37`: Fixture auf `Media/Secret.mov` umgestellt, Datenschutz-Assertion entsprechend angepasst. **Noch kein Test- oder CI-Erfolg für diese Korrektur behaupten**, solange kein neuer erfolgreicher Run für einen Head mit diesem Commit vorliegt.
- Abnahmebefehle: `swift test --package-path EchoelStudio/Core --filter MotionExportPlanTests`, dann gesamtes Core/DSP/Engine-Paket und Xcode-Unsiged-Build über die bestehenden Jobs; `ProjectCodec`-Goldendateien nicht verändern.
- Unabhängige Prüfung: den erfolgreichen Run, Commit-SHA und die tatsächliche Assertions-Ausgabe zitieren. Tests zum Laden/Speichern/Undo im App-Pfad sowie simulierte Export-Frames als getrennte Gates erfassen.

### Vorgehensweise für externe Reviewer

1. **Quellenbeweis**: Pro Video identifizieren, was Transkript/Szene direkt belegt, was nur Creator-Claim ist und was Primärdokumentation bestätigt. Keine Sponsorenversprechen („unlimited“, „free“) als Fakt übernehmen.
2. **Designprüfung**: Vorhandene Produktpfade (eine Song-Zeitbasis, eine Dokumenttür, Preview/Undo, RT-Sperren) beweisen, bevor zusätzliche APIs vorgeschlagen werden.
3. **Sicherheit/Lizenzen**: Remotion-Lizenz separat von HyperFrames/Blender; jeden Modell-Weight-Vertrag zusätzlich zum Programmcode untersuchen. Ohne Prüfung keine externen Install-Skripte, Modellwechsel oder Secret-Routing.
4. **Gegenprobe**: Gleiche Musikeraktion von der Oberfläche durch Dokument/Clock bis zu tatsächlichem Asset verfolgen. Bei fehlendem Gerät Messlücke benennen, keine fiktiven Abnahmen.
5. **Statusübertragung**: Die historische `docs/dev/FEATURE_MATRIX.md` nicht als aktuelle Shipping-Quelle behandeln; Code, `docs/dev/FEATURE_STATUS.md`, `ContentPipeline/CLAIMS.md` und echte Build-/Gerätebelege gegeneinander prüfen.

## Video evidence and decision register

| Video | Observed idea | EchoelStudio decision | Verification / gate |
|---|---|---|---|
| [AAtagrbBOto](https://youtu.be/AAtagrbBOto), 2026-07-24 | Claude Code authors editable animations using Remotion skills; scene walkthrough 00:15–00:48 | **Adopt** agent-authored text/motion plans; Remotion as optional desktop renderer, NOT required by iPhone | Remotion docs, license eligibility, actual MP4 diff and frame decoding |
| [H9ggaQVg_no](https://youtu.be/H9ggaQVg_no), 2026-12-04 | Blender / Three.js scenes persist across shots; 01:27–02:05 spectrogram-driven geometry | **Adopt** reusable scene graph concept and audio-reactive cues; Blender bridge as an external export boundary | 3D asset re-open, mesh continuity, frame hashes; performance measured on target machine |
| [LPnyYYv3GYU](https://youtu.be/LPnyYYv3GYU), 2026-11-24 | Imagination Studio: Story, Camera, Sound, Editor, Director, local jobs and memory scheduler | **Adopt** explicit role boundaries and queue/memory budgets; DO NOT bundle unlicensed weights | Read source license AND each model's weights/territorial terms; local resource limits; job cancellation |
| [SbnDxl5erLA](https://youtu.be/SbnDxl5erLA), 2026-12-01 | Malicious GGUF model chat templates and executable tails (Malspark, Nov 2026) | **High-risk security gate:** verify provenance and hashes, static-scan chat templates and GGUF tails, sandbox external agents; no shell tool on model output | Download counts are not infections; test with harmless fixtures, and independent scanner; never run suspect models |
| [21LvkiDcMi0](https://youtube.com/shorts/21LvkiDcMi0), 2026-09-04 | 9Router provider failover sold as “unlimited free” | **Reject** unverified unlimited-cost promise; optional provider interface only, encrypted secrets, explicit opt-in, per-provider budget | Confirm API TOS, privacy, rate limits and data destinations; never expose tokens |
| [NNnL6pmS3us](https://youtu.be/NNnL6pmS3us), 2026-12-04 | FreeClaudeCode third-party inference router and automatic fallbacks | **Study** adapter separation only; no install scripts, hidden credentials or automatic model switches | Repro clean-room source audit; provider ownership, quotas, billed usage |
| [sRAV-KCNso8](https://youtube.com/shorts/sRAV-KCNso8), 2026-12-06 | Method-oriented prompting, ambitious goals, independent tool verification | **Adopt** precise method + test gates + external observation. Reject “insist impossible is possible” as a quality criterion | Build/test/actual device or exported bytes, not agent self-rating |
| [1lAbPRg8o2s](https://youtube.com/shorts/1lAbPRg8o2s), 2026-10-30 | “Alien Space of Science”: coherent but unusual combinations of research methods | **Adopt** opt-in generative composition/technique suggestions with provenance and user choice, not scientific truth claims | Reproduce source experiments; hold-out musical/auditory user acceptance |
| [LgwJ8mHJ_aE](https://youtu.be/LgwJ8mHJ_aE), 2026-12-02 | 16 projects: haptic trackpad, phone 3D, AirPods motion, LiDAR, monocular mocap | **Select** mobile motion controller and licensed mocap/3D interchange; no hardware overstress | Sensor permissions, ownership, platform APIs, latency/calibration, thermal/battery |
| [Bdr8B0e3Zak](https://youtu.be/Bdr8B0e3Zak), 2026-11-26 | 44 rolling bass line patterns: note displacement, octave/fifth, varied note lengths, envelopes | **Adopt** non-destructive bass motif proposals using existing MIDI/notes/scale/undo; do not copy creator MIDI files | Render/decode generated MIDI; verify note order, beat, scale, groove, audition |
| [6kadyV1GkcE](https://youtu.be/6kadyV1GkcE), 2026-11-25 | 24/7 Hermes agent with external VPS, channels and unrestricted model | **Reject** unattended root/secret access; use scoped, local permission grants and bounded jobs | Threat-model source content, prompt injection, server patch and tool permissions |
| [taIp_e-Pj6I](https://youtu.be/taIp_e-Pj6I), 2026-12-06 | AI jobs/markets predictions in interview | **No technical inference** from forecasts; extract testable workflows only | Primary research, forecasts vs measured results |
| [-sZbJD0RcxM](https://youtu.be/-sZbJD0RcxM), 2026-12-08 | AI-2027 and recursive improvements, speculation | **No direct feature import**; supports bounded evaluation and resource accounting | Primary METR/AI Futures documents; label predictions |
| [mdoZeGGpucA](https://youtu.be/mdoZeGGpucA), 2026-12-01 | Central Cee brand/record-rights case study | **Product UX lesson:** preserve masters and musician ownership; export usable assets | Verify rights with primary documentation, avoid invented income |
 
`-TrGDIxh1_U` was already researched in an earlier session; not charged or recounted here. Other video IDs in the conversation were used as metadata, not necessarily every frame watched.

## Architecture: one timeline, independent adapters

```text
EchoelStudio Project (format 5, unchanged)
  TempoMap ← canonical beat / sample time
  VideoPlan ← existing media cuts
  SubtitleCue ← existing user-edited text
         │
         ├─ existing native AVFoundation + Metal Field renderer
         │
         └─ MotionExportPlan (pure Core, 30 fps default)
                   │ read-only explicit JSON share
                   ├─ offline browser preview (no media decoding)
                   ├─ external Blender / HyperFrames adapter (future)
                   └─ external Remotion adapter (future, license gate)
```

The interchange has `schemaVersion=1`, dimensions, frame rate, total frames, song start time,
shot entries (`regionID`, `mediaID`, half-open frame bounds, source-in seconds),
title entries (plain text, half-open frame bounds, bounded fade-in/out frames).
No file paths, shell commands, code to `eval`, biometric samples, model weights, user credentials or implicit uploads.
Rendering consumers must not interpolate model text into JavaScript source.

## Evidence and licensing

- Remotion agent skills: https://www.remotion.dev/docs/agents/skills
- Remotion company / automation license: https://www.remotion.dev/docs/license/pricing
- HyperFrames Apache-2.0 HTML/JS renderer alternative: https://github.com/heygen-com/hyperframes
- Imagination Studio Apache-2.0 application and separate model license limits: https://github.com/Keys-Wasserman/Imagination-Studio-by-keys-Wasserman
- Original GGUF report and analysis: https://malspark.com/blog/malicious-gguf-models-hugging-face/
- Scientific paper code: https://github.com/alejandrohdez00/alien-space-of-science

Do not install an external project, run a shell script fetched from social media, or import generative model weights until source, licenses, checksums and granted device permissions are verified.

## Independent acceptance before marking feature complete

1. **Core Linux + Apple:** run `swift test --package-path EchoelStudio/Core`, `swift test` in DSP and Engine. Confirm golden project format untouched and test one manifest with a tempo ramp and selected-bars crop.
2. **Native build:** verify Swift 6 strict concurrency, XcodeGen, iOS simulator + device compile. Confirm EchoelAI action calls `ProjectStore.perform` once for a request; Undo restores exactly the previous song.
3. **Project reopen:** save/reopen, ensure subtitle and time survive; equal JSON for equal song state. Confirm share explicitly and no unapproved local data in the manifest.
4. **Movie validation:** when a desktop renderer adapter is added, decode actual frames; compare caption appearance/cuts with canonical timestamps; verify 9:16/16:9 sizes, audio sample sync and flash protections. Until then: **unverified**.
5. **Security:** agent response is always untrusted data; block unauthorized shell/network/file tools. Any model artifact must pass provenance and static GGUF inspection before inference. No real malware or unknown scripts in acceptance.
6. **Real devices/hosts:** measure playback jitter, render time, thermal state, handoff across iPhone/iPad/macOS, optional external renderer; block release if unsatisfied.
7. **Distribution:** no new TestFlight build, signed binary or Apple entitlement change is part of this Draft.

## Role-oriented independent reviews

- Product/Audio: confirm one musical clock, no duplicate document state.
- AV/3D: verify timing and visual reproducibility from decoded frames.
- Security/Supply chain: permissions, third-party model provenance, licenses, GGUF, prompt injection.
- Platform/Full-stack: Core Linux, Apple target behavior, external desktop adapter boundaries.
- QA/Release: run real tests, collect raw CI evidence and device diagnostics. Self-reported agent success is not a gate.

**Completion standard:** A green agent response is NOT a successful feature. Only a re-opened project, decoded audio/video frames, packet capture, or target-device execution with an accepted measurement closes a matrix entry.
