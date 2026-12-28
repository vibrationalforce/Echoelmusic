# ST-133 · Echoel P2 · 04.01.2027

Status offen. Kein Verkauf, keine Veröffentlichung. Grundlage ist #776, ee2076758da6747b6c6dae00468be6c774238488.
Die Xcode-Simulation, der Sandbox-Account und die Hostprüfung ergeben drei getrennte Nachweise.
Kein automatischer Eintrag in die Feature-Matrix.

## Offline auf Linux

Mit Swift 6 und LLD im Suchpfad über ST133_RUNS=3 bash EchoelStudio/Support/Tests/ST133/offline.sh
starten. Der Test kopiert die drei originalen Swift-Dateien unverändert in ein temporäres
Testziel. Nur der StoreKit-Eingang wird simuliert und die Defaults-Suite ist isoliert.
Ein erfolgreicher Linux-Lauf belegt weder das Apple-SDK noch eine Signatur oder einen Gerätezugriff.

## Lokal

- Im separaten, sauberen Arbeitsverzeichnis den integrierten Patch einmal anwenden.
- Nur einen bereits vorhandenen, isolierten iOS-Simulator ab iOS 18 verwenden. SKTestSession leert
  zu Beginn und am Ende nur den lokalen Testbestand. Keine parallele StoreKit-Sitzung.
- Ab dem Repo-Stamm mit installiertem Xcode, XcodeGen und Python 3 arbeiten.
  Mit xcrun simctl list devices available eine Simulator-UDID auswählen.
  SIMULATOR_UDID=<UDID> bash EchoelStudio/Support/Tests/ST133/run.sh
- Erwartet werden 13 Offlinefälle und ein StoreKit-Durchlauf. Beide xcresult-Bundles sichern.
  Der lokale Beispielpreis ist eine Testangabe. Ein lokaler Kauf belegt keine Sandbox-Transaktion.
  Die temporäre Defaults-Suite belegt keine prozessübergreifende App Group.

## iPhone und Sandbox

1. Nur einen freigegebenen Entwicklungsstand auf einem isolierten Testgerät mit vorhandenen
   Entwicklungssignaturen benutzen. Keine vorhandene Produktivinstallation oder Songs überschreiben.
   Keine neue Mitgliedschaft, kein Produkt anlegen, keine App-Store-Connect-Änderung.
   Vorhandenes Testkonto und vorhandener nicht verbrauchbarer Artikel com.echoelmusic.app.pro
   sind Voraussetzungen. Fehlt etwas, Lauf blockiert lassen.
2. Zuerst normal ohne ST133_DEVICE prüfen. Kein Preis, kein Kauf und kein Restore auf der Pluginseite.
   Instrument und Effekt müssen in beiden Hosts frei spielen. Keinerlei Zahlungsdialog.
3. Die Diagnose ist bereits enthalten und per Build-Bedingung ausgeschaltet. Mit xcodegen generate --spec EchoelStudio/project.yml
   ein separates Debug-Projekt erzeugen. In Xcode für EchoelStudio und EchoelPlugins ausschließlich
   bei Debug die aktiven Swift-Kompilierungsbedingungen um DEBUG und ST133_DEVICE ergänzen.
   ST133_SIM und ST133_OFFLINE bleiben aus. Scheme Run > StoreKit Configuration = None.
   Nur Entwicklungssignierung, kein Archiv, kein TestFlight. Die App Group beider signierter
   Komponenten muss group.com.echoelmusic.shared enthalten. Bei fehlender Gruppe stoppen.
   Beide Debug-Targets nutzen den isolierten Schlüssel plugins.unlocked.v1.st133.sandbox
   in dieser Gruppe. Der reguläre App-Schlüssel wird in der Sandbox-Probe nicht beschrieben.
   Die Probe belegt bei Erfolg nur den Weg über die Gruppe mit dem isolierten Testschlüssel.
4. Nur den Sandbox Apple Account unter Einstellungen > Entwickler benutzen. Auf der Pluginseite
   Check sandbox and group wählen. Ohne bestätigte Sandbox stoppt der Test. Keine echten
   Kontodaten oder Zahlungsmittel eingeben. Keine Freigabe bei unklarer Umgebung.
   Im Protokoll nur Zustand, Build und Zeit erfassen, keine Kontodaten, Belege oder IDs.
