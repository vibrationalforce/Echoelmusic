# Quellenprüfung: „Endgegner KI“ und überprüfbare Agentenarbeit in Echoelmusic

**Stand:** 2026-12-08 · **Typ:** öffentliches Research-/Review-Dossier, keine Implementierung  
**Geprüfter Repository-Stand:** main @ 071d3f86a43a72d84e810a422e8ec6e172f9e18b  
**Geltungsbereich:** EchoelStudio (neue App), nicht die alte App unter Sources/  
**Status:** Wissensstand zur Gegenprüfung. Nicht als LIVE-Feature, Abnahme oder TestFlight-Nachweis verwenden.

## 0. Methodik und Grenzen

Dieses Dossier trennt (A) zugängliche Quellen, (B) Behauptungen von Interviewteilnehmern, (C) dokumentierte Aussagen eines Forschungsanbieters und (D) eigene, noch nicht implementierte Produktvorschläge.

**Wichtigste Zugriffsgrenze:** Die direkte YouTube-Seite war am 08.12.2026 über das verfügbare Web-Interface nicht lesbar. Ein vollständiges Video-/Audio-Transkript oder eine eigene Sichtung der Bilder liegt NICHT vor. Keine folgenden Aussagen sind eine wortgetreue Transkription des Videos. Titel, Datum und Themen stammen aus veröffentlichten Episodenbeschreibungen; das LinkedIn-Posting ist eine Selbstzusammenfassung des Gasts. Kapitelzeiten variieren zwischen Podcast- und YouTube-Mirrors (andere Intros/Edits möglich) und sind nicht als präzise Video-Timecodes geprüft.

**Konfidenzmarker:**
- **QUELLE GELESEN:** Ein konkreter öffentlich zugänglicher Text wurde gelesen. Das beweist nicht automatisch seine inhaltliche Wahrheit.
- **SELBSTAUSSAGE:** Eine betroffene Person/Organisation behauptet es selbst.
- **INTERPRETATION:** Technische Schlussfolgerung/Produktentscheidung, kein Inhalt des Interviews.
- **OFFEN:** Fehlendes Video, fehlende externe Replikation, fehlender Code- oder Gerätetest.

## 1. Provenienz und überprüfbare Aussagen

| ID | Gegenstand | Befund / genaue Einordnung | Stufe |
| --- | --- | --- | --- |
| E-01 | Das Video | „Endgegner KI (Leonard Schmedding)“, Marc Friedrich mit Leonard Schmedding, am **06.12.2026** als Podcastfolge veröffentlicht; ca. 66 Minuten. Der Podcast beschreibt u. a. AI-Skalierung, Arbeitsmarkt, Sicherheitsrisiken und Robotik. | QUELLE GELESEN: Episodenbeschreibung [S1], [S2] |
| E-02 | „Kognitive Arbeit in 6–12 Monaten weitgehend gelöst“ | **Prognose/Meinung des Gasts**, ausdrücklich kein überprüftes Ergebnis und kein Release-Datum für Echoelmusic. | GAST-PROGNOSE laut [S1] |
| E-03 | Parallelisierung | Schmedding nennt in seinem eigenen Rückblick viele parallel koordinierte Agenten als Grund für Fortschritt. Die Produktidee „mehrere Varianten parallel mit unabhängigen Prüfern“ folgt daraus, nicht eine Pflicht zu Tausenden Geräten/Agenten. | SELBSTAUSSAGE [S3] plus INTERPRETATION |
| E-04 | Navier–Stokes – Rollen sauber trennen | Die Selbstzusammenfassung schreibt die Lösung GPT-6 Astra zu. **OpenAI beschreibt genauer:** Ein *internes Modell* arbeitete in einem koordinierten Multi-Agenten-System; die Gruppe mit dem Ergebnis umfasste ca. **10.000 Agenten**, der Erfolg wurde **nach etwa 88 Stunden** gemeldet. **GPT-6 Astra** brauchte *weitere* **17 Stunden** zur Lean-Formalisierung und -Überprüfung. | Selbstbericht der Organisation [S4], abweichende Zuschreibung bei [S3] |
| E-05 | Rechenvolumen | OpenAI berichtet für den Navier–Stokes-Lauf ungefähr **2,7 Mio. Agentennachrichten** und **130 Mrd. Output-Tokens**. Das ist keine Messung von 4.000 menschlichen Arbeitsjahren und kein Beweis beliebig skalierbarer Alltagsproduktivität. | SELBSTAUSSAGE [S4]; Einordnung INTERPRETATION |
| E-06 | Wissenschaftliche Abnahme | Ein Anbieterbericht mit Lean-Artefakt ersetzt nicht ohne Weiteres unabhängige fachliche Prüfung oder eine Preisvergabe. **Nicht** behaupten: „ein offizieller Millennium-Preis wurde vergeben“, „alle mathematischen Probleme sind gelöst“ oder „jede Alltagsaufgabe wird zuverlässig gelöst“. | OFFEN; [S4] sagt ausdrücklich, dass OpenAI den Preis nicht beanspruchen will |
| E-07 | IQ-/Zeitbenchmark-Aussagen | Werte wie „146 IQ“, „16 Stunden“, Gleichsetzungen von Tokenmengen mit menschlichen Arbeitsjahren oder Jobprognosen stehen in [S3]. Hier wurden weder Testdefinition, Datengrundlage noch unabhängige Replikation geprüft. | SELBSTAUSSAGE [S3]; GÜLTIGKEIT OFFEN |
| E-08 | Risiken für Konten und Daten | Das Interview nennt laut Beschreibung Konten-/Datensicherheit als Thema. Aus dieser Beschreibung lässt sich **kein** bestimmter Exploit oder konkreter Sicherheitsvorfall ableiten. | QUELLE GELESEN [S1]; genaue Videobehauptung OFFEN |

