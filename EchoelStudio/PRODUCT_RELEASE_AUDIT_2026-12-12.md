# Echoelmusic · Produktqualität und Veröffentlichung

12. Dezember 2026 · [App-Quellstand 9d4bc335](https://github.com/vibrationalforce/Echoelmusic/commit/9d4bc335be517f20f06c566a76f8af04e3d45b42) · [Website 5a33237f](https://github.com/vibrationalforce/Echoelmusic/pull/641) · [Integrationsentwurf #637](https://github.com/vibrationalforce/Echoelmusic/pull/637)

> **Nachtrag vom 12. Dezember** · [Produktvision, Änderungen und erneute Messung](PRODUCT_VISION.md). Die Bedienbefunde in diesem Bericht beschreiben den früheren Stand vor den Änderungen an Loop, Modulation und Kamera.

## Entscheidung

Die [Website](https://echoelmusic.com/) ist veröffentlicht. Für die iPhone-App bleibt der Zugang per Einladung sinnvoll. Eine allgemeine Kaufempfehlung oder Freigabe für weitere Plattformen lässt sich aus den vorliegenden Tests noch nicht ableiten. Die Änderungen an Website, Prüfungen und Dokumentation lassen die hier gemessenen Swift-Pakete unverändert.

## Was Besucher vorfinden

Die frühere Wortmarke und „Create from Within“ stehen wieder im Mittelpunkt. Die drei Logo-Wellen bewegen sich einmal kurz, sofern die Bewegungseinstellung dies zulässt. Features, Artist und Support führen direkt zum Ziel. Ein fehlerhaftes Vollbildmenü konnte zuvor nur die Schaltfläche zum Schließen zeigen. Der neue Weg funktioniert ohne Skripte. Die Startseite und das Künstlerprofil verlinken die bestehenden Profile bei Instagram, TikTok und YouTube. Die Seite enthält weder ein Beratungsangebot noch eine erzeugte Musikdemo.

- [Veröffentlichung](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48975372944) erfolgreich. Im öffentlichen Browser von der Startseite zu Features, nach ST-019 gesucht, genau einen Treffer geöffnet, weiter zu Artist und Support und über das Logo zurück.
- 28 öffentliche Seiten einschließlich Fehlerseite und One Clock in Chromium, Firefox und WebKit mit Tastatur, Berührung und Größenwechsel geprüft. Wichtige Wege auch ohne JavaScript. Schmale Ansicht mit 320 × 230 CSS-Pixeln und WebKit-Sichtprüfung unter anderem bei 375 und 430 Pixeln Breite. Die externen Profilziele sind im HTML geprüft. Die Verfügbarkeit der externen Dienste bleibt unabhängig davon.
- Lokaler Chromium-Test mit dem Service Worker von 10.37, Aktualisierung auf 10.38 und anschließendem Offline-Aufruf von Artist, Support, Features und Startseite. Ein fremder Cache blieb erhalten. Die Suche blieb bei der Aktualisierung bedienbar.
- Im Integrationsentwurf zusätzlich das unveröffentlichte Shop-Layout auf denselben Stand gebracht. Acht Testszenarien in je drei Browsern erfolgreich, einschließlich lokaler Kauf-Simulation und Mixer-Projekt nach Wiederöffnung. Es gab keine Zahlung. Browser-Studio und Live-Werkzeuge sind eigene Bedienoberflächen im Entwurf.
- Noch offen ist der manuelle Vergleich auf einem iPhone mit VoiceOver, großer Schrift, Hoch- und Querformat. Alle drei Links, Rückweg und „More“ müssen benannt, fokussierbar und ohne verdeckte Inhalte nutzbar sein.

## Aussagekraft der Matrix

Die [öffentliche Matrix](https://echoelmusic.com/features.html) zeigt die 196 Zeilen aus 42 Bereichen des [geprüften Stands](https://github.com/vibrationalforce/Echoelmusic/blob/9d4bc335be517f20f06c566a76f8af04e3d45b42/EchoelStudio/FEATURE_MATRIX.md) in neun Gruppen. Der Hauptzweig enthielt bei Veröffentlichung 182 Zeilen. Der [aktualisierte Prüfstand](FEATURE_MATRIX.md) dokumentiert die nachfolgenden Befunde. Die Tabelle enthält Entwicklungsziele, Qualitätsthemen und Geschäftsvorgänge. Die Zahlen sind keine Anzahl verkaufsfertiger Funktionen.

| Ebene | Befund im geprüften Stand | Folgerung |
|---|---|---|
| Quelltext | 159 Pfade auf der damaligen Hauptlinie, 12 im Kandidaten, 25 andere Zustände | Den Pfad bis zur Bedienung und Ausgabe verfolgen. |
| Bedienung | 19 genau belegt, 44 teilweise, 52 Einstiege gefunden, 5 ohne Einstieg, 76 nicht verfolgt | Für häufige Aufgaben den kompletten Ablauf prüfen. |
| Automatisierung | 127 Zeilen ohne zugeordneten Test. Fünf ältere Fehlermeldungen zu Watch und Medien | ST-036, 103, 104 sowie 047 und 084 separat am aktuellen Build wiederholen. |
| Unabhängige Kontrolle | 4 Browserergebnisse und 2 separat gelesene Dateien, 190 ohne Eintrag | Export in einem zweiten Programm öffnen und mit dem Ausgangsmaterial vergleichen. |
| Gerät oder Host | 184 ohne Ergebnis, 9 früher teilweise geprüft, 3 früher fehlgeschlagen | Für diesen Kandidaten gibt es in keiner Zeile eine dokumentierte Geräteabnahme. Manche Zeilen benötigen gar kein Gerät. |
| Verteilung | Bei 105 Zeilen ist ein zugehöriger Quellpfad im hochgeladenen Build belegt | Erst die konkrete Funktion im installierten Build belegen. |

## Zuerst auf dem iPhone prüfen

| Aufgabe | Befund | Abnahme |
|---|---|---|
| Arrangement und Loop · ST-014, ST-019 | [LoopStrip](App/Views/ArrangeView.swift#L439) ist 22 Punkte hoch. Ein Zug zeichnet die Region. VoiceOver bietet Ein/Aus und den ganzen Song. Die Endpunkte lassen sich dort nicht einzeln einstellen. | Takte 5 bis 8 unabhängig einstellen, ohne Ziehen und mit VoiceOver. Vorwärts und rückwärts ziehen, Zoom ändern, sichern und wieder öffnen. Die Wiederholung muss vor Takt 9 zur 5 springen. Beim Aufnehmen und Export muss die Sperre für alle Bedienwege gelten. |
| Modulation · ST-026 | [Modulate](App/Views/ModulationViews.swift#L56) führt über Ziel und Quelle. Ein bestehendes Paar zeigt ein Häkchen, erneutes Tippen öffnet keine Bearbeitung. | Quelle, Ziel und Stärke zusammen anzeigen. Dasselbe Paar wieder öffnen, Tiefe ändern, rückgängig machen, entfernen. Eine Route darf nur einmal wirken. |
| Kamerasignal · ST-034 | [CameraPulseSource](App/Body/CameraPulseSource.swift#L375) berücksichtigt die Gültigkeit. Ein Ausfall mit unbestätigter Rückkehr erfordert eine Geräteprüfung. | Kamera abdecken und freigeben, Sitzung unterbrechen, in den Vordergrund zurückkehren. Fehlende Bilder und schlechte Signalqualität getrennt messen. Kein alter Wert darf als neue Messung erscheinen. Nur frische Werte dürfen die Modulation wieder steuern. |
| Bestehende Projekte · ST-024, ST-141, ST-164 | Früher fehlgeschlagene Prüfungen betreffen 10.79-Import, Flow-Tempo und Sample-Vorschau. | Kopie eines älteren Songs öffnen und erneut laden, Taktabweichung gegen Referenz messen, Vorschau starten und stoppen, ohne automatisch zu importieren. |
| Erster Ton | Die Zeit vom App-Start bis zum ersten Ton kann Wartezeit des Menschen enthalten. | App-Start, erste Eingabe, erster Audioblock und hörbarer Ausgang getrennt protokollieren. Wiederholung bei kaltem und warmem Start mit identischem Gerät, Projekt und Ausgabepfad. |

Die beschriebenen App-Probleme sind Prüfbefunde. Dieser Stand ändert die native Bedienung nicht. Für die öffentliche Dokumentation wurden weder private Aufnahmen noch persönliche Messprotokolle übernommen.

## Tests und Audiobudget

Swift 6.2.3 auf Linux x86_64. Je Paket mit vier parallelen Build-Aufträgen getestet.

| Paket | Erfasste Tests | Erfolgreich | Übersprungen | Fehler |
|---|---:|---:|---:|---:|
| Core | 2.123 | 2.121 | 2 | 0 |
| DSP | 912 | 912 | 0 | 0 |
| Engine | 927 | 927 | 0 | 0 |
| Gesamt | 3.962 | 3.960 | 2 | 0 |

Die beiden ausgelassenen Tests betreffen die Metal-Pipeline und den Vergleich eines gerenderten Fraktals mit der CPU-Referenz. [Linux-CI](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48972420902), [Browser-Mixer](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48972420919) und Secret-Scan waren für den genannten App-Quellstand erfolgreich. Eine bestandene Apple-Geräteprüfung liegt hierfür nicht vor.

### RT-2

Drei Offline-Durchläufe bei 44,1, 48 und 96 kHz, fünf Blockgrößen und 2 oder 64 Kanälen. Bei 64, 128 und 256 Frames je 100 Blöcke, bei 1.024 und 4.096 je 32. Die [90 Messreihen in Nanosekunden](Support/CI/rt2-2026-12-12.csv) enthalten 6.552 Blöcke. Drei Blöcke überschritten ihr Budget. Alle gemeldeten p99-Werte blieben innerhalb ihres Budgets.

| Durchlauf | Rate · Frames · Kanäle | p99 in ms | Maximum in ms | Budget in ms |
|---|---|---:|---:|---:|
| 1 | 96 kHz · 256 · 64 | 0,662 | 2,904 | 2,667 |
| 2 | 96 kHz · 64 · 2 | 0,273 | 0,723 | 0,667 |
| 3 | 44,1 kHz · 64 · 2 | 0,271 | 1,532 | 1,451 |

Die Überschreitungen wanderten zwischen Konfigurationen. Aus der Messung lässt sich weder ein hörbarer Aussetzer auf einem iPhone noch eine Verschlechterung gegenüber einer früheren Version ableiten. Für einen Vergleich alten und neuen Stand bei identischem Projekt, Audiogerät und Temperaturzustand wiederholen. Auf dem Zielgerät zusätzlich verpasste Callbacks, p99 und Maximum auswerten.

## Verkauf und Plattformen

- Der [historische Apple-Gruppencheck](https://github.com/vibrationalforce/Echoelmusic/actions/runs/48526866147) betrifft 1.0 (10101). Die Verfügbarkeit in einer Gruppe belegt weder die Installation des Entwurfs noch eine native Version für Mac oder Vision Pro. Für Watch, TV, Vision, Desktop, Android und Konsolen werden aus dem Befund keine zusätzlichen Verfügbarkeiten abgeleitet.
- Die [Formatmatrix](PLUGIN_FORMAT_MATRIX.md) enthält vier Instrumente, 40 Effekte und eine ältere AU-Kennung. Alle 196 Einträge sind jeweils einem Hauptbereich zugeordnet. Vor einem Angebot jedes ausgelieferte Format in den benannten Hosts laden, Zustand und Automationsdaten speichern, wiederherstellen und offline rendern.
- [PluginUnlock](Plugins/Shared/PluginUnlock.swift#L25) hält den Verkauf geschlossen. Ein echter Kaufweg braucht ein freigegebenes Angebot, korrekte Lizenz und Preisangabe sowie getestete Auslieferung und Wiederherstellung. Bis dahin bleibt der Einladungsweg sichtbar.
- Das [Produktaxiom](../docs/dev/FOUNDER_PRODUCT_LAW.md) verlangt menschliche Urheberschaft. Für öffentliches Material Herkunft, kreative Entscheidungen und Rechte festhalten. Keine KI-generierten Demos oder Produkte. Körpersignale dienen der künstlerischen Steuerung. Keine Gesundheitsversprechen.

## Wiederholung

Im Repository-Stamm mit den referenzierten Git-Revisionen, den Python-Abhängigkeiten und den Browsern aus der Projekt-CI ausführen.

```bash
bash EchoelStudio/Support/CI/release_checks.sh
for browser in chromium webkit firefox; do
  bash EchoelStudio/Support/CI/release_web.sh "$browser"
done
for package in Core DSP Engine; do
  swift test -j 4 --package-path "EchoelStudio/$package"
done
for run in 2 3; do
  swift test --skip-build --package-path EchoelStudio/Engine --filter OfflineRenderTimingTests
done
```

Der Freigabecheck vergleicht die sichtbaren Matrixfelder mit dem Kandidaten und sucht abweichende Menüs, doppelte IDs und fehlende lokale Linkziele. Für die historische Website-Fassung prüft `python3 scripts/public_features.py` zusätzlich die fest verlinkte Revision. Die Statuswerte für Hardware und Hosts werden nur anhand neuer Nachweise geändert.
