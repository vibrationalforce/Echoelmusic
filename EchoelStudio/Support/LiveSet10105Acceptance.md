# Echoelmusic 10105 · Zwei Stunden ohne Laptop

**Status offen.** Geräteprobe für den internen iPhone-Kandidaten aus [#757](https://github.com/vibrationalforce/Echoelmusic/pull/757) und [#762](https://github.com/vibrationalforce/Echoelmusic/pull/762). Die Werte unten sind Prüfziele. Für jeden Lauf eine Kopie dieses Bogens verwenden. Fehlende Messungen mit „offen“ kennzeichnen.

| Lauf | Eintrag |
| --- | --- |
| Datum, Uhrzeit, Tester, Protokoll-ID | |
| Installierte Version und Build, zugehöriger Commit, Herkunft | |
| iPhone, iOS, Hub, Netzteil, Akku und Umgebungstemperatur | |
| Xone:96, MPC Live II, mioXL-Preset, H90-Programm und Firmwarestände | |
| USB-Route, Eingänge, Ausgänge, tatsächliche Hz, io_ms, freier Speicher | |
| Testkopie, Archivordner und zugehörige Diagnose | |

## 1 · Signalwege einzeln nachweisen

Pegel zunächst herunterregeln. Am Xone per Kopfhörer abhören. App-Eingangsmonitoring und Rückführung des Mitschnitts ausschalten. Am iPhone einen mit Strom versorgten USB-C-Datenhub mit Ladeversorgung testen. Xone **USB 1** und mioXL **USB Computer** per Datenkabel an den Hub, beide Geräte mit eigener Versorgung. H90 ausschließlich analog anschließen. Das mioXL-Routing muss als Preset verfügbar sein. Die gleichzeitige Erkennung beider Geräte am iPhone ist Teil der Probe.

| Weg | Sollbelegung | Ist / Hörprobe L und R |
| --- | --- | --- |
| Uhr | MPC standalone, MIDI Clock senden, Sync nur auf MPC A. DIN OUT A → mioXL DIN IN 1 → ein USB-MIDI-Port zum iPhone. Kein Rückweg zur MPC. Bei gestopptem Song in **MPC Sync** genau diesen Port wählen. Jam und Link-Brücke aus, natives Link bleibt aus. | |
| App zum Mixer | App-Stereoausgang 1/2 → Xone CH1 auf USB 1. Nur CH1 auf SEND 1 geben. | |
| MPC zum Mixer | MPC Main Out 1/2 → zwei Klinke-auf-Cinch-Leitungen → CH2 LINE. Rückseitig CH2 auf LN. CH2 SEND 1 ganz zu. | |
| Effekt | Xone SND 1 L/R → H90 In 1/2 → H90 Out 1/2 → RTN A L/R, je zwei 6,35-mm-Kabel. Line-Pegel, H90 nur Effektanteil, CH A auf RTN. **SEND 1 am Rückkanal ganz zu lassen.** | |
| Mitschnitt | Xone USB 11/12 auf **MST**. In **Live Set → Check USB inputs** den Xone und 48 kHz bestätigen. **Stereo pairs** wählen. 3/4 = MPC direkt, 9/10 = SEND 1 vor dem H90, 11/12 = Mix mit eingeblendetem Effekt. | |

- [ ] Erst einen kurzen Probetake mit **Record Live Set** starten. Pro Quelle einzeln links und rechts markieren. H90-Return ein- und ausblenden. **Stop Live Set** drücken, bis zum endgültigen Abschluss angeschlossen lassen und die drei WAVs getrennt abhören. USB-Eingang 1/2 erfasst die analogen CH1-Buchsen. Die App-Wiedergabe wird hier über 9/10 geprüft.
- [ ] Fehlt ein Paar, stimmt die Belegung nicht oder ist das iPhone-Mikrofon aktiv, den Lauf sperren. Abweichende Belegungen separat dokumentieren und erneut verifizieren.
- [ ] Speicher für Float32 in dezimalen GB berechnen. Bei sechs Kanälen ergeben 48.000 × 4 × 6 × 7.200 Byte **8,2944 GB** reine Audiodaten. Nach den Kurztests **Require space for 2 hours** einschalten. **Minimum free at start** muss für diese Auswahl **12 GB** anzeigen. Die Prüfung beim Start hält 25 % oder mindestens 3 GB Reserve vor, auf volle GB aufgerundet. Sie reserviert keinen Speicher und beendet die Aufnahme nach zwei Stunden nicht automatisch. Für eine vollständige zweite Kopie zusätzlichen Platz vorsehen.

## 2 · Vorprobe auf Testkopien

- [ ] Build und Commit eindeutig zuordnen. In einer leeren Testbibliothek startet Bossa Nova gestoppt mit vier Spuren, 16 Clips, 120 BPM und 2/4. Eine befüllte Bibliothek bleibt erhalten. Bestehende Bibliotheken niemals für diesen Test leeren. Testkopie ändern, Undo, speichern, neu öffnen. Original, importierte Dateien und Wiederherstellungskopien vergleichen.
- [ ] Takte 5–8 jeweils viermal bei 120 und 150 BPM wiederholen. Keine doppelten Noten. Bei gestopptem Transport Clean, Gentle glue und True peak pegelangepasst gegen Bypass testen, jeweils ein Undo. MPC-Direktsignal auf 3/4 bleibt unverändert. Der App-Master kann über den Mixer auf 9/10 und 11/12 hörbar sein. Für den Langlauf ein Profil festhalten. −8 LUFS gehört zum Export.
- [ ] In einem eigenen Kurztest Voice und Summen einzeln starten. Live-Start muss gesperrt bleiben. Umgekehrt während Aufnahme und „Closing all tracks…“ beide Sprachfunktionen versuchen. Kein neuer Eingang, kein Neustart, keine Lücke. Auch bei verzögerter Berechtigungsantwort und Abbruch prüfen. Erst nach Freigabe wieder starten. Unerreichbare Zwischenzustände durch einen separaten automatisierten Test belegen.

Profil ______ · Originalvergleich ______ · Voice/Summen ______ · Beleg ______

## 3 · Ein ununterbrochener Mitschnitt

Für den Langlauf **Require space for 2 hours** nach jedem erneuten Öffnen prüfen und dann **Record Live Set** einmal starten. Ab dem ersten erfassten Frame mindestens 7.200 Sekunden aufnehmen. Für die Zeitmessung auf MPC und App je einen kurzen, eindeutig erkennbaren Impuls auf dieselbe Taktposition legen. H90-Return für den Timingvergleich absenken. SEND 1 bleibt offen.

| Aufnahmezeit | Aktion | Nachweis |
| --- | --- | --- |
| 00–31 min | MPC Start, 120 BPM. Nach dem Einschwingen zwei Impulsfolgen mit 30 min Abstand messen. | Offset Anfang / Ende ____ / ____ ms |
| 31–62 min | Auf 150 BPM wechseln, stabilisieren lassen und Messung wiederholen. | Offset Anfang / Ende ____ / ____ ms |
| 62–90 min | Bossa-Loop, Live-Spiel und H90-Return. MPC Stop, Continue und erneuten Start prüfen. Der Aufnahmezähler läuft unabhängig weiter. | Ereigniszeiten ____ |
| 90–105 min | Bildschirm mindestens 10 min sperren. Am Mixer weiter abhören. Nach Entsperren Zähler und Route kontrollieren. | Sperre von ____ bis ____ |
| 105–120+ min | Normal weiter spielen. Erst nach zwei vollen Stunden **Stop Live Set**. Warten, bis alle Spuren geschlossen sind. | Dauer ____ · Abschlussmeldung ____ |

**Drift** je Tempo aus den zeitgleichen WAVs 9/10 und 3/4 messen. Je Fenster die Differenz der Samplepositionen App minus MPC für acht korrespondierende Impulse bilden und den Median durch 48 teilen (ms bei 48 kHz). Über die Part-Grenzen hinweg jeweils `startFrame` addieren. Ziel für den Betrag der Änderung zwischen Anfang und Ende **≤ 5 ms pro 30 min** (240 Frames). Fehlende oder doppelte Schläge separat als Fehler werten. Keine Taktverschiebung durch Zuordnung zum nächstgelegenen Impuls verdecken.

| Minute | GB frei / Akku | Peak / over100 / gaps | Temperaturstatus / Hörbefund / Ereignis |
| --- | --- | --- | --- |
| 0 | | | |
| 15 | | | |
| 30 | | | |
| 45 | | | |
| 60 | | | |
| 75 | | | |
| 90 | | | |
| 105 | | | |
| 120+ | | | |

Am Mixer und in der Diagnose prüfen. Keine Aussetzer, Schreibfehler, kritische Thermik oder verlorenen Eingangsframes. Über alle verfügbaren Renderfenster `over100` und `gaps` jeweils null, Peak < 1,0 (100 %). Stille während MPC Stop zeitlich abgleichen. Nur bei vorhandener Verteilung p99 ≤ 70 % des tatsächlichen Blockbudgets prüfen. Bei 48 kHz sind 512 Frames 10,667 ms, 256 Frames 5,333 ms. Die App fordert 512 an, iOS entscheidet. Peak und Zähler allein liefern kein p99. Messlücken markieren.

## 4 · Archiv und Wiederanlauf

In **Dateien → Auf meinem iPhone → Echoelmusic → Live Sets** den Ordner anhand der Protokoll-ID und des notierten Namens zuordnen. Auf einer Kopie kontrollieren. Eine spätere Archivprüfung ist unabhängig vom laptopfreien Betrieb.

- [ ] `layout.json` enthält die bestätigte Rate, Eingänge und Stereoauswahl. Je `Part-*` alle drei WAVs decodieren und mit `part.json` vergleichen. Je volle Minute 2.880.000 Frames pro Kanal. Erstes `startFrame` = 0, danach exakt voriger Start plus Frames. Nur der letzte Teil darf kürzer sein.
- [ ] `end.json` enthält die tatsächliche Teilezahl, Abschlussgrund und **mindestens 345.600.000 Frames** pro Kanal bei 48 kHz. Mit **Saved frames per channel** abgleichen. Im Zwei-Stunden-Modus prüft das iPhone nach dem Schließen zusätzlich Dateilängen, WAV-Köpfe und Positionsangaben. Auf die Meldung **File lengths, headers and part offsets checked** warten. Sie bestätigt die Dateistruktur, der Hörtest und die Driftmessung bleiben erforderlich. Kein offener `.partial`-Ordner nach regulärem Stopp. Übergänge, Impulse, Kanaltrennung, ungewollte Stille und Knackser kontrollieren. Nach Neustart Song, Tempo und Originale erneut prüfen.

**Störungen nur in neuen Wegwerf-Aufnahmen nach mindestens einem abgeschlossenen Teil testen.** Vor dem Abziehen Abhörlautstärke absenken. Nach jedem Fall das Ergebnis sichern und eine neue kurze Aufnahme prüfen.

| Fall | Soll | Ist / Beleg |
| --- | --- | --- |
| MIDI-DIN trennen und verbinden | Clock-Verlust sichtbar, USB-Aufnahme läuft weiter. Continue ohne gültige Position startet nicht. Neue Position und Continue oder frischer Start synchronisieren. | |
| USB-Audio trennen | Klarer Abbruch, keine Ersatzaufnahme am Mikrofon. Interface neu prüfen und Aufnahme bewusst neu starten. | |
| Anruf mit Audio-Unterbrechung | Kein selbsttätiger Neustart des Mitschnitts. Bei gesperrtem Transport lokal freigeben, dann neu synchronisieren. | |
| Speichergrenze | Auf Testgerät oder mit simulierter Platzknappheit prüfen. Fehler erkennbar, abgeschlossene Teile lesbar. Das Produktivgerät nicht absichtlich füllen. | |
| App zwangsweise beenden | Abgeschlossene Teile nach Neustart lesbar. Unvollständige Teile separat sichern, fehlendes `end.json` als Abbruch werten. | |

**Entscheidung** ☐ bestanden · ☐ gesperrt · ☐ offen. Keine Freigabe bei fehlender Pflichtmessung, falschem Routing, verändertem Original oder Audiolücken.

Archiv ____ Teile / ____ Frames · Drift 120 ____ ms / 150 ____ ms · p99 ____ · Befunde, Folgetest, Datum und Kürzel ____________________

### Referenzen

[Allen & Heath · Xone:96, Anschlüsse und USB-Tabelle](https://support.allen-heath.com/hc/de/articles/43053562464017-Xone-96-Benutzerhandbuch) · [Akai · MIDI-Sync](https://support.akaipro.com/en/support/solutions/articles/69000804431-akai-pro-mpc-x-mpc-live-mpc-one-configuring-midi-ports-for-multi-midi-control) · [Akai · Audioausgänge](https://support.akaipro.com/en/support/solutions/articles/69000868280-akai-pro-mpc-series-output-routing-basics) · [iConnectivity · mioXL](https://www.iconnectivity.com/mioxl) · [Eventide · I/O](https://cdn.eventideaudio.com/manuals/h90/1.12.5/content/system-menu/io.html) · [Eventide · Kill Dry](https://cdn.eventideaudio.com/manuals/h90/1.10.7/content/setup/wet-dry.html)

[Aufnahme](../App/Engine/LiveSetRecorder.swift) · [Bedienung](../App/Views/LiveSetView.swift) · [Archiv](../Engine/Sources/EchoelEngine/LiveSetArchive.swift) · [Audioeinstellungen](../Engine/Sources/EchoelEngine/SessionPreference.swift) · [Renderlast](../Engine/Sources/EchoelEngine/RenderLoad.swift)