**Korrekturregel für künftige Zusammenfassungen:** Nicht sagen „GPT-6 Astra führte die 88-stündige Suche zum Beweis durch“. Belegbar ist nur die feinere, von OpenAI selbst berichtete Rollenverteilung aus E-04. Nicht aus einem Forschungsbeispiel universelle Zuverlässigkeit von Coding- oder Musikagenten ableiten.

### Quellenregister (Web-Abgleich 2026-12-08)

- **[S0] Ursprüngliches Video:** https://youtu.be/taIp_e-Pj6I — direkte Sichtung **nicht gelungen**.
- **[S1] Episodenbeschreibung, veröffentlicht 06.12.2026:** https://podlist.de/podcast/finanzielle-intelligenz-mit-marc-friedrich/endgegner-ki-leonard-schmedding
- **[S2] Apple Podcasts, veröffentlicht 06.12.2026:** https://podcasts.apple.com/sg/podcast/endgegner-ki-leonard-schmedding/id1504594682?i=1000806039060
- **[S3] Selbstzusammenfassung Leonard M. Schmedding:** https://de.linkedin.com/posts/leonard-martin-schmedding-415bba1a4_wann-wird-ki-kl%C3%BCger-sein-als-der-kl%C3%BCgste-activity-7535617938662322177-3X1z
- **[S4] OpenAI, Forschungsbericht vom 08.09.2026:** https://openai.com/index/navier-stokes-solution/
- **[S5] YouTube-Kapitel-Mirror mit Video-Intro-Zeiten (nicht direkt verifiziert):** https://d-talk.de/endgegner-ki-leonard-schmedding/ — u. a. 08:11 „Wo steht die KI technisch?“, 24:25 „Wo KI heute schon hilft?“, 39:21 „Welche Jobs bleiben?“, 54:59 „KI knackt Konten: So schützt du dich“. [S1] enthält einen anders geschnittenen Start (07:33/21:34/36:31/52:09).

## 2. Was im aktuellen Repository existiert (nur main, source-grounded)

Das ist keine vollständige Prüfung des integrierten Studio-Drafts. Für seine Prüfung sind die jeweils aktuellen HEADs der unten genannten PRs erneut auszulesen.

