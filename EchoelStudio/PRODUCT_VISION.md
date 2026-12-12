# Echoelmusic · Create from Within

12. Dezember 2026 · [Integrationsentwurf #637](https://github.com/vibrationalforce/Echoelmusic/pull/637) · [Geprüfter Quellstand](https://github.com/vibrationalforce/Echoelmusic/commit/2de4dbde55972929ca82ca4fbe806dffbf052adc)

**Ein Mensch soll eine musikalische Idee auf dem iPhone einspielen, vier Takte daraus formen und sie als Song oder als einzelne Spuren mitnehmen können.** Wer live spielt, kann dasselbe Material mit Bewegung, Licht und Bild verbinden. Die erste Note braucht weder einen Sensor noch eine Anmeldung. Das ist der Anspruch an die Bedienung.

[196 Aufgaben im Detail](FEATURE_MATRIX.md) · [Instrumente, Effekte und Formate](PLUGIN_FORMAT_MATRIX.md) · [Vorheriger Prüfbericht](PRODUCT_RELEASE_AUDIT_2026-12-12.md) · [Grundsätze](../docs/dev/FOUNDER_PRODUCT_LAW.md)

## Eine Probe vom ersten Ton bis zur fertigen Datei

Die folgenden Schritte bilden die gemeinsame Abnahme. Ein Fehler im Grundablauf sperrt den Verkauf der betroffenen Funktion. Ein fehlender Bühnenadapter hält eine unabhängig geprüfte iPhone-Version nicht auf.

| Schritt | Was der Mensch tut | Was eine zweite Prüfung belegen muss |
|---|---|---|
| 1 · Spielen | Ohne Konto und Sensoren ein Instrument öffnen, Kammerton wählen, per Bildschirm oder MIDI spielen. | Eingabe bis Audioausgang messen. Startzeit, menschliche Pause und Latenz getrennt nennen. Nach Wechsel des Audiogeräts keine hängende Note. ST-001, 017, 136, 144 |
| 2 · Aufnehmen | Metronom und Einzähler wählen, eine eigene Phrase aufnehmen und eine zweite Fassung einspielen. | Takes einzeln hören. Positionen und Dauer nach Undo, erneutem Öffnen und bei Tempoänderung vergleichen. ST-015, 138, 155, 156 |
| 3 · Wiederholen | Im Arrangement Loop öffnen. Takt 5 als Anfang und 8 als Ende wählen. Alternativ ziehen oder einen leeren Takt antippen. | Vier Durchgänge unabhängig aufnehmen. Takt 8 vollständig, Takt 9 ausgeschlossen, keine doppelte Note. Vorwärts, rückwärts, mit Taktwechsel und VoiceOver wiederholen. ST-014, 019 |
| 4 · Ausdruck | Im Menü Modulate eine aktive Quelle wählen, z. B. Neigung auf Panorama. Tiefe ändern, ausschalten und rückgängig machen. | Dieselbe Zuordnung bleibt genau einmal erhalten. Bei fehlendem Signal gilt der Grundwert. Die Wiedergabe läuft weiter. Bei Rückkehr keine veralteten Werte anwenden. ST-026–034 |
| 5 · Mischen | Pegel und Panorama einstellen, Effekt und Bypass vergleichen. Optional eine Spur im Raum bewegen. | Automationswerte, Latenzausgleich und Panorama gegen den gerenderten Mix prüfen. Stereo bleibt ohne räumliche Hardware nutzbar. ST-020, 037–043, 132 |
| 6 · Mitnehmen | Song speichern, WAV, Einzelspuren und MIDI exportieren und in einer zweiten Anwendung öffnen. | Dateilänge, Startpunkt, Sample-Rate, Kanalfolge und MIDI-Ereignisse unabhängig lesen. Stems bei vergleichbarer Signalführung mit dem Referenzmix vergleichen. ST-021, 023, 075–077, 176 |

## Was sich im Entwurf geändert hat

- **[Loop](App/Views/SongLoopEditor.swift)**. Anfang und Ende sind einzeln einstellbar. Zur Auswahl stehen auch 1, 2, 4, 8, 16 oder 32 Takte. Der Streifen ist 48 Punkte hoch. Eine Berührung außerhalb der Markierung wählt einen Takt. Innerhalb schaltet sie den Loop um. Änderungen sind während Aufnahme und Export gesperrt. Abbrechen verwirft die Auswahl. Der Song-Loop gilt für die Sitzung. Gespeicherte Clip-Loops bleiben davon unabhängig.
- **[Modulation](App/Views/ModulationViews.swift)**. „Body Source“ wählt die Quelle. „Map a live signal“ erscheint bei aktiver Messung. „Your mappings“ bietet Tiefe, Richtung, Polarität, Pause und Entfernen. Bestehende Paare lassen sich auch bei 64 belegten Plätzen ändern. Eine neue Zuordnung beginnt sichtbar bei 25 Prozent.
- **[Kamera](Core/Sources/EchoelCore/CameraFrameRecovery.swift)**. Eine neu gestartete Sitzung zählt erst nach fortlaufenden, aktuellen Bildern wieder als stabil. Fehlende Bilder und Laufzeitfehler teilen sich höchstens sechs Wiederaufbauversuche mit mindestens sechs Sekunden Abstand. Alte Bilder aus einer abgelösten Sitzung werden verworfen. Ein Kamerabild allein beweist keinen brauchbaren Puls. Bei schlechter Signalqualität bleibt die Messung gesondert ungültig.

Die [neun Regressionstests](Core/Tests/EchoelCoreTests/PerformanceControlTests.swift) prüfen Taktgrenzen, Abbruchbedingungen der Kamerawiederholung und Zuordnungen. Die SwiftUI-Dateien und der Kameraadapter wurden lokal syntaktisch geprüft. Für die Abnahme fehlen Apple-Kompilierung, Bedienung und physische Messung auf diesem Stand. Die Änderungen fehlen in Build 10101.

## Gestaltungsentscheidungen

**Der Mensch schafft.** Veröffentlichte Musik, Bilder, Texte, Demos, Presets und Produkte müssen die vereinbarte menschliche Urheberschaft erfüllen. Keine KI-generierten Inhalte als Werk, Produkt oder Vorführung. EchoelAI darf beim Finden, Erklären und Vorbereiten reversibler Bedienhandlungen helfen. Eine Änderung braucht eine verständliche Vorschau, die Entscheidung des Menschen und einen Weg zurück. Automatisch erzeugtes Material bleibt vom Veröffentlichungsweg ausgeschlossen. Vorhandene Experimente wie Genesis sind damit kein Verkaufsversprechen.

**Die Hände bleiben frei für Musik.** Häufige Aktionen sind ohne Präzisionsgeste erreichbar. Ziel sind 48 Punkte große, getrennte Bedienflächen, klare Beschriftungen, Werte in musikalischen Einheiten, Skalierung der Schrift, Tastaturzugang und VoiceOver. Leise, kontrastreiche Rückmeldung statt erzwungener Bewegung. Eine freiwillige Übung endet mit dem eigenen hörbaren Ergebnis. Keine Serien, Ranglisten oder Belohnung für Körperwerte.

**Auf Wunsch wird der Körper zum Controller.** Mikrofon, Kamera, Brustgurt, Watch und Bewegung sind einzeln abschaltbar. Bei verweigerter Freigabe bleiben die Grundfunktionen erreichbar. Messqualität und musikalische Wirkung müssen erkennbar sein. Kein Gesundheitsversprechen. Keine Übertragung von Messwerten oder Projektinhalten ohne bewusste Auswahl. Eine gespeicherte Bewegungsaufnahme muss erkennbar und löschbar sein.

**Ein Song hat eine Zeitbasis.** Arrangement, MIDI, Bild, Licht und Export sollen dieselbe Position verwenden. Externe Clock, MTC und Link erfordern jeweils einen Test zu Start, Tempoänderung, Unterbrechung und Stop. Für eine entfernte Session werden Verzögerung und Schwankung gemessen. Bei zu hoher Laufzeit sind versetzte Takes die verlässliche Alternative. Synchroner Takt allein beweist kein gemeinsames Live-Spiel.

## Produktgrenzen und nächste Nachweise

| Bereich | Ziel und Abnahme vor einer öffentlichen Zusage |
|---|---|
| iPhone und iPad | iPhone zuerst. Auf dem iPad zusätzlich Split View, Audiointerface, Tastatur und externe Anzeige prüfen. Eigene Freigabe je Kombination. |
| Watch, Vision Pro, Apple TV | Die Uhr bestätigt Start und Stopp auch nach verlorener Nachricht. Vision Pro positioniert eine Spur in einem bestehenden Song. Apple TV zeigt das Bühnenbild ohne Bedienelemente. Jeweils auf gekoppelten Geräten nachweisen. |
| Mac, AUv3 und VST3 | Ein Projekt am Mac weiterführen. Die 45 AU-Kennungen stehen für vier Instrumente, 40 Effekte und einen alten Alias. Laden, Automation, Speichern, Wiederherstellen und Bypass in benannten Hosts prüfen. VST3 erhält eigene Binär- und Hosttests. |
| Windows, Linux, Android, Web und Spielgeräte | Browserfunktionen einzeln benennen. Ein Linux-Pakettest belegt keine Desktop-App. Controller über große Aktionen und remappbare Tasten erproben. Konsolen ohne Plattformzugang, Build und Abnahme bleiben Forschungsziele. |
| Film, Visuals und Bühne | Eigene Bilder und prozedurale Geometrie mit Musik steuern. Für Fraktale Geometrie und Orbit, Kamera und Fokus, Licht und Bildausgabe einzeln prüfen. Reale GPU-Ausgabe mit Referenz vergleichen, Blitzbegrenzung und reduzierte Bewegung kontrollieren. Für Resolve und Bühnenprogramm jeweils Datei, Timecode und externes Ziel prüfen. |
| Veröffentlichung und Zusammenarbeit | Exportpaket mit eigenen Dateien, Beteiligten, Rollen, vereinbarten Anteilen, Quellen, Einwilligungen und Gebieten vorbereiten. Texte, Fotos, Komposition und Aufnahme getrennt dokumentieren. MusicHub, GEMA und weitere Stellen erst nach bestätigtem Zugang und erfolgreicher Übergabe als Integration führen. Keine automatische Anmeldung, Rechtegarantie oder öffentliche Vermittlung persönlicher Daten. |

## Kaufweg und Qualitätsgrenzen

Auf der [Startseite](https://echoelmusic.com/) genügen Logo, „Create from Within“, ein kurzer Nutzen und **eine** Handlung. Features, Artist und Support bleiben sichtbar. Die [öffentliche Matrix](https://echoelmusic.com/features.html) beantwortet konkrete Fragen über Suche und Einträge zum Aufklappen. Ein öffentliches Beispiel braucht eine echte Aufnahme und die Freigabe der Beteiligten.

1. **Jetzt** bleibt der iPhone-Zugang per Einladung sichtbar. Der Kauf ist geschlossen. Die technische Matrix trennt die sechs Nachweise Quelle, Bedienweg, Test, unabhängige Prüfung, Gerät oder Host und Verteilung. Für 125 Aktionen ist kein konkreter automatisierter Test zugeordnet. 190 haben keine gesonderte unabhängige Prüfung. Die Mengen überlappen.
2. **Für einen neuen Testbuild** den Apple-Build auf dem aktuellen Quellstand prüfen. Mit diesem Testbuild die drei früheren Gerätefehler erneut abnehmen, soweit im Angebot enthalten. Das betrifft den Import alter Projekte (ST-024), das Folgetempo in Flow (ST-141) und das Vorhören im Dateidialog des Samplers (ST-164). Der separate Medienbrowser genügt für den letzten Fall nicht.
3. **Auf dem Testgerät** für jede Zusage Version, Commit, Modell, Betriebssystem, Audioausgang und Ergebnis dokumentieren. Zusätzlich zweimal testen, einmal mit verdeckter Linse und einmal bei unterbrochener Kamerasitzung. Zeitpunkt des letzten Bildes, des neutralen Ziels, des ersten neuen Bildes und der nächsten gültigen Messung getrennt erfassen. Manuelles Aus- und Einschalten nach ausgeschöpften Versuchen prüfen. Keine privaten Rohsignale im öffentlichen Bericht.
4. **Zum Verkauf** den Einladungsbutton erst bei belegbar lieferbarem Angebot durch den konkreten Kaufweg ersetzen. Preis, Lizenz, Umfang, Auslieferung, Abbruch, erneuter Download und Wiederherstellung am Zielsystem prüfen. Die öffentliche Testphase ist eine Produktentscheidung. Für diesen Stand bleibt die gezielte Geräteprobe erforderlich.

## Erneute Messung

Linux x86_64 · Swift 6.2.3 · [Rohwerte für alle 30 Konfigurationen](Support/CI/rt2-performance-controls.csv)

| Testpaket | Bestanden | Übersprungen | Fehler |
|---|---:|---:|---:|
| Core | 2.130 | 2 | 0 |
| DSP | 912 | 0 | 0 |
| Engine | 927 | 0 | 0 |
| Gesamt | 3.969 | 2 | 0 |

Die beiden offenen Metal-Prüfungen betreffen Shader-Kompilierung und GPU-Vergleich mit der Fraktalreferenz. Im neuen Offline-Lauf lagen alle 2.184 Blöcke innerhalb des Budgets. Am knappsten war es bei 96 kHz, 64 Frames und 64 Kanälen. Das 99. Perzentil lag bei 0,512 ms, das Maximum bei 0,514 ms und das Budget bei 0,667 ms. Die [drei früheren Überschreitungen](PRODUCT_RELEASE_AUDIT_2026-12-12.md#rt-2) bleiben dokumentiert. Eine dauerhafte Verbesserung oder störungsfreies iPhone-Audio lässt sich daraus nicht ableiten.

Die Prüfungen lassen sich im Repository wiederholen.

```bash
set -e
for package in Core DSP Engine; do
  swift test -j 4 --package-path "EchoelStudio/$package"
done
bash EchoelStudio/Support/CI/release_checks.sh
```
