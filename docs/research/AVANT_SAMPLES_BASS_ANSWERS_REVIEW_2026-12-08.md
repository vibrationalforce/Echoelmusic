# Research intake: Avant Samples → Bass Call & Answer (review dossier)

**Datum:** 2026-12-08 · **Typ:** technische Wissensnotiz / Übergabe an Claude Code · **Status:** REVIEW ONLY, **nicht integriert oder ausgeliefert**.

**Ziel:** Aus [Avant Samples](https://avantsamples.com/links/) nur nützliche, selbstständig implementierbare Produktionsmuster übernehmen. Kein Kopieren von Hersteller-Code, Presets, Samples oder Designs. Echoelmusic bleibt die Eigentümerin des Musik-Workflows; ein Drittanbieter ist weder Build-Abhängigkeit noch Voraussetzung für die Musikeraktion.

## 1. Herkunft und Verifizierungsstufen

- **VENDOR-VERIFIED** = Aussage auf einer am 2026-12-08 abgerufenen Avant-Produktseite; beschreibt das fremde Produkt, nicht die Echoelmusic-Funktion.
- **REPO-VERIFIED** = in GitHub am angegebenen öffentlichen Commit eingesehener Swift-Code.
- **LOCAL-PATCH / REPORTED TEST** = lokal bereitgestelltes Artefakt bzw. Ergebnis eines vorangegangenen Testdurchgangs; bis zum Replay am selben Remote-Commit **kein** GitHub-CI-/TestFlight-Nachweis.
- **OPEN** = Prüfung oder Produktentscheidung fehlt. Nicht zu „fertig“ hochstufen.

| Referenz | VENDOR-VERIFIED (Produktseite, kein Codeaudit) | Übertragbares Prinzip |
| --- | --- | --- |
| [Avant: kostenlose Ableton-Racks](https://avantsamples.com/free-ableton-racks/) | Laut Anbieter Ableton-Live-11-Stock-Racks: Bass Changer, Sub Synth (9 Presets), Bass Beef (4 Makros), Tension Build (1 Makro) | Wenige verständliche musikalische Makros; **keine** Übernahme der Rack-Implementierung |
| [Dubstep Drop Suite 01](https://avantsamples.com/product/drop-suite/) | Laut Anbieter 101 Drop Kits mit MIDI, Presets und Stems, inklusive Ableton-/FL-Studio-Projekten | Komposition aus austauschbaren MIDI-Noten, eigenem Klang und hörbarem Stems-Kontext |
| [DrumSmith](https://avantsamples.com/product/drumsmith-plugin/) | Groove-Kombinationen aus MIDI, One-Shots und Loops; eigene Samples; Summe oder Einzelstems in die DAW | Eigene Drumgrooves im Songkontext vorhören und bei Bedarf als getrennte Spuren exportieren |
| [Forge Bundle](https://avantsamples.com/product/avant-forge-plugin-bundle/) | DrumSmith, RiddimSmith, GunSmith; Anbieter beschreibt **keine generative KI** in diesen Plug-ins | Pattern-/Timbre-Variation **ohne** Cloud-Abhängigkeit; keine Gleichsetzung mit EchoelAI |

**Lizenzgrenze:** „royalty-free“ in einem Shopangebot ist keine Freigabe zur Redistribution in einer Open-Source-App. Keine fremden Pack-Dateien oder Plug-ins ins Repository einchecken. Nutzerdaten nur auf ausdrücklichen Import; Herkunft/Dateilizenzen getrennt prüfen. Keine proprietären Produktnamen als Namen eigener Effekte verwenden.

## 2. Scope-Entscheidung

| ID | Entscheidung | Priorität | Stand am öffentlichen Head |
| --- | --- | --- | --- |
| AVANT-BA-01 | *Bass Call & Answer*: vier Takte eines eigenen **monophonen MIDI-Clips**, zwei Takte Motiv + zwei Takte Antwort; deterministisch „Echo“ und „Turnaround“ | P0 | **Nur lokaler Patch**, noch nicht auf GitHub-Codehead |
| AVANT-BA-02 | Original/Antwort als **vollen Songmix** inklusive anderer Spuren vorhören; Übernahme nur über `ProjectStore` mit einem Undo-Schritt | P0 | Nur lokaler Patch |
| AVANT-BA-03 | EchoelAI darf eine strukturierte **Bass Answer**-Vorschau vorschlagen, nie unbemerkt anwenden; vorhandene Antwortnoten erfordern Bestätigung | P0 | Nur lokaler Patch |
| AVANT-DR-01 | Drum-Flow-Baukasten mit eigenen/importierten Sounds und Stems, ohne Fremd-Datenbank | P1-Kandidat, **nicht beauftragt/gebaut** | OPEN: vorhandene Drum-, Sampler- und Exportpfade separat auditieren |
| AVANT-MAC-01 | Einfache Makros für Sub, Bass-Charakter und Spannungsaufbau | P1-Kandidat, **kein Kopierauftrag** | OPEN: vorhandene Modul-/Automation-Parameter erst abgleichen |

Die erste Scheibe ist bewusst **keine** Kopie von DrumSmith oder ein neuer Plug-in-Host. Ziel ist eine bereits verständliche Musikeraktion mit dem vorhandenen Instrument, dem gemeinsamen Songdokument und derselben Zeitbasis. **Für die Notentransformation ist kein KI-Modell erforderlich.** „EchoelAI“ bezeichnet nur den vorhandenen Modell-gestützten Intent-Pfad, der eine geprüfte Vorschau auslösen darf.

## 3. Eindeutiger Versionsstand und Differenz

| Gegenstand | Ref / Befund |
| --- | --- |
| Repository | `vibrationalforce/Echoelmusic` |
| Aktueller betrachteter integrierter Draft | [#569](https://github.com/vibrationalforce/Echoelmusic/pull/569), `codex/studio-release-validation-dec08` @ `8d95307b6557866163b743b35bbb79a1cdb7fd73`; Basis `codex/studio-acceptance-work` @ `4b5c2a986dfdb59df7bfeaeb88b7fccdb6aaf305` |
| `main` zum Abrufzeitpunkt | `071d3f86a43a72d84e810a422e8ec6e172f9e18b` |
| Vorliegende **lokale** Umsetzung | Patch `Echoelmusic-Bass-Answers.patch`, Mailbox-Commit `c4bfbae2203d8e630662d50b6b81f66ac4f15c6e` auf Basis des Draft-Heads; **nicht** Bestandteil von #569; 15 Pfade, 724 Einfügungen/22 Löschungen |
| Patch SHA-256 | `4523585d498386be079a8da4ae742052aac8c4918234da2f0226beb8d54faca5` |
| Hördatei (lokaler Prüfnachweis) | `Echoelmusic-Bassantwort-150-BPM.wav`, SHA-256 `342db44485540dc44a12621b9b49c0fdccfb97ae2b813a2a3caea72e6d361830`; **selbst gelesen:** PCM Stereo, 48.000 Hz, 16 bit, 921.600 Frames = 19,2 s |
| MIDI-Prüfdatei | `Echoelmusic-Turnaround-150-BPM.mid`, SHA-256 `fd05f9fb9100585fd1288429e649c0f29db26ff4c3d1e3e81bf776b28345db57` |

Die drei lokalen Artefakte wurden zuvor in der persönlichen ChatGPT-Library abgelegt; **sie befinden sich nicht im GitHub-Tree**. Dateiname und Hash ermöglichen einen späteren echten Bytevergleich, ersetzen aber keine öffentlich verfügbare Patch-Datei. Diese Notiz selbst enthält absichtlich weder Audiodateien noch fremde Samples.

**Bereits im Remote-Head nachgesehen:** `EchoelStudio/Core/Sources/EchoelCore/PhraseContinuation.swift` erzeugt eine motivbasierte Fortsetzung als **neuen Clip am Ende der Spur**, nicht die vier Takte im selektierten Clip; `ClipComposition.swift` kennt `continuation` und `chordBass`, aber **noch keine** `bassAnswer`-Aktion. `EchoelAIProposal.swift` enthält den bestehenden Song-Command-Vorschaupfad. Die neue Kandidatenimplementierung darf diese Begriffe nicht als bereits integrierten Stand ausgeben.

## 4. Erwartete Musikeraktion und Datenfluss

**Fixture:** 150 BPM, 4/4, mindestens vier volle Takte Bass-MIDI und separat hörbare Drum-/Begleitspuren. Ein Motiv mit mindestens einer gespielten Note in Takt 1–2. Bestehende Antwortnoten in Takt 3–4 als destruktiver Kontrollfall.

1. **Öffnen:** Song → Bassspur → MIDI-Clip → *Composition Tools* → *Bass call and answer*. Starttakt ist erster selektierter Notentakt, aktueller Step oder sonst Takt 1; ungültige Auswahl erzeugt eine Meldung und keine Mutation.
2. **Variieren:** `Echo` kopiert Tonhöhen, Timing, Dynamik und per-note bends in die folgenden zwei Takte. `Turnaround` dreht die Pitch-Reihenfolge bei gleichem Rhythmus um und versetzt die letzte Tonhöhe um eine Oktave (im gültigen MIDI-Bereich). Beide deterministisch auf Grundlage der Nutzernoten.
3. **Vorhören:** *Hear Original in Mix* / *Hear Answer in Mix*. Ein temporärer Projekt-Snapshot wird an der musikalisch richtigen Position über die **gesamte Arrangementsumme** offline gerendert, einschließlich Pre-Roll für lange Noten/FX. Das offene Projekt, Transport und Undo bleiben unverändert. Main-Out verlangt pausierten Transport; optionaler separater Cue verlangt mindestens vier Ausgangskanäle (3/4).
4. **Übernehmen:** Vorabkontrolle für bereits belegte Antworttakte; dann atomare `Command`-Liste via `ProjectStore.perform`/geprüfter Preview; ein Undo stellt exakt das vorherige Projekt wieder her. Kein direkter SwiftUI-Mutationstrick.
5. **Nachweis:** Speichern → Datei erneut dekodieren → MIDI-Noten inklusive Ticks und bends unabhängig prüfen → dasselbe Audio erneut rendern; Begleitspuren und erste zwei Takte dürfen sich nicht ändern. Ein Geräte-/Host-Vergleich ist separat nötig.

**Beabsichtigter Codepfad des Kandidaten:** `App/Views/ClipCompositionView.swift` / `App/Agent/EchoelAILanguageView.swift` → `Core/ClipComposition.swift` / `Core/BassAnswer.swift` / `Core/EchoelAIProposal.swift` → `Core/CreativeSongTool.swift` → `ProjectStore` / `ProjectCodec` → `App/Documents/DocumentController.swift` und `App/Engine/PluginHost.swift` → `Engine/ClipMixExcerpt.swift` / `OfflineRender` → hörbarer Mix + MIDI/WAV-Export.

## 5. Patch-Inventar zur Code-Review

**Core:** `BassAnswer.swift` (neu), `ClipComposition.swift`, `CreativeSongTool.swift`, `EchoelAIProposal.swift`, `EchoelAIWire.swift`.
**UI/Host:** `BassAnswerListenButton.swift` (neu), `ClipCompositionView.swift`, `EchoelAILanguageView.swift`, `DocumentController.swift`, `PluginHost.swift`.
**Engine:** `ClipMixExcerpt.swift` (neu).
**Tests:** `Core/Tests/EchoelCoreTests/ClipCompositionTests.swift`, `EchoelAIBassAnswerTests.swift` (neu), `MIDIFileTests.swift`, `Engine/Tests/EchoelEngineTests/ClipMixExcerptTests.swift` (neu).

Alle Pfade hier relativ zu `EchoelStudio/`. Nicht die Dateien `Sources/` der früheren App ändern. Keine neuen Modulabhängigkeiten, kein Songformatschema, keine protected Workflows, kein `RELEASE`-Marker.

## 6. Prüfbefund vs. offene Gates

| Ebene | Nachweis | Geltungsbereich / Status |
| --- | --- | --- |
| Lokaler Musikdurchgang | Vorangegangener Durchgang meldete 150-BPM-A/B-Vergleich: die ersten **153.600 Stereo-Frames** der drei Varianten seien sample-identisch, und die Drum-MIDI-Ereignisse unverändert | **REPORTED TEST**; Dateien sind erhalten, Befund muss auf frischem Clone unabhängig wiederholt werden |
| Lokale Swift-Tests | Vorangegangener Durchgang meldete neun neue Funktionstests, zwei Engine-Audiotests und Core-Suite 2.008 bestanden, ein Metal-Skip, null Fehler. Engine-Test wurde nach abgebrochenem Linux-Neubau mit zuvor kompilierten, quellenidentischen Bausteinen ausgeführt | **REPORTED TEST**; nicht als Remote-/Apple-Gate ausgeben |
| Atomizität | Reviewziel: nur Antwortnoten ersetzen, keine Wiederholung mutiert das Original, Undo stellt ursprünglichen Song wieder her | Auf genau dem Patch-Commit reproduzieren |
| Song-Zeit | Taktwechsel, Vorlauf, versetzte Clips, ungeplatzierte Session-Clips, MIDI-Eventzeitstempel und Export auf demselben Tick-/Sample-Raster | Zum Teil lokal getestet; Tempoautomation und verschachtelte Änderungen zusätzlich prüfen |
| Runtime | Snapshot nur außerhalb Echtzeitcallback; maximal 4.194.304 Stereo-Frames pro Preview; Cancel, Dateiausfall, Plug-in-Ausfall und Start/Stopp unter Last | Begrenzung im lokalen `ClipMixExcerpt`-Patch gelesen; realen Peak-Speicher und Main-/Cue-Ausgang am Gerät messen |
| iOS / AUv3 | Editor, Modellintents, Plug-in-Bestand, physischer Cue (3/4), Unterbrechung, Foreground/Background und unbekannte Audio-Route | **OPEN**: Simulator-/Device-CI, physische Abnahme |
| Release | Kein signierter TestFlight-Nachweis dieses Patches | **OPEN**. Ohne explizite separate Release-Freigabe weder `EchoelStudio/RELEASE` anfassen noch hochladen |

### Reproduzierbare Review-Sequenz (nach Bereitstellung des Patches auf einem Arbeitsbranch)

```bash
git fetch origin codex/studio-release-validation-dec08
git switch -c codex/bass-answer-implementation 8d95307b6557866163b743b35bbb79a1cdb7fd73
sha256sum Echoelmusic-Bass-Answers.patch
git apply --check Echoelmusic-Bass-Answers.patch
git am Echoelmusic-Bass-Answers.patch
swift test --package-path EchoelStudio/Core --filter EchoelAIBassAnswerTests
swift test --package-path EchoelStudio/Core --filter ClipCompositionTests
swift test --package-path EchoelStudio/Core --filter MIDIFileTests
swift test --package-path EchoelStudio/Engine --filter ClipMixExcerptTests
swift test --package-path EchoelStudio/Core
swift test --package-path EchoelStudio/Engine
python3 .claude/hooks/verify-after-edit.py --tree
```

`git am` benötigt die echte lokale Patch-Datei; diese Dokumentation behauptet **nicht**, sie sei im Repo vorhanden. Danach Head-SHA protokollieren, reguläres unsigniertes Studio-Apple-Gate sowie Linux-Gate für **denselben** SHA lesen, Geräteprobe separat durchführen. `git apply --check` und `git am` sind unterschiedliche Prüfarten; bei nicht unterstützter Prüfung nicht stillschweigend Erfolg notieren.

### Adversarial Review: explizite Gegenbeispiele

- Noten über 2-/4-Takt-Grenzen, polyphone Bassnoten, leerer Call, fehlerhafte Velocity/Bends, End-of-clip und wechselnde Meter → verständliche Ablehnung, **0 Schreibzugriffe**.
- Derselbe Clip in mehreren Arrangements/Szenen, Stale Preview nach Songwechsel oder konkurrierender Änderung → keine falsche Spur, keine stille Mutation; Undo bleibt ein Schritt.
- Vorhören mit fehlender Audio-Datei/AUv3-Unit, während Aufnahme, Livestream oder Wiedergabe über zwei Kanäle → klare UI-Meldung, kein versteckter Fallback auf anderes Instrument.
- Export/import MIDI inklusive Tempo-/Notenposition, Pitch-Bend-Daten, Stems; separat im Zielhost prüfen, nicht bloß Erfolgsmeldungen zählen.
- Hörprobe ohne fremde kommerzielle Inhalte. Ableton-/FL-Studio-Dateien aus Avant-Produkten sind **externe Referenzen**, niemals Testfixtures im öffentlichen Repo.

## 7. Review-Entscheidung

**Review bereit:** Herstellerquellen, Musikeraktion, Baseline, Kandidatpfade, lokale Artefakt-Hashes und klare Abnahmegrenzen. **Nicht als erledigt markieren:** Integration des Patches in #569/`main`, CI auf dem Implementierungs-SHA, physische iOS-/Cue-Abnahme, TestFlight. Claude Code kann anhand dieser Notiz eine gezielte Code-Review durchführen, darf die offene Integration aber nicht als Erfolg verbuchen.

**Weitergabe:** Diese Notiz ist ein *docs-only* Draft-Review. Kein Auto-Merge, kein Workflow-/Signing-Eingriff, keine neuen Lizenzen, kein TestFlight-Upload.