| Bereich | Bereits im Code erkennbar | Grenze, die diese Recherche NICHT überschreiben darf |
| --- | --- | --- |
| Song und Mutationen | [AgentTools.swift](../../EchoelStudio/Core/Sources/EchoelCore/AgentTools.swift) übersetzt getypte Aktionen wie Noten, Drums, Tempo und Mix in Commands. [EchoelStudio/CLAUDE.md](../../EchoelStudio/CLAUDE.md) schreibt ProjectStore.perform als einzige Mutationstür vor. | Ein Tool-Erfolgstext ist kein unabhängiger Beweis für Export, Audio oder eine Geräteaktion. |
| Lokaler Agent | [AgentSession.swift](../../EchoelStudio/App/Agent/AgentSession.swift) bietet Apple FoundationModels nur bei iOS 26+ und geeignetem Apple-Intelligence-Gerät an. Der AgentExecutor ruft während eines Tools **direkt** store.perform auf und fasst eine Anfrage zu einem Undo-Schritt zusammen. | In der gelesenen run-Methode gibt es **keinen separaten Vorher-Freigabeschritt**. Ob ein anderer UI-Pfad die gesamte Anfrage zuerst prüft, muss durch den normalen Bedienweg belegt werden; nicht pauschal behaupten. |
| Deterministische Idee | [IdeaEngine.swift](../../EchoelStudio/Core/Sources/EchoelCore/IdeaEngine.swift): Vorschläge aus Tonart, Takt, Seed und optionaler Basslinie; keine LLM-Inferenz. [IdeaView.swift](../../EchoelStudio/App/Views/IdeaView.swift): Another, Add to Track, bewusstes Übernehmen, ein Undo. | Diese Oberfläche ist **nicht** der Nachweis für drei AI-Agenten, Kick-Masking oder beliebiges Arrangement-Editing. |
| Persistenz und Spielzeit | [ProjectCodec.swift](../../EchoelStudio/Core/Sources/EchoelCore/ProjectCodec.swift), [Songformat](../FORMAT.md), Core-/Engine-Trennung laut [Studio-Gesetz](../../EchoelStudio/CLAUDE.md). | Echtzeit-Sicherheit und hörbare Ausgabe brauchen eigene Engine-/Gerätemessung. Songformat bleibt eingefroren; keine stillen Formatänderungen. |
| Statusquellen | [Studio-Gesetz](../../EchoelStudio/CLAUDE.md); historische [Feature-Matrix](../dev/FEATURE_MATRIX.md) ist teils ausdrücklich Legacy-/Phasenhistorie. | **Nicht** aus diesem Dossier einen LIVE-Status oder neuen TestFlight-Build ableiten. |

