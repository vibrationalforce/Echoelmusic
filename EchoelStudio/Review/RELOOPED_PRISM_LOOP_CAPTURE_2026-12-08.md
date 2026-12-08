# Relooped PRISM → Echoelmusic: Loop-Capture-Wissens- und Abnahmeakte

**Datum:** 2026-12-08 · **Typ:** Forschungs-/Review-Artefakt, **keine freigegebene Produktfunktion**  
**Repository:** `vibrationalforce/Echoelmusic`  
**Review-Basis:** Draft [#569](https://github.com/vibrationalforce/Echoelmusic/pull/569), `codex/studio-release-validation-dec08` @ `8d95307b6557866163b743b35bbb79a1cdb7fd73`  
**Nicht gepushter lokaler Code-Patch:** `codex/retrospective-loop` @ `d11842039287428925d6e404ed9e43f64b7f56db`; `Echoelmusic-Loop-Capture.patch`, SHA-256 `0b67654aae1e2d80b9c565042cf400fa6c744c55fbf6fb038a63247a66173e9d` (im in der Chat-Unterhaltung bereitgestellten ZIP, **nicht** Teil dieses PRs).

> **Status-Grenze:** Dieses Dokument wird zur fachlichen und technischen Überprüfung im öffentlichen Repo abgelegt. Das Vorhandensein eines lokalen Patches, bestandener Linux-Tests oder der PRISM-Referenz belegt **keinen** iOS-Gerätebuild, keinen Merge und keine TestFlight-Auslieferung. Der Review-Zweig enthält bewusst **nur diese Dokumentation**; er verändert weder den Audiopfad noch den Release-Workflow.

## 1. Produktidee aus nachvollziehbarer Quelle

Offizielle Quelle: [Relooped PRISM – Multi-FX Looper](https://relooped.de/products/prism-multi-fx-looper), gelesen am 2026-12-08.

PRISM bewirbt einen rückwirkenden, tempogebundenen Audio-Looper für bis zu vier Takte: Längen von 1/16 bis 4 Takten, Verschieben der Auswahl, Reverse, Pitch ±12 Halbtöne bei erhaltener Länge, Volume-Shape und WAV-Übergabe. Dazu kommen sechs Effekte (Grain, Echo, Space, Vinyl, Reverse, Drive), drei temposynchrone LFOs, umsortierbare Effektkette und Chain/Parallel/Spiral-Routing, Half-Time sowie durchsuchbare Presets. Der Hersteller listet AU/VST3/Standalone auf macOS und VST3/Standalone auf Windows; **kein iOS-AUv3**. Keine Übernahme von PRISM-Binärdateien, Quellcode, geschützten Presets, Namen/Grafik oder Sample-Packs. Die Musikidee und der Bedienfall werden unabhängig mit vorhandenen Echoelmusic-Grundbausteinen umgesetzt. Rechte für eingekaufte Samples/Packs gesondert beurteilen.

**Musikerergebnis:** „Ich habe etwas gespielt, ohne Aufnahme zu starten. Hol mir die letzten zwei Takte dieser Spur.“ Nach Vorhören/Reverse/Transposition/optional aufgezeichneter Phone-Tilt-Pan-Kurve legt **Keep as Audio Track** die Phrase taktgenau unter der Quellspur ab. Die unveränderte Quellspur bleibt bestehen; Undo nimmt alle erzeugten Songänderungen zusammen zurück. EchoelAI initiiert lediglich eine **lokale Vorschau**, kein stilles, selbsttätiges Editieren.

## 2. Trennscharfe Feature-Matrix: Beleg ≠ Auslieferung

| Position | Quelle / vorhandener Baustein | Geplanter oder im lokalen Patch erarbeiteter Echoelmusic-Pfad | Stand im Review |
|---|---|---|---|
| Rückwirkend gespielte Stereo-Spur erfassen | PRISM rückwirkender 4-Takt-Loop; Studio Engine-Snapshots | `RetrospectiveTrackHistory` nach Inserts, vor Sends/Fader/Pan; Quellenwahl und Ring-Historie | **Nur lokaler Patch**, Linux-/Audioprüfung, Geräteabnahme offen |
| 1–4 Takte & 1/16-Auswahl, WAV | PRISM Clip-Gestaltung; Echoel `TempoMap`/`MeterMap`, Media, Arrangement | `LoopSlice`, `LoopAudition`, `CapturedLoopPlacement`; gleiche Song-Zeitbasis | **Nur lokaler Patch** |
| Reverse, ±12 semitones, Hüllkurve | PRISM Looper; vorhandene DSP-Schicht | `EchoelDSP.LoopShaper`, Framelänge konstant; WAV-Sharing | **Nur lokaler Patch**; Transientenqualität auf Geräten offen |
| Pan-Record durch iPhone-Bewegung | Echoelmusic Motion/Modulation | Vorhör-Pan mit ±0,25, als bestehende `mixer.pan`-Automation; neutral in Flachlage | **Nur lokaler Patch**; echte Bewegung, Berechtigung und Artefakte offen |
| EchoelAI-Abruf | Studio-Agent und Befehlstür | „Hol mir die letzten zwei Takte dieser Spur“ öffnet `Catch a Loop`-Preview; Commit ausschließlich durch bestätigte UI-Aktion | **Nur lokaler Patch**; Sprachmodell-/Geräteprüfung offen |
| Grain, Echo, Space, Vinyl, Reverse, Drive | PRISM-Effektpalette; eigene DSP/Insert-Effekte im Studio | Funktions-/Parameteraudit je Effekt, bevorzugt vorhandene Eigenmodule statt neuer Doppelimplementierungen | **Recherche / nicht als PRISM-Äquivalent implementiert** |
| Drei LFOs, 5 Formen, Chain/Parallel/Spiral | PRISM Modulation und Routing; `ModulationRoute`/Inserts | Prüfen, ob bestehende Routen/Effektgraph diese Ketten tatsächlich hörbar abdecken; Feedback nur begrenzt und RT-sicher | **Offen / nicht verifiziert** |
| Half-Time & Global Pitch | PRISM Transform | Existing warp/transport/pitch mit eigener Qualitätssicherung vergleichen, kein pauschales „fertig“ | **Offen / nicht verifiziert** |
| Preset-Browser, 80/200 Presets | PRISM Produktausstattung | Benutzer-Presets/Kategorien/Undo aus Echoel-Songmodell; keine Fremdpresets kopieren | **Produktabgleich offen**, keine Übernahme fremder Inhalte |
| AUv3 / Host- und Plugin-Rolle | PRISM Desktop AU/VST3; EchoelStudio AUv3 | Looper als eigener DSP/Host-/optional AUv3-Effekt nur mit echtem Hosttest; PRISM selbst nicht auf iOS einbinden | **Nicht umgesetzt** |

Die **Feature-Matrix dieses Dokuments** ist eine auditierbare Ergänzung, **kein** `LIVE`-Status in `docs/dev/FEATURE_MATRIX.md` oder Release-/Store-Claims. Beim Merge eines nachgewiesenen Produkt-Patches wird der kanonische Status an der tatsächlichen Code-/Buildstelle aktualisiert.

## 3. Technischer Pfad des lokalen Patches

`Keyboard/MIDI oder Audio-Input` → `EngineCore` → Spur-Inserts → **pre-fader stereo retrospective history** → vom Kontrollthread kopierte vollständige Takte → `LoopSlice` und `LoopShaper` → `PreviewPlayer` auf Taktgrenze → optionale Motion-Pan-Vorschau → `ProjectStore.perform` / Media-Datei / neue Audiospur / Pan-Lane → Speichern → erneutes Öffnen → Offline-/Geräteexport.

Relevante Patch-Dateien (nicht auf dem Repo-Zweig vorhanden):

- `EchoelStudio/Engine/Sources/EchoelEngine/RetrospectiveTrackHistory.swift`, `EngineCore.swift`, `EngineSnapshot.swift` – lockfreie, seitenweise begrenzte Historie; Quelle, Zeitversatz, Unterbrechung.
- `EchoelStudio/Engine/Sources/EchoelEngine/LoopSlice.swift`, `LoopAudition.swift`, `PreviewPlayer.swift` – Takt-/Sampleauswahl und quantisiertes Vorhören.
- `EchoelStudio/DSP/Sources/EchoelDSP/LoopShaper.swift` – eigenständige Offline-Transformation.
- `EchoelStudio/Core/Sources/EchoelCore/LoopCaptureRequest.swift`, `CapturedLoopPlacement.swift` – deterministischer Text-Befehl und gemeinsame Song-Dokumentänderung.
- `EchoelStudio/App/Views/LoopCaptureView.swift`, `App/Engine/AudioEngine.swift`, `App/Agent/EchoelAILanguageView.swift`, `App/Documents/DocumentController.swift` – Bedienpfad, Phone Motion, Preview, Undo und Dateiablage.

**RT-Kontrakt:** Memory vor dem Rendern reservieren, Rendercallback niemals warten lassen, keine Datei-I/O/Heap-Allokation/Locks/ObjC/dispatch; kontrollierter Verzicht bei konkurrierendem Leser, vollem Verlauf oder Quellwechsel. Patch beschreibt max. 32 MiB PCM pro Engine, ca. 32 Sekunden Verlauf und Reset bei Transport-Sprüngen/Unterbrechungen. **Vor Merge per RT-1/RT-2 belegen**, nicht aus Kommentaren ableiten. `ProjectStore.perform` ist die einzige Song-Schreibstelle; Formatfelder, Golden-Files, Benennung und Undo-Atomizität müssen erhalten bleiben.

## 4. Bereits vorliegende lokale Prüfnachweise – Quelle und Reichweite

Der lokale ZIP-Nachweis enthält `LIESMICH.md`, `Echoelmusic-Loop-Capture.patch`, `Nachweis/pruefe_audio.py`, `Audio-Messwerte.json`, `Callbackzeiten.txt`, `Gleichzeitiger-Zugriff.txt`, `SHA256.json` sowie selbst erzeugte WAVs und `Keys.echoel`. Dateien sind **nicht** in diesem Dokumentations-PR enthalten. Sie müssen für eine vollständige Code-Review separat bereitgestellt und gegen die oben genannten Hashes geprüft werden.

| Prüfung | Beobachtung / Grenze |
|---|---|
| Unabhängig in dieser Wissensübergabe erneut ausgeführt | `python3 Nachweis/pruefe_audio.py` → PASS. 25.600 Stereo-Frames des gespeicherten Loops exakt rückwärts zu `Original.wav`: **51.200 Kanalwerte** identisch. 25.600 anfängliche Stereo-Frames im 150-BPM-Mix sind still. Links-Rechts-Balance von +3,5 auf −3,5 dB. |
| Lokaler End-to-end-Prüfstand (voriger Arbeitsstand) | Live-MIDI-Noten 57/69 ohne MIDI-Clip → Capture, Reverse, Preview, Keep, Undo/Redo, Reopen, 24-bit-WAV; **kein** reales Audio-Interface oder menschlicher Neigungslauf. |
| Song-Zeit/Isolation | Bei 137 BPM Vorhörstart am berechneten Sample innerhalb 257 Frames; zwei überwachte Quellen bleiben getrennt; mit 85 Frames Plugin-Latenz 96.000 Werte je Kanal gegen Referenz. Noch unabhängig zu replizieren. |
| Concurrent-Reader-Test | 300 Überschneidungen: 107 kohärente Ausschnitte, 193 kontrollierte Ablehnungen (laut lokalem Nachweis). Keine allgemeine Race-Freigabe. |
| Core-/DSP-Regressionslauf | Lokal gemeldet: Linux-Core 2.003 Fälle (1 Metal-Skip, 0 Fehler), DSP 871/871; CI-Läufe am exakten Produkt-HEAD weiterhin erforderlich. |
| Callbackzeiten | Geteilter Linux-x86-Host, 48 kHz/256 Frames, jeweils 1.600 Calls: p50 **101 µs aus / 105 µs an**, p99 4.455 / 4.377 µs, über 5,33-ms-Budget **9 / 7**. Kein Beweis für störungsfreie Echtzeit, weil beide Läufe Überziehungen hatten. |
| Apple-Gerätebuild & Release | **Nicht ausgeführt.** Kein iPhone/iPad-Core-Motion-Test, kein signierter Build, kein TestFlight-Upload, kein Commit des Patches auf GitHub. |

**Reproduktion:** Auf einem *separaten* sauberen Arbeitszweig ab `8d95307...` den ZIP-Patch mit `git am Echoelmusic-Loop-Capture.patch` anwenden; vorab SHA-256 prüfen; Core/DSP/Engine-Tests und den Engine-Integrationstest durchführen, anschließend Songpaket erneut öffnen und das WAV **separat dekodieren**. Nicht auf `main`, #569 oder Release-Zweige schreiben. Keine Testergebnisse ohne tatsächlich ausgeführten Lauf als `PASS` markieren.

## 5. Vor einem Review-/Merge-Urteil zwingende Gates

- [ ] **Source diff:** Änderung auf exaktem neuen Head lesbar; Quell- und Pan-Lanes nur an die kanonische Befehlstür gekoppelt, keine heimlichen Edits durch EchoelAI; alte Projekte/Plugin-State unverändert.
- [ ] **Realtime:** RT-1 Call-Graph + Messung für p50/p95/p99/max, Fehlerraten und Allokationen bei 44,1/48/96 kHz × 64/128/256/1024/4096 Frames (Stereo und tatsächlich vorhandene Mehrkanalrouten); alte iPhones/iPads und reale AUv3-Hosts; Audio-Route-Rebuild und CPU-/Speicherdruck.
- [ ] **Timing/Transporte:** Tempo- und Meterwechsel/Rampen, externe MIDI Clock/Jam, Sample-Genauigkeit bei loop wrap, Aufnahme während laufendem Song, Punch-in, Stop/Seek/Unterbrechung; kein alter Audioinhalt nach Source-Switch, Ablehnung wenn fremde Clock nicht zur Songkarte passt.
- [ ] **Medien/Undo:** Export WAV dekodieren und mit Referenz vergleichen; Persistenz mit neuer `.echoel`-Öffnung; Undo/Redo einschließlich Mediendatei-Lebenszyklus; keine verlassenen Dateien, sicheren Pfad/Dateiname, keine stillen Formatänderungen.
- [ ] **Motion/UX:** echtes iPhone flach = Mittelstellung; ±25 % begrenzt, fehlende Berechtigung/Signalverlust = sicher neutral; Dynamic Type, VoiceOver und iPad/iPhone-Touchbedienung; unabhängige hörbare Geräteprüfung.
- [ ] **Plugin/Routing:** eigene Audioeingänge und AUv3-Instrumente/Effekte vor Capture, Spurtrennung und Monitor-Sicherheit (kein Mikrofon-Echo über Lautsprecher, AirPlay/Bluetooth); geroutete Hardwareausgänge vs. Stereo-Capture ausdrücklich klären.
- [ ] **Matrix/Release:** Nur nach Produktbeleg `docs/dev/FEATURE_STATUS.md`, Matrix, App-Claims und Build-Marker angleichen; Draft-Review ≠ Merge/TestFlight. Keine geschützten Workflows, Signierung oder Cloudflare-Settings im Wissens-PR ändern.

## 6. Konkrete Review-Fragen

1. Ist die **pre-fader / post-insert**-Position musikalisch richtig, oder braucht ein Musiker zusätzlich wählbar post-fader/Return/Master? Das ist eine Produktentscheidung, keine beiläufige DSP-Änderung.
2. Bleibt die retrospektive Speicherobergrenze auf kleinen Geräten unter Mehrspur- und AUv3-Last vertretbar? Wodurch wird ein geräteweites Limit erzwungen?
3. Werden alle Sample-/Tempo-/MIDI-Zeitbasen an derselben `TempoMap` gebunden oder fehlt ein `Correlated Timebase`-Vertrag?
4. Ist die Übersetzung des Motion-Pan-Signalwerts in persistierte Automation samt Undo, Neutralstellung und Signalverlust deterministisch?
5. Welche existierenden Echoelmusic-FX/Modulationsrouten decken die übrigen **PRISM-Ideen** wirklich ab und welche wären redundant? Erst messen, dann neue DSP-Units bauen.
6. Lässt sich die Funktion unabhängig ohne Online-Verbindung oder proprietäre Relooped-Binärdateien nutzen? **Erwartung: ja**, vor Ort prüfen.

**Handoff-Regel:** Reviewer berichten pro Position **Quelle → aktueller Codepfad → reproduzierte Musikeraktion → unabhängiges Ergebnis → offenes Gerät/Host-Gate**. Status nur aufgrund grüner CI/Quelltextkommentare nicht als ausgeliefert ausgeben. Kein Merge oder Upload ohne separate Freigabe.