5. Mit frischem Testkonto nach dem Startdurchlauf App 0 und group 0 erwarten. Sandbox restore
   ohne Kauf muss online keinen Kauf melden. Sandbox test purchase zuerst abbrechen.
   Keine Erfolgsmeldung, weiterhin 0. Bei ausstehender Genehmigung bis zur Bestätigung 0.
6. Nur bei eindeutiger Sandbox-Kennzeichnung den Testkauf manuell bestätigen. Die Anzeige mit
   Check sandbox and group erneut lesen. Erwartet werden active, App 1 und group 1.
   Nach jedem Zustand in beiden Hosts eine frische Instanz prüfen.
7. App beenden, offline öffnen und erst nach dem Startdurchlauf messen. Bei lokal verifiziertem
   Kauf bleiben App und Gruppe 1. Für den Offlineversuch das Panel vor dem Netzverlust prüfen.
   Falls die Umgebungsprüfung offline sperrt, Offline-Sync als blockiert protokollieren.
   Keine Sperre umgehen. Den Offline-Fehlerpfad deckt der deterministische Test ab.
8. Online Sandbox restore explizit antippen. Keine zweite Zahlung. App und Gruppe 1.
   Falls ein Authentifizierungsdialog erscheint, auch Abbruch separat prüfen.
   Zweites bereits verfügbares Testgerät mit demselben Testkonto optional getrennt protokollieren.
9. Request sandbox refund nur für den verifizierten Testkauf verwenden. Die Antragstellung
   allein ist kein Erfolg. Erst nach geprüfter Revocation müssen revoked, App 0 und group 0
   erscheinen. Bei Verzögerung Empfang im Vordergrund und nach Kaltstart getrennt dokumentieren.
   Danach erneut wiederherstellen und offline starten. Kein Rücksprung auf 1.

## AUM und GarageBand auf dem iPhone 16 Pro Max

- Nur bereits installierte Hosts verwenden. AUM in einer leeren Session über den Instrumentenslot
  und einen Effekt-Insert testen. In GarageBand einen neuen Song mit externem Audio-Unit-Instrument
  und einen Effekt über Plug-ins & EQ nutzen. Nach jedem Zustandswechsel die Instanz entfernen,
  neu einsetzen und anschließend das gespeicherte Testprojekt erneut öffnen.
- Synth eSyn, Drums eDrm und Sampler eSmp mit geladener eigener Probe einzeln anspielen.
  Einen freien Effekt als Kontrolle mit Bypass vergleichen. Pro Host mindestens 65 Sekunden
  kontinuierliches MIDI-Testmuster, insbesondere über Sekunde 28 und 56. Fenster, Ton,
  unbeabsichtigte Pause, Preset-Rückkehr und Ladefehler wie -3000 erfassen.
- In der macOS-Konsole das verbundene iPhone wählen, Subsystem com.echoelmusic.app.auv3,
  Kategorie ST133. Zeitstempel der neuen Instanz mit dem letzten App-Wert vergleichen.
  Erwartete Logfolge je Host bei Ausgangszustand, Kauf, Wiederherstellung und Widerruf
  ist group 0, group 1, group 1, group 0. Fehlende Meldung, key absent, group unavailable
  oder abweichende Werte sind kein bestandener Nachweis. Keine Entitlements entfernen.
- Bei isOnSale == false spielt jeder Zustand frei. Das Log belegt nur den gelesenen Wert.
  Die spätere Demo-Sperre im Verkaufsbetrieb bleibt ungeprüft.

## Protokoll je Durchlauf

Datum/Zeit · Commit plus Patchstand · Build · Gerät/iOS · Host/Version · Instrument/Effekt ·
Netz · Aktion · Soll/Ist App · Soll/Ist Gruppe · AUv3-Log/Zeituhr · Audio 65 s · Reload ·
Fehlercode · Ergebnis (offen/bestanden/fehlgeschlagen/blockiert) · privater Nachweis.

Nach der Probe ST133_DEVICE aus beiden Debug-Targets entfernen. Keinen Zweig pushen oder Build hochladen.