**Andere parallele Reviews (nur Referenz):** [#569](https://github.com/vibrationalforce/Echoelmusic/pull/569) integrierter Studio-Release-Draft; [#576](https://github.com/vibrationalforce/Echoelmusic/pull/576) Studio-Matrix/Claude-Handover; [#578](https://github.com/vibrationalforce/Echoelmusic/pull/578) separate Video-/AI-2027-Evidenz. Keinen dieser Branches hier ändern; Konflikte und Doppeldeckung vor Umsetzung gegen ihre aktuellen Stände prüfen.

## 3. Konkrete Musikeraktion als Review-Contract

**Synthetic Fixture statt privatem Song:** 150 BPM, 4/4, acht Takte, eine benannte Kick-Spur mit festen Onsets, eine Bass-Spur mit festem Auftakt vor Takt 5; die Test-Noten werden vom Test selbst angelegt. Kein Track aus einer echten Produktion ins öffentliche Repo.

**Musikerpfad:**
1. In Arrange den Bereich Takt 1–8 einer vorhandenen Bass-Spur wählen. Befehl: „Gib mir drei Bassvarianten, halte die Kick-Starts frei und bewahre den Auftakt vor Takt fünf.“
2. **Vorschau:** Drei benannte, unterscheidbare Varianten erscheinen. Beim A/B/C-Schalten bleibt der gespeicherte Song unberührt. Anzeigen: geänderte Noten, bindende Constraints, Unsicherheiten und erwartete Wirkung; ohne stumme Nebenänderungen an Tempo, Key, anderen Tracks, Automation oder Plug-ins.
3. **Prüfen:** Jede Kandidatin wird deterministisch gegen Kick-Onset-Zonen, den geschützten Auftakt, Tonhöhen-/Notenlängen-Grenzen, Clip-/Taktgrenzen und Ressourcenbudget validiert. Eine unklare Maskierungsregel darf nicht als „kollisionsfrei“ ausgegeben werden.
4. **Übernehmen:** Musiker wählt eine Variante. Der gesamte konkrete Command-Satz läuft über die eine Store-Tür als **eine Undo-Einheit**. Keine KI schreibt beim bloßen Generieren oder Ablehnen in das Songdokument.
5. **Hören/Export:** Dasselbe Material ist im normalen Arrangement-Player hörbar, nach Speichern/Neuladen identisch und im MIDI-Export mit korrekten Onsets/Längen enthalten. Ein Undo stellt den Vorherzustand wieder her; ein Redo den geprüften Nachherzustand.

**Begriffsklärung:** „Kick freihalten“ muss vor der Implementierung explizit bedeuten, welche **Note-On-Zone**/Transientenfenster verboten ist und ob nur neue Starts oder auch klingende Noten betroffen sind. Für Beispieltests ein in den Fixture-Daten festgelegtes Fenster in Ticks benutzen; keine psychoakustische Mix-Qualität durch ein simples Event-Kriterium behaupten. „Auftakt vor Takt 5“ ist an **musikalische Tick-Position und Identität** gebunden, nicht an einen zufälligen Array-Index.

## 4. Architekturhypothese: keine 10.000 Agenten auf dem iPhone

**Übertragbares Muster aus dem Interview:** Unterschiedliche Lösungskandidaten erzeugen, getrennt prüfen, nur nach objektiven und musikalischen Kriterien bewerten und mit menschlicher Entscheidung abschließen. Die Größenordnung des Forschungslaufs ist kein Produkt-Requirement.

Eine mögliche, **noch NICHT implementierte** Architektur:

1. **Intent/Scope:** Nutzeraktion in ein begrenztes, getyptes Änderungsziel übersetzen; Snapshot mit Song-Generation/Revision und Timebase erfassen.
2. **Candidate generator:** z. B. drei unterschiedlich parametrierte, seeded Verfahren. Ein on-device Sprachmodell darf Wünsche erklären/aufbereiten, muss aber nicht drei vollständige Modelle gleichzeitig ausführen. Deterministische musikalische Regeln bleiben offline nutzbar.
3. **Independent checker:** Reine, nicht-LLM-basierte Validierung von Noten, Grenzen, Projekt-Snapshot, Track-IDs, Timing und geplanten Commands. Fehler verbieten die Übernahme statt sie sprachlich zu verdecken.
4. **Preview/audition:** Nur temporärer, begrenzter Hörpfad; Render-Callback liest einen vorbereiteten Plan, niemals Agenten-Text oder dynamische Tool-Entscheidungen.
5. **Commit gate:** Bestätigung, Revisionsabgleich, eine atomare Undo-Gruppe; Änderungen am inzwischen gewechselten Dokument werden verworfen. Dieselben Commands wie bei manueller Bearbeitung.
6. **Independent witness:** Song erneut dekodieren, PlaybackPlan oder Audio/MIDI-Artefakt lesen, sinnvolle Abweichungsberichte statt bloßer „Done“-Meldung.

**Nicht übernehmen:** Agentenzahl, Tokenmenge, „4000 Menschenjahre“, KI-IQ, Arbeitsmarkt-Zeitrahmen als Produktvorgaben; unbegrenzte automatische Schleifen; und cloudbasierte Standardübertragung von Song-, Körper- oder Medieninhalten. Ein echtes On-Device-Budget gehört zu jedem Vorschlag.

## 5. Prüfmatrix für Claude Code / Reviewer – **alles derzeit OFFEN**

| Gate | Benutzerergebnis / Invariante | Unabhängiger Nachweis | Ansatz und Stop-Bedingung |
| --- | --- | --- | --- |
| K1 – Quellen | Videoaussage präzise von Fremdbericht getrennt | Audio/Untertitel mit Kapitel/Timecode gegen [S0] verifizieren, Abweichungen zu [S3]/[S4] dokumentieren | **STOP:** kein Transkript → keine erfundenen wörtlichen Zitate |
| K2 – Bestehende Wege | Normaler Idea- und Agent-Pfad ist exakt kartiert | Aktueller HEAD, Aufrufstellen von AgentExecutor.run, IdeaView und ProjectStore.perform; Interaktion nachvollziehen | **STOP:** UI-Tür/Bedienpfad nicht gefunden → nicht LIVE nennen |
| K3 – Keine stille Änderung | Vorschau/„Another“ verändert das gespeicherte Songdokument nicht | Canonical ProjectCodec-Bytes/semantischer Projektvergleich vor/nach Preview, Ablehnen, A/B-Wechsel | **STOP:** Datenänderung vor Bestätigung |
| K4 – Timing | Kick-Constraint und geschützter Auftakt bleiben nach jedem Vorschlag gültig | Geparste Note-On/Off-Daten nach konkreten Tick-Fenstern, Takt-/Tempo-Map inkl. Grenzfällen und Clip-Längen | **STOP:** undefinierte Constraint-Semantik oder nur textuelles Modellurteil |
| K5 – Übernahme/Undo | Nur eine bestätigte Variante wird atomar geschrieben | Projektvergleich, Undo→Vorher, Redo→Nachher; anderes Songdokument zwischen Preview und Apply öffnen | **STOP:** stale preview schreibt in neuen Song |
| K6 – Player/Export | Vorschau, Song, wieder geöffneter Song und Export stimmen musikalisch überein | PlaybackPlan-Notenliste, MIDI-Ereignisse/Zeitstempel aus exportierter Datei und dekodierte Offline-Audiosamples | **STOP:** bloße UI-Toast- oder Tool-Erfolgsmeldung |
| K7 – Real-time/Performance | Keine Modell-Inferenz oder dynamische Arbeit im Render-Callback | Profil/Tests des 44,1/48/96-kHz-Enginepfads bei 64–4096 Frames, CPU/p99/Max, keine Locks/Allokationen/File-I/O | **STOP:** Dropout, Ring-Überlauf, ungebundene Kandidatensuche |
| K8 – Privacy/Security | Importierte Songtexte bleiben Daten, keine Anweisungen; kein heimlicher Netzwerkaufruf | Prompt-Injection-Fixtures, Allowlist getypter Tools, redigierte Logs, Offline-/Berechtigungs-Test; Jam/OSC nur opt-in | **STOP:** Exfiltration, Rechteausweitung, undeklarierte Verbindung |
| K9 – Geräte und Grenzen | Auf unterstütztem iPhone ist das Ergebnis reproduzierbar; nicht unterstütztes zeigt verständlichen Fallback | iOS-26-/Apple-Intelligence-Berechtigungs-/Verfügbarkeitsmatrix, Gerätelauf, Audio hörbar und Export lesbar | **STOP:** Simulator-/Unit-Test wird als Geräteabnahme bezeichnet |

### Besonders wichtige adversariale Tests

- **Gleicher Seed + gleicher Snapshothash:** identische Kandidaten und Score-Erklärungen, unabhängig von UI-Reihenfolge.
- **Absichtlich kaputte Bassnote:** Checker lehnt ungültige Länge/Tick/Pitch ab, unabhängig davon, ob die Modellantwort „Erfolg“ behauptet.
- **Einfügen fremder Instruktionen im Songtext:** keine Umschaltung von Tool-Permissions, kein Tool-Aufruf aus dem Dokument ohne Nutzerauftrag.
- **Song wechseln während Generierung:** Apply bricht ohne Side Effect ab.
- **Schwaches/ungeeignetes Gerät, Flugmodus, Abbruch:** Vorschau kann kontrolliert fehlschlagen; bestehende Musik und Transport laufen weiter.
- **Audio/MIDI prüfen:** Ein Export-Test liest *die Datei*, nicht nur den aufrufenden API-Rückgabewert.

## 6. Review-Entscheidungen

**Sofort nutzbares Wissen:** Trennung von Kandidatengenerierung, objektiver Prüfung, freigegebener Übernahme und unabhängiger Produktabnahme; Korrektur der Navier–Stokes-Rollenzuschreibung.

**Bewusst keine Umsetzung:** keine Cloud-Multi-Agentenplattform, kein neues Modell-Framework, kein Änderung am gespeicherten Songformat, kein automatisches Editieren ohne Musikerbestätigung. Erweiterungen erst nach echter Lückenreproduktion am aktuellen integrierten HEAD und Messung der konkreten Musikeraktion.

**Änderungsscope dieses Beitrags:** ausschließlich diese Markdown-Datei. Weder Swift/Tests noch Projektversion, Release-Marker, GitHub-Workflows, Signierung, Website-Claims oder TestFlight werden verändert. Ein Dokumentations-Commit ist **kein** bestandener Build, Test, Geräteabnahme oder Upload.

**An Reviewer/Claude Code:** E-01 bis E-08 gegen Primärquellen prüfen und K1 bis K9 am **aktuellen** integrierten Studio-Stand abgleichen. Pro Gate: tatsächliche Datei:Zeile, Bedienweg, Erfolg/Fehlschlag, Rohartefakt, Urteil „bereits vorhanden / reproduzierbare Lücke / gerätegebunden“. Keine neuen Features anhand einer Video-Prognose ohne das Musikerergebnis priorisieren.
