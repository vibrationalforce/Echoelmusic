# Musikerergebnis zuerst — Studio-Prüfauftrag für Claude Code

**Stand:** 2026-12-08 · **Typ:** prüfbarer Arbeitsauftrag / Handover, **kein** Nachweis ausgeführter Tests.  
**Primärquellen:** [Studio-Matrix](../FEATURE_MATRIX.md), [strukturierte Matrix](../FEATURE_MATRIX.json), [Ausführungs-Handover](../FEATURE_MATRIX_HANDOVER.md), [Studio-Regeln](../CLAUDE.md), [Produktgesetz](../../docs/dev/FOUNDER_PRODUCT_LAW.md).  
**Konkreter 3D-Testfall:** [Sculta / acht Field-Ringe](SCULTA_FIELD_PROCEDURAL_GEOMETRY.md).

## Claude-Code-Prompt (ausführbar, ergebnisorientiert)

> **Arbeite vom Ergebnis für den Musiker aus.** Beschreibe für jede offene Position der aktuellen *Studio*-Feature-Matrix eine konkrete Musikeraktion, ihren normalen Bedienweg und das unabhängig beobachtbare Erfolgskriterium. Verfolge diese Aktion über das **eine kanonische Songdokument**, \`ProjectStore.perform\` und die gemeinsame musikalische Zeitbasis durch die tatsächlich beteiligten Tools bis zu **hörbarer, sichtbarer, fühlbarer oder exportierter** Ausgabe. Berücksichtige Komposition und als solche gekennzeichnete Quantum-*Simulationen*, Aufnahme und Mix, Körper und Bewegung, Raum und Film/3D, Licht und Haptik, Plug-ins, Jam und alle jeweils beteiligten Geräte/Hosts. Beanspruche nicht alle Domänen für jede Aktion, sondern nur ihre messbaren Verbindungen.
>
> **Öffne den tatsächlich integrierten Produktkandidaten und die aktuelle Studio-Matrix.** Schreibe Branch, vollen Commit-SHA, Matrix-Stand, relevante gestapelte Draft-PRs, Buildnummer und Testgerät auf. Prüfe, welche Dateien und Änderungen *wirklich* im Checkout liegen; \`main\`, ein Draft, ein erfolgreicher CI-Lauf und eine TestFlight-Installation sind verschiedene Zustände. Die historische \`docs/dev/FEATURE_MATRIX.md\` der früheren App nicht als aktuellen Studio-Status verwenden.
>
> **Reproduziere jede unabhängig ausführbare Lücke im normalen Musikerbedienweg.** Finde den ersten realen Fehlübergang: UI → Command/Undo → Song-Codec → Clock → DSP/Visual/Sensor/Transport → ausgegebenes Sample, MIDI-Event, Frame, Paket, Haptik oder Datei. Schreibe einen eng begrenzten Regressionstest, korrigiere die Ursache im tatsächlichen Eigentümer, wiederhole **dieselbe** Aktion und prüfe das Ergebnis mit einer **unabhängigen Beobachtung**. Geeignet sind: Song erneut öffnen und vergleichen, PCM decodieren, MIDI inkl. Zeitstempeln/MPE lesen, GLB-Knoten und -Geometrie mit fremdem Validator inspizieren, Film-PTS/Pixel prüfen, OSC/DMX am Empfänger erfassen, Haptik/Display/Audio am realen Gerät beobachten. Testgrün allein ist keine Geräteabnahme.
>
> **EchoelAI verändert kreativ ausschließlich über einen lokalen, begrenzten und typisierten Vorschlag:** erst Preview, dann explizite Übernahme und **ein** vollständiger Undo-Schritt. Kein Modelltext wird als Shell-Code, Repo-Instruktion oder unbeschränktes Werkzeug ausgeführt. Vor Apply: Parameter-, Ziel-, Versions-, Rechte- und Stale-State-Prüfung; nach Apply: gespeicherten Zustand wieder öffnen, Undo/Redo unabhängig kontrollieren. Fehlende lokale Modellverfügbarkeit bleibt ein benannter Blocker oder führt zu einer transparenten, nicht als KI ausgegebenen manuellen Alternative.
>
> **Field-Spezialprobe:** „Baue acht Ringe um die Bühne. Beim Einatmen öffnen sie sich, beim Ausatmen schließen sie sich. Wenn ich das iPhone neige, dreht sich die Formation.“ Prüfe echte oder nachweislich synthetische Eingänge, acht stabile Instanzen, nur bei Erzeugung berechnete Geometrie, lebende Frame-Transforms, Visual-PTS und Song-Sample-Zeit, Preview/Apply/Undo, Speichern/Wiederöffnen, GLB-Drittprüfung, verlorenen Sensor, Reduce Motion, 3-Hz-Flash-Grenze und optional eingerichtete räumliche/lichttechnische Ausgänge. Ein externer Ring-Export ist **keine** Integration. Sculta als GPL-Fremdprojekt bleibt \`RESEARCH_ONLY\`, bis Lizenz und Architektur gesondert beurteilt sind.
>
> **Arbeite alle unabhängig ausführbaren Positionen im selben Prüfdurchgang ab**, ohne sie durch abstrakte Roadmaps zu ersetzen. Pro Änderungenzyklus genau **eine** abgegrenzte Ursache/Issue und einen überprüfbaren Commit behandeln; nach Abschluss oder dokumentiertem Blocker zur nächsten unabhängigen Position übergehen. Keine pauschalen „alles fertig“-Aussagen. Wenn Gerät, Host, Apple-Berechtigung, privates Repo, SDK oder Signierung fehlen: bearbeite den simulierten/isolierten/messbaren Teil vollständig, nenne genau die fehlende Beobachtung und gehe unmittelbar weiter. Rufe keine nicht genehmigten externen Dienste auf.
>
> **Schließe mit einem evidenzbasierten Matrix-Diff und einer Abnahmetabelle:** Musikeraktion; normaler UI-Pfad; Song-/Clock-/Tool-Owner; geänderter Pfad und Commit; reproduzierter ursprünglicher Fehler; Testkommando, CI-Run und Rohartefakt-Hash; unabhängiger Decoder/Empfänger/Gerät; Messwerte p50/p95/p99/Max bzw. präziser Dateibefund; PASS/FAIL/BLOCKED_DEVICE/NOT_RUN; exakt verbleibender Blocker. Lade den Stand nur nach den bestehenden Gates hoch, niemals aus einem bloßen Erfolgstext. Ein Draft ist weder Merge noch TestFlight-Upload.

## Zustandsmodell — nicht vermischen

\`\`\`text
RESEARCH_ONLY / PROPOSED
  -> SOURCE_CANDIDATE / DRAFT_ONLY (Code+Owner auf exaktem Commit vorhanden)
  -> CI_PASS_CANDIDATE (Run auf exakt demselben Commit)
  -> INDEPENDENT_REFERENCE_CANDIDATE (Rohoutput extern geprüft)
  -> DEVICE / HOST ACCEPTED (konkretes Gerät und reproduzierbarer Befund)
  -> DISTRIBUTED (Tester kann den Build wirklich installieren)
\`\`\`

Die Statuswerte der **bestehenden JSON-Matrix** haben Vorrang. Die obige Kette ist eine **Prüflogik**, kein Auftrag, in \`FEATURE_MATRIX.json\` neue Statusbegriffe einzuführen. Jeder Statussprung benötigt eine datierte Evidence-Referenz und darf keine ältere negative Evidenz ohne Gegentest überschreiben.

## Mess- und Sicherheitsvertrag

1. **Real-Time:** Audio-Renderpfad frei von dynamischer Allokation, Locks, Datei-/Netzwerk-I/O und blockierenden Framework-Aufrufen. Kamera, 3D-Geometrie-Erzeugung, AI-Inferenz und GLB-Export gehören nicht in diesen Pfad.
2. **Eine Uhr:** \`TempoMap\`/Songposition von Audio-Sample- und Host-Timestamps trennen, Video-PTS, Sensor-Sample-Zeit und OSC/DMX/Haptik-Ereignisse mit dem selben musikalischen Ereignis korrelieren. Keine synthetische „Jitter = 0“-Behauptung. Grenzwerte nur aus festgelegten Anforderungen/Referenzmessungen nehmen.
3. **Dateivertrag:** \`.echoel\`-Songformat, benannte Tracks, Parameter-IDs und Golden-Dateien unverändert halten; für echte Änderungen Formatversion und Migration mit eigener Akzeptanz. Pure JSON-Manipulation am Bedienweg vorbei zählt nicht.
4. **Schutz:** Sensoren lokal und opt-in; keine verdeckte Netzwerkausgabe; Audio-/Kamera-/Motion-Berechtigungen respektieren; sichere, testbare Neutralstellung bei Signalverlust; Reduce Motion und max. 3 Hz sichtbar blinkende Änderungen; keine Gesundheits- oder Quantum-Vorteils-Claims.
5. **Lizenz:** Von Drittprodukten technische Konzepte sauber untersuchen; keinen proprietären DSP, nicht lizenzierte Samples/Assets oder GPL-Engine ohne Freigabe übernehmen.
6. **Prüfung statt Automatik:** \`python3 EchoelStudio/Support/CI/check_feature_matrix.py\` und \`python3 EchoelStudio/Support/CI/test_feature_matrix.py\` auf dem vollständigen Checkout ausführen. JSON und Markdown gleichzeitig ändern, sofern eine Matrixzeile tatsächlich bewertet wird. Nicht ohne unabhängigen Nachweis auf \`LIVE\`/„fertig“ stellen.
7. **Scope:** \`CLAUDE.md\`, \`EchoelStudio/CLAUDE.md\`, \`.claude/rules/*\`, Workflow-/Signing-/Release-Gates respektieren. Ein lokaler Fix, gepushter Draft, Apple-CI, Merge und TestFlight-Verteilung sind getrennte Befugnisse.

## Ergebnistabelle (für den tatsächlichen Ausführungslauf ausfüllen)

| Matrix-ID | Musikeraktion | Ausgangs-SHA → Fix-SHA | Reproduktion | Eigenständige Beobachtung (Artefakt/Hash/Gerät) | Messwert | Urteil | Blocker |
|---|---|---|---|---|---|---|---|
| \`ST-PG-01\` (nur vorgeschlagen) | Acht Field-Ringe mit Atem und Neigung | — | **NOT_RUN** | — | — | **RESEARCH_ONLY** | UI, Scene, Songpersistenz, GLB, Lizenz und Gerät ungeprüft |
| Weitere \`ST-###\` | Im Lauf anhand JSON ermitteln | — | **NOT_RUN** | — | — | **NOT_RUN** | Keine Ausführung durch diese Dokumentationsänderung |

**Dieses Draft liefert ausschließlich die überprüfbare Wissensbasis.** Es führt keine Produkt-, Build-, Device-, Lizenz- oder Release-Abnahme aus.
