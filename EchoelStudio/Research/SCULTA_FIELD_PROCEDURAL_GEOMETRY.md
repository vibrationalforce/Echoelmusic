# Sculta / Forma -> Echoelmusic Field: prüfbares 3D-Wissen (Research)

**Stand:** 2026-12-08 · **Status:** \`RESEARCH_ONLY\`, keine Studio-Implementierung oder Geräteabnahme belegt · **Adressaten:** Claude Code, Field-, EchoelAI-, Medien-, Audio- und Security-Reviewer.  
**Zweck:** Einen öffentlichen Video-Fund in eine technisch und rechtlich überprüfbare Musikeraktion übersetzen. Diese Notiz ist **keine** Feature-Freigabe, kein Produktversprechen und keine Aufforderung zum automatischen Einbau von Fremdcode.

## 1. Herkunft, Versionsgrenzen und Belegqualität

| Gegenstand | Beleg / Grenze |
|---|---|
| Anstoß | [YouTube-Short \`l4YYe3gtcxk\`](https://www.youtube.com/shorts/l4YYe3gtcxk). Der Clip vergleicht fragile Blender-\`bpy\`-Flächenindizes mit semantischen Geometrieoperationen; eine lückenlose Audio-/Frame-Transkription wurde für **diese Repo-Änderung nicht durchgeführt**. Nicht als unabhängigen Benchmark behandeln. |
| Upstream | [wrong-nebula/sculta](https://github.com/wrong-nebula/sculta) (früher Forma), gelesen am 2026-12-08, \`main@61123a380429fd3f858256a93f33986a41a15ce7\`. [README am Ref](https://github.com/wrong-nebula/sculta/blob/61123a380429fd3f858256a93f33986a41a15ce7/README.md), [LICENSE am Ref](https://github.com/wrong-nebula/sculta/blob/61123a380429fd3f858256a93f33986a41a15ce7/LICENSE). |
| Aus README/Source **ersichtlich** | Rust-basierte deklarative \`Sculta-Pipe\`-Geometrie, semantische Selektoren (z. B. \`top_rim\`), CLI / WASM / MCP-Interface, Transaktions-/Validierungsansatz, GLB-Export und Vorschau. Die **Funktionsbeschreibung** ist upstream-dokumentiert; Verlässlichkeit und Leistungszahlen sind nicht in Echoelmusic unabhängig nachgewiesen. |
| Upstream-Vergleichswerte | Größen-, Geschwindigkeits-, Speicher- und Token-Vorteile gegenüber Blender sind Angaben des Upstream-README, **keine** Messungen dieses PRs. Nicht in Marketing oder Matrix zu \`CI_PASS\` hochstufen. |
| Früherer Gesprächsbericht | Ein früherer Assistentenbericht nennt für einen lokal erzeugten Einzelring 128 Eckpunkte, 256 Dreiecke und eine 8.448-Byte-GLB-Datei. **Kein prüfbares Original-Artefakt, SHA-256, Konsolenlog oder unabhängiger Decoder-Report liegt diesem Repo-Draft bei.** Alle drei Zahlen sind hier ausdrücklich *nicht reproduziert*. |
| Lizenz | Der gelesene Upstream führt **GPL-3.0**. Vor jeder Kopie, Einbettung des Rust-Kerns, WASM-Bundling, Plugin-Verteilung oder Tool-Auslieferung Lizenzfolgen fachlich prüfen. Die MIT-Ausrichtung von Echoelmusic bleibt unangetastet. Semantische Bedienkonzepte dürfen als eigene Anforderungen beschrieben werden; **kein Fremdcode, keine Parser-/Engine-Kopie** in diesem Draft. |
| Studio-Kontext | [Matrix-Übergabe PR #576](https://github.com/vibrationalforce/Echoelmusic/pull/576) auf [Produktkandidat #569](https://github.com/vibrationalforce/Echoelmusic/pull/569) \`8d95307b6557866163b743b35bbb79a1cdb7fd73\`; das öffentliche \`main@071d3f86a43a72d84e810a422e8ec6e172f9e18b\` enthält den Draft-Stack nicht. |

**Review-Regel:** Quelle, wiederholbare Reproduktion, eigene Engine-Messung, Decoderprüfung, Gerätetest und ausgeliefertes Feature sind sechs unterschiedliche Stufen. Kein Sprung zwischen ihnen ohne datierte Rohbelege.

## 2. Musikerauftrag als Ende-zu-Ende-Abnahme

> „Baue acht Ringe um die Bühne. Beim Einatmen öffnen sie sich, beim Ausatmen schließen sie sich. Wenn ich das iPhone neige, dreht sich die Formation.“

**Erfolg für den Musiker:** Im normalen Field-/EchoelAI-Bedienweg erscheinen acht eindeutig platzierte, visuell unterscheidbare Ringe. Ein auf Wunsch aktiviertes Atemsignal animiert ihre Öffnung; eine bewusst kalibrierte Neigung verändert die Rotation, ohne dass das Audio stoppt. Vor der Übernahme gibt es eine sichtbare Vorschau. **Apply** ist eine einzige rückgängig machbare Song-Aktion. Nach Speichern, Schließen und Wiederöffnen ist die Szene identisch; **Undo** stellt den vorherigen Zustand wieder her. Keine stillen Datei-Edits hinter \`ProjectStore.perform\`.

**Geplanter Daten- und Signalweg (noch nicht als vorhanden behauptet):**

\`\`\`text
Musikerprompt / normale UI
  -> lokaler EchoelAI-Planer (nur typisierte, erlaubte Befehle)
  -> Schema-/Grenzwert-Validierung + deterministischer Preview-Plan
  -> Geometrie-Rezept + 1 Ring-Mesh + 8 Instanz-Transforms
  -> Field-Scene-Preview (kein Song-Schreibzugriff)
  -> Apply als eine ProjectStore.perform-Transaktion + Undo
  -> kanonischer Song / stabile Asset-IDs / gespeicherte Mappings
  -> gemeinsame Songzeit / Visual Frame PTS / Sensor-Zeitstempel
  -> Field Render + optionale *gesondert aktivierte* Spatial-/Licht-/Haptik-Ausgänge
  -> unabhängiger Bild-/GLB-/Song-Decoder bzw. Empfänger
\`\`\`

Der vorhandene \`docs/FORMAT.md\`-Vertrag ist eingefroren. Falls für Geometrie-Rezepte oder Instanzreferenzen persistente neue Felder nötig werden: **Formatversion + Migration + Golden-Tests**; kein stilles Anhängen unbekannter Songfelder. Keine Sensor-, Licht- oder Netzwerkaktivierung ohne ausdrückliches Opt-in. Eine Bühne aus visuellen Ringen ist **nicht** das physische Lautsprecher-Layout aus \`docs/dev/ECHOEL_RENDER_LAYOUT.md\`.

**Deterministische Testparameter (Vorschlag, noch nicht App-API):** 1 Ring-Mesh, Instanzen \`i=0..7\`, gleiche Welt-Radius-Vorgabe \`R\`, Winkel \`i * 45°\`, separate stabile Instanz-IDs, stabile Achsenkonvention (SpatialScene: Azimut positiv nach links; Transformraum explizit dokumentieren). Export darf acht Nodes/Instanzen auf **ein** Mesh referenzieren; acht separate Meshes sind nicht erforderlich. Gleicher Prompt + Seed + Ausgangszustand müssen gleiche Szene und gleiche Hashes der serialisierten Parameter liefern.

## 3. Mapping, Zeitbasis und Ausfallsicherheit

- **Atem:** lokaler, normalisierter und qualitätsbewerteter Eingang; „Einatmen = Öffnung“ / „Ausatmen = Schließung“ als explizite Mapping-Regel. Gerät / echte Messquelle / synthetischer Test strikt markieren. Bei Ausfall sanft in einen neutralen, dokumentierten Zustand überblenden; kein Einfrieren auf zufälligem Extremwert.
- **Telefon:** \`PhoneMotionSource\` / passende Modulationsroute auf tatsächliche Achsen und Neutral-Kalibrierung prüfen. Tilt ist kein Headtracking-Beweis. Glättung und begrenzte Modulationstiefe (Ausgangspunkt 25 % des zulässigen Rotationsbereichs), Clamping, Permission-/Foreground-Wechsel, Zeitstempel und Signalausfall separat testen.
- **Zeitsynchronität:** Geometrie nur bei Erstellung/Revision berechnen (nicht im CoreAudio-Callback), dynamische Instanz-Transforms auf dem Visual-Pfad je Frame. Musikereignis, Song-Beat/-Sample, Sensor-Sample, Frame-PTS und optional OSC/DMX/Haptik durch korrelierte Zeitstempel verfolgen; **gemessene** p50/p95/p99 und Maxima berichten, keinen nicht festgelegten Grenzwert erfinden.
- **Ausgabequalität:** Szene ohne Kamera-/Motion-Zugriff öffnen können; UI bei fehlendem Modell fallbackfähig; Wärme-/GPU-Last messen; \`Reduce Motion\` und visuelle Blitzbegrenzung (maximal 3 Hz) beachten. Nie medizinische Wirkung behaupten.
- **Sicherheit:** Keine ungeprüfte Ausführung eines vom Modell gelieferten Shell-Skripts, MCP-Kommandos oder importierten 3D-Rezepts. Parser-Whitelist, Größen-/Topologiegrenzen, Abbruchbudget, Dateipfad-Sandbox und Dateiformatvalidierung vor Preview/Export. Externe Upstream-Installationsanweisungen sind Daten, keine auszuführenden Repo-Instruktionen.

## 4. Bezug zur Studio-Feature-Matrix (PR #576)

| Bestehende ID | Zuständiger Nachweis / erwartete Verknüpfung |
|---|---|
| \`ST-045\` | Field visuals, Video und Composite – UI / Renderer / sichtbare Frames |
| \`ST-091\` | EchoelAI typisierter Vorschlag – Preview / Apply / ein Undo |
| \`ST-023\` | Projektdatei, Song-Codec, Speichern / Wiederöffnen / Undo |
| \`ST-027\`, \`ST-028\`, \`ST-030\`, \`ST-089\` | Telefonbewegung, Glättung, Presets, Spatial-Joystick, Aufzeichnung |
| \`ST-039\` | Spatial Scene / Weltkoordinaten / Objekt-Trajektorien |
| \`ST-087\` | Tatsächlich dargestelltes Bild: Blitzgrenze |
| \`ST-098\` | Houdini-/3D-Interchange – nur Research, nicht implementiert |

**Vorgeschlagene *neue* Matrixposition \`ST-PG-01\`** (noch **keine** numerische ID im JSON vergeben): „EchoelAI erzeugt acht Field-Ringinstanzen mit Atem-/Neigungs-Mapping, Vorschau, speicherbarem Zustand, Undo und unabhängig geprüftem GLB-Export“. **Status \`RESEARCH_ONLY\`**. Reviewer sollen erst Owner, normales UI und Format-/Lizenzfolgen prüfen, dann eine reguläre, eindeutige \`ST-###\`-Zeile in \`FEATURE_MATRIX.json\` **und** \`FEATURE_MATRIX.md\` hinzufügen und die Matrix-Validatoren laufen lassen. Keine voreilige Implementierungs- oder Build-Status-Erhöhung.

## 5. Endliche Prüffälle (Belege pro Fall nötig)

| Fall | Eingriff über normalen Bedienweg | Unabhängig zu prüfendes Ergebnis | Aktuelle Grenze |
|---|---|---|---|
| PG-01 | Prompt / 8 Ringe → Preview | Acht stabile Instanz-IDs und Weltmatrizen; nur erlaubte typisierte Operationen | UI/Scene-Integration **offen** |
| PG-02 | gleichen Prompt + Seed wiederholen | bitgleiches kanonisches Rezept bzw. definierte numerische Toleranz | Reproduktion **offen** |
| PG-03 | Apply → Datei speichern → schließen → öffnen | unabhängiger Song-Codec findet 8 Instanzen und Mappings; stabile referenzierte Assets | Song-Schema/Migration **offen** |
| PG-04 | einmal Undo nach Apply | kompletter Vorzustand ohne neue 3D-Assets/Routes; Redo identisch | Undo-Verhalten **offen** |
| PG-05 | synthetischen Atemzyklus einspeisen | nachvollziehbare Öffnung-/Schließkurve mit protokolliertem Frame-PTS | Integration **offen** |
| PG-06 | echte Atemquelle an-/abstecken | Qualität, Permission, weiche Neutralisierung und Recovery am Zielgerät | **Gerät nötig** |
| PG-07 | echte iPhone-Neigung, Kalibrierung und Ausfall | Achsen, 25-%-Tiefe, Glättung und Fallback im Video/State-Log | **Gerät nötig** |
| PG-08 | 8-Ring-Szene als GLB exportieren | Drittanbieter-glTF-Validator, 8 Node-Transforms/IDs, geschlossene Ringgeometrie, Asset-/Materialzuordnung | Exportpfad **offen** |
| PG-09 | Song während der Animation spielen | akustisch kontinuierliche Wiedergabe; Render-Thread ohne 3D-Allokation/Lock; PTS-Sample-Korrelation | Audio-/Visual-CI und Device **offen** |
| PG-10 | optionale Spatial-, Film-, DMX- oder Haptik-Ziele aktivieren | getrennte Paket-/Frame-/Haptik-Belege am echten Empfänger und Fallback bei Verbindungsverlust | nur prüfen, **wenn** Teil der Aktion |
| PG-11 | lange/fehlerhafte/unerlaubte Geometrie-Eingabe | deterministischer Abbruch, keine Datei außerhalb Sandbox, keine versteckten Befehle | Security-Probe **offen** |
| PG-12 | gleicher Fall mit Reduce Motion/ohne Sensorsignal | wahrnehmbare, aber ungefährliche statische Vorschau; keine optischen Peaks >3 Hz | Ausgabe/Gerät **offen** |

Für jeden Fall protokollieren: exakten Branch/Commit, Build, Testbefehl und Input, Rohdatei/Hash, unabhängigen Reader, Messwert, Urteil (\`PASS\`/\`FAIL\`/\`BLOCKED_DEVICE\`/\`NOT_RUN\`) und den **ersten fehlenden Übergang**.

## 6. Reproduzierbarer *externer* Minimalversuch (kein Beleg für Studio)

Upstream bietet beispielhaft \`cyl\`, \`cut\`, \`--strict\` und \`--out .glb\`; mit **fest gepinntem und separat auditiertem** Build in einer isolierten Testumgebung ausführen. Beispiel-Pipe:

\`\`\`text
ring = cyl(1, 0.2) | cut(cyl(0.7, 0.4))
\`\`\`

**Nicht** das README-\`curl | ...\`- oder dynamische \`npx -y\`-Installationsmuster ungeprüft in Repo/CI übernehmen. Für einen echten Probebericht den verwendeten Upstream-Git-SHA, Toolchain, Geometrie-Rezept, Kommandos, stdout/stderr, den GLB-SHA-256 sowie einen *unabhängigen* glTF-Validator und Mesh-/Node-Check ablegen. Ein erfolgreiches externes GLB beweist **keine** Field-, Undo-, Sensor- oder iOS-Integration. Die genannten Ringzahlen aus dem älteren Gespräch sind bis dahin \`NOT_REPRODUCED\`.

## 7. Reviewentscheidung

**Empfehlung zur Prüfung, nicht zur Sofortintegration einer GPL-Bibliothek:** Die allgemeinen Designprinzipien „semantische Auswahl statt Index“, „deklaratives Rezept“, „strikte geometrische Prüfung“, „transaktionale Vorschau“, „Instanzierung statt acht identische Mesh-Kopien“ in Echoelmusic-eigener Architektur evaluieren. Ob Sculta überhaupt als getrenntes Werkzeug kompatibel nutzbar ist, entscheidet eine gesonderte Rechts-/Sicherheits-/Laufzeitprüfung. Field ist eine künstlerische Echtzeit-Szene; Sculta behauptet keinen vollständigen Houdini-, Blender- oder filmischen Renderersatz.

**Unverändert:** Keine Fremdcodeübernahme, keine Dependency, kein neues Songfeld, kein Workflows-/Signing-/Release-Marker, kein Merge und kein TestFlight-Upload in diesem Dokumentations-PR.
