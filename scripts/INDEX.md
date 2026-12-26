# `scripts/` — the toolbox, and WHEN to reach for each tool

**Warum diese Datei existiert (#1359).** Der Ordner hatte 24 Werkzeuge und kein
Inhaltsverzeichnis. Acht davon laufen in jedem Zyklus, weil sie in den Anweisungsdateien
namentlich stehen. **ZWEI standen in KEINER: `window-margins.py` und `doorless-state.py`**
— gemessen mit `git grep` über `CLAUDE.md`, `.claude/**` und `Tests/CISmoke/CLAUDE.md`,
null Treffer für beide. Sie wurden nur gefunden, wenn sich jemand an sie erinnerte.

⛔ **Die erste Fassung dieses Absatzes sagte DREI und zählte `needle-reachability.py` mit —
falsch, und zwar in genau der Datei, die gegen das Verlieren von Werkzeugen geschrieben
wird.** Das Werkzeug steht sehr wohl in `Tests/CISmoke/CLAUDE.md` §#808, mit Befehl und
Auslöser. Es ist hier trotzdem in Abschnitt B, weil sein Auslöser eng ist — aber „nirgends
genannt" war eine Behauptung über einen NACHBARN aus dem Gedächtnis, und die ist in diesem
Repo eine MESSUNG (das Gesetz steht im Kopf von `GenreBatchFourteenBTests`). Zwei
`git grep` haben sie in Sekunden widerlegt.

Der Auslöser für diese Datei war derselbe Fehler im Kleinen: ich habe für einen
Patch-Kommentar fast einen Wegwerf-Parser getippt, obwohl `genre-prebatch.py --patch` seit
#1351 existiert und seine eigene Abdeckung druckt — der #1350-Fehler, im selben Zyklus.

⭐ **Das GESETZ dieser Datei ist die dritte Spalte, nicht die erste.** Ein Verzeichnis, das
nur sagt, WAS ein Werkzeug tut, wird beim Suchen nicht gelesen — man sucht ja, weil man das
Werkzeug nicht kennt. Gelesen wird die Zeile, die sagt, **WANN** man es holt. Wer hier
etwas einträgt, schreibt den Auslöser, nicht die Beschreibung.

⚠️ **Kein Werkzeug hier ändert eine Datei.** Alle sind read-only und drucken Befunde.
Ein Befund ist eine FRAGE, keine Diagnose — das steht in mehreren der Skripte noch einmal
in eigenen Worten, und es gilt für alle.

---

## A — DIE ACHT PRÜFER: jeder Zyklus, vor jedem Commit, alle müssen mit 0 enden

| Werkzeug | Wann |
|---|---|
| `swift-escapes.py` | Immer. Fängt die eine Compile-Fehlerklasse (ungültige Escape-Sequenz in einem Swift-String), die ein Web-Zyklus ohne Toolchain sonst erst am Gate sieht. |
| `dead-needles.py` | Immer. Findet Wächter, die auf einem KORREKTEN Baum rot sind — die Sorte, die tagelang unsichtbar bleibt, weil das Job-Log nur `tail -200` ist (#807). |
| `count-pins.py --all` | Immer. Eine gepinnte ZAHL in `Tests/CISmoke`, die nicht mehr zu ihrer Quelle passt. |
| `moved-needles.py` | Immer, und besonders bei einer LÖSCHUNG: welcher Wächter ankert auf einer Zeile, die dieser Diff entfernt? |
| `foreign-needles.py` | Immer. Wächter, die eine NICHT-Swift-Datei lesen (`docs/`, `fastlane/metadata`, `CLAUDE.md`) — ist die Nadel dort noch wahr? |
| `diag-ladder.py --source` | Immer. Die Absturz-Leiter aus der QUELLE; mit einem Pfad auf ein `echoel_diag.log` liest dasselbe Werkzeug das GERÄT. |
| `founder-verify.py --selftest` | Immer. Ohne `--selftest` druckt es die Geräte-Prüfliste; **mit `--since <sha>` nur das, was seit einem Deploy neu beantwortbar ist** — diese Form gehört in JEDE Build-Notiz. |
| `genre-prebatch.py --selftest` | Immer. Ohne Flagge rechnet es eine Genre-Scheibe vor; **`--patch "<Name>"` beantwortet jede Frage über einen Patch-NACHBARN** und druckt seine eigene Abdeckung (#1350). |

## B — DIE MIT DEM ENGEN AUSLÖSER (zwei davon standen nirgends)

Sie gehören nicht in den Acht-Satz — sie sind nicht bei jedem Commit sinnvoll. Sie haben
einen ENGEREN Auslöser, und ohne die dritte Spalte ist ein enger Auslöser unsichtbar.
⚠️ `needle-reachability.py` steht bereits in `Tests/CISmoke/CLAUDE.md` §#808; es ist hier
der Vollständigkeit halber. `window-margins.py` und `doorless-state.py` standen nirgends.

| Werkzeug | Wann |
|---|---|
| `site_redirects.py` | Bei Änderungen bekannter Website-Aliasse die feste Zielliste prüfen und mit `--write` die statischen Weiterleitungsseiten erzeugen. Danach die Website-Tests ausführen. |
| `check_site_transport.py` | Bei Änderungen an Hosting oder TLS den direkten HTTPS-Verbindungsaufbau prüfen. Nur die ausgehandelte Verbindung zählt. Bei TLS-Inspektion bleibt der Ursprung ungeprüft. |
| `public_features.py` | Für die öffentliche Funktionsübersicht den geprüften Studio-Stand mit der veröffentlichten Matrix vergleichen. |
| `storefront.py` | Vor einem Wechsel der Hauptaktion auf der Startseite die freigegebene Konfiguration offline prüfen. |
| `studio_testflight_request.py` | Vor einem lesenden TestFlight-Abruf die explizite Anfrage auf gültige Versions- und Buildangaben prüfen. |
| `asc_public_report.rb` | Vor einer öffentlichen CI-Ausgabe TestFlight-Ergebnisse auf die freigegebenen Felder reduzieren. |
| `needle-reachability.py` | **Sobald ein neuer Wächter eine RUNTIME-Nadel schreibt** (`SomeType.f(x).contains("lit")`). Eine SCAN-Nadel prüft man beim Schreiben per `grep`; eine Runtime-Nadel kann niemand ohne Compiler prüfen — #808 blieb so zwei Monate rot. |
| `window-margins.py` | **Sobald ein ⛔-Block über eine bereits geprüfte Stelle geschrieben wird.** Ein Fenster `…prefix(N)` zählt auch die Leerzeichen gestrippter Kommentare mit; Prosa über der Zusicherung schiebt die Nadel aus dem Fenster und macht einen Wächter auf KORREKTEM Code rot. |
| `isolation-inventory.py` | **Sobald eine Closure an ein Framework geht, das sie auf eigener Queue ruft** (Handler, Completion, Tap, Render-Block, `.sink`, `addObserver`), oder ein Typ `@MainActor` wird. Listet jede solche Closure aus einem isolierten Kontext mit Urteil; `TRAPS-ON-WORKER` ist die Build-2613-SIGTRAP-Klasse. `--selftest` nach jedem Anfassen (die acht historischen Fix-Commits). Auch als `doctor.py --section F`. |
| `doorless-state.py` | **Nach einer Löschung, und beim Suchen nach einem Knopf ohne Schalter.** Non-private `var` mit Default, auf einem lebenden Pfad gelesen, nirgends geschrieben. ⚠️ Ein Treffer ist eine FRAGE — eine DSP-Konstante ohne Schreiber ist richtig so. |
| `factory-board.py` | **Sobald ein Factory-Job läuft oder eine Sitzung nach einer Verdichtung weiterarbeitet** — druckt aus `scratchpads/factory/*/board.json` eine Spalte je Stufe (Spec · Build · Review · Approve · Needs human · Done · Dropped), `--open` nur die offenen — dazu jeden fertigen Job, dessen `deviceOpen` noch eine Geräte-Prüfung ohne `verified`-Datum trägt oder dessen `scopeOpen` eine sensible Datei außerhalb seines Scopes ohne `reviewedBy` führt. Ein `board.json`, das kein Objekt ist, eine unbekannte Stufe, eine `id` ungleich dem Ordnernamen, ein `deviceOpen` oder `scopeOpen`, das keine Liste von Objekten ist, ein `verified`, das kein JJJJ-MM-TT ist, oder ein `reviewedBy`, das weder einen anderen FERTIGEN Job noch `founder JJJJ-MM-TT` nennt, wird gemeldet (Exit 1), nicht erraten — jeder Wert ganz gelesen, ein angehängter Zeilenumbruch ist kein Datum. `--selftest` nach jedem Anfassen, `--mutate` legt jede Zeile der eigenen Mutationstabelle an und verlangt, dass der Selbsttest rot wird. Skill: `.claude/skills/factory/SKILL.md`. |
| `factory-review-selftest.py` | **Nach jedem Anfassen von `.claude/workflows/echoel-factory-review.js`** — der Workflow ist JavaScript, das nur der Harness ausführt, also führt ihn keine CI je aus. Fährt seine Entscheidungslogik unter Node mit Attrappen-Agenten: jedes falsche oder fehlende Argument `INVALID` (`criteria` und `founderAssumptions` Pflicht, `since` nicht in Runde 1, `recount` nur Boolean), die drei Pflicht-Linsen als Boden, der Scope aus den ungefilterten `changedFiles` der Linsen (alle leer oder nichts unter `paths` = `INVALID`, eine leer oder ohne Liste = `RERUN`, ein gequoteter Name wird erst entquotet, nur ein danach LEERER Eintrag fällt weg, ein C0-Zeichen im Namen = `RERUN` und nie ein Scope-`INVALID` (liegt keiner unter `paths`, vermerkt der Grund `scope: none`), ein C1-, unsichtbares, Trenn-, Bidi- oder Nicht-ASCII-Leerzeichen oder Rand-Leerraum, auch ein Name nur aus Leerraum — Git druckt sie roh und füllt nichts auf — = `RERUN`, wenn nicht jede Linse es meldet, `ESCALATE`, wenn alle es melden; an der Grenze, neben einer Sperr-Änderung oder einem versteckten Namen aller Linsen wird daraus ein Vermerk), eine Änderung an `.claude/settings.json`, `.claude/settings.local.json` (mit der Token-Notiz im Grund), `.mcp.json` oder `.claude/hooks/` eskaliert immer, verglichen auf dem GEFALTETEN Namen (versteckte Zeichen und Rand-Leerraum weg, NFKC, klein — jede Schreibweise, die auf einem APFS-/HFS+-Volume die Datei ist, nicht NTFS-Aliasse und nicht ß→ss; ein nur gefaltet passender Name heißt im Grund „folds to it“; ebenso Prüfer und `SENSITIVE`) — vor jeder Namens-Rückfrage, und neben der Grenze mit jedem Teil des Grundes —, eine Änderung am Prüfer selbst (der Workflow, `.claude/agents/`) endet nie in APPROVE, die drei Zahlen des PM müssen zur eigenen Zählung des Approvers passen (sonst `RERUN`, mit `recount: true` ESCALATE), die Grenze, eine Sperr-Änderung und ein ESCALATE oder eine Founder-Frage des Approvers eskalieren VOR jeder Zähl-Rückfrage, die Abnahme wird gezählt (jede Nummer 1..criteria genau einmal und jede `[FOUNDER]`-Annahme), `device` nur, wenn PM-Liste UND Approver-Etikett es sagen, ein nummeriertes Kriterium mit `founder`-Etikett ist nie ein Code-Beleg (ohne datierten Beleg ESCALATE), ein `founder`-Eintrag braucht einen datierten Beleg, ESCALATE wird nie herabgestuft — und die Prompts der Attrappen (Klausel zuerst, `paths` an jedem Diff, Dateiliste mit `core.quotePath=false` und `--no-renames`, Linsen und Approver auf `CLAUDE.md`/`.claude/rules/` hingewiesen, jeder liest die Spec am Kopf-SHA, die Linsen mit dem Diff bis zum schließenden Backtick, der Approver zählt sie ZUERST — keine Zahl des PM im Prompt, `board.json` und `reviews/` nicht in seinem Diff —, liest Sperrliste, Job und die eingetragene Basis ab der Job-Basis, alles von den Linsen ASCII auf einer Zeile und nicht schließbar, jeder Dateiname außerhalb des Blocks als JSON-String). `--mutate` legt jede Zeile der Mutationstabelle an eine Kopie und verlangt einen roten Fall; eine veraltete Zeile ist ein Fehler. Exit 2 = kein `node` oder der Workflow lädt nicht — dann wurde NICHTS geprüft. |

## C — GATE-LESER: wenn CI rot ist oder man ihr nicht glaubt

| Werkzeug | Wann |
|---|---|
| `gh-run-status.py <datei>` | Wenn ein `mcp__github__actions_*`-Dump ins Token-Limit läuft und in eine Datei geschrieben wurde. Eine Zeile je Lauf. ⚠️ Für den bloßen Status eines Laufs ist die UNAUTHENTIFIZIERTE `api.github.com`-Route billiger — öffentliches Repo, kein Token. |
| `gh-test-verdict.py <datei>` | Wenn ein Job-Log gelesen werden muss. Druckt Build-Verdikt plus fehlgeschlagene UND übersprungene Tests namentlich (ein Skip ist kein Pass, #806). **Erst die `WINDOW`-Zeile lesen, bevor man ein Grün zitiert** (#807). |
| `gh-xcresult-verdict.py <run-id>` | **Bevor man „die Tests sind grün" sagt — und immer, wenn `gh-test-verdict.py` nichts findet.** Das Job-Log ist `tail -200` (#807); das Artefakt `test-results-ios-*` ist der GANZE Lauf. Lädt es mit `gh`, nennt jeden roten, übersprungenen und FEHLENDEN Test (am Commit deklariert, ohne Ergebnis) mit Datei:Zeile und Meldung. `--sha <commit>` sucht den Lauf, `--names` gibt eine Zeile je Test für ein `diff` zweier Läufe („war das schon vor meiner Scheibe rot?"). Braucht zstd: Python ≥ 3.14 oder das gehashte `zstandard` aus `requirements-pipeline.txt`. Exit 2 = Instrument fehlt, keine Aussage über das Repo. `--selftest` nach jedem Anfassen. Am 2026-11-01 fand es 30 Rote, die kein Merge gesehen hatte (W-RED). |
| `doctor.py --section A\|B\|C\|D\|E\|F` | Bevor man „die Gates sind grün" als Beleg nimmt, und nach jeder Feature-Löschung. **Sektionsweise fahren** — der Gesamtlauf ist schon einmal im 2-Minuten-Timeout stumm gestorben. Exit 2 heißt INSTRUMENT UNAVAILABLE, also KEINE Aussage über das Repo. |

## D — DEPLOY UND PROJEKT: founder-nah, selten, nie blind

| Werkzeug | Wann |
|---|---|
| `preflight-check.sh` | Vor einem TestFlight-Deploy, auf dem Mac. |
| `check-testflight.sh` | Lokaler Helfer zum Diagnostizieren des TestFlight-Workflows; liest den Token aus `.claude/settings.local.json` (gitignored). ⚠️ Diese Datei existiert in einer Web-Sitzung NICHT. |
| `check-infoplist.sh` | Nach `xcodegen generate` — die Plist bleibt vollständig und wahr. Sie selbst ist founder-gated: berichten, nicht editieren. |
| `install-hooks.sh` · `build-guard.sh` | Einrichtung auf dem Mac — das Xcode-Projekt entsteht mit `xcodegen generate --spec project.yml` (README.md §Build). `build-guard.sh` hängt als pre-push-Hook. |
| `asc-build-state.rb` | Läuft in `studio-testflight.yml`: `auth` meldet sich vor dem Signieren einmal bei App Store Connect an, `wait <build> <version>` wartet nach dem Upload, bis Apple den Build als VALID, INVALID oder FAILED verarbeitet hat. Liest den Schlüssel nur aus der Umgebung und druckt ihn nie. |
| `export-studio-libraries.py` | Erzeugt aus einem Git-Stand die eigenständigen MIT-Swift-Pakete für Körpersignale und Bühnenprotokolle mit Tests und Beispielclient. |
| `export-studio-aaf.py` | Desktop, optional: `pack <Stems-Ordner> <datei.aaf>` legt einen Ordner aus „Export Stems“ (gleich lange 48-kHz/24-bit-Stereo-WAVs) als eigenständiges AAF mit Markern ab, `unpack` holt ihn zurück. Braucht `pyaaf2` in einer eigenen virtuellen Umgebung; die App selbst hängt nicht daran. Test in `scripts/tests/`. |
| `export-studio-hap.py` | Desktop, optional: wandelt ein lokales Bühnenvideo in Hap oder Hap Alpha (`.mov`) für Medienserver; braucht `ffmpeg`/`ffprobe` auf dem Rechner, liest nur lokale Dateien und überschreibt nichts. |
| `asc-beta.rb` | Nach einem VALID-Build: `distribute <build> <version> <Gruppe> EchoelStudio/RELEASE` setzt „What to Test“, lässt die Tester benachrichtigen, legt den Build in die Gruppe des öffentlichen Links und reicht ihn zur Beta App Review ein. `feedback [Tage]` druckt Screenshot- und Absturz-Feedback samt Crash-Log als Markdown, ohne Namen und E-Mail der Tester. `platforms <build> <version>` liest nur: je Gerät (iPhone + iPad, Mac mit Apple silicon, Apple Vision Pro), ob eine Testergruppe den Build anbietet, als Tabelle in der Step-Summary; Exit 0 alle, 1 eines nicht, 2 offen, 3 Fehler; Offline-Prüfungen mit `ruby scripts/asc_platforms.rb --selftest` und dem Ruby-Test in `scripts/tests/` (dort per `ruby` aufrufen). Der Bericht läuft nach dem Upload oder separat mit denselben ASC-Zugangsdaten. Er liest explizite Build-Zuordnungen und den automatischen Zugriff interner Gruppen. Unvollständige Antworten sind in der Tabelle gekennzeichnet. |
| `asc-store-state.rb` | Liest den Store-Eintrag in App Store Connect und ändert nichts (nur GET): Versionen und ihr Zustand, je Sprache welche Felder gefüllt sind und ob sie `fastlane/metadata` gleichen, Prüfnotiz ja/nein, die Antworten der Altersfreigabe samt unbeantworteter Fragen, Kategorie, ob der eine Kauf existiert, die Dienste der genannten Kennungen neben den Entitlements. Druckt nie Kontaktdaten, Notiztext, Tester oder ungefragte Kennungen. `--selftest` ohne Schlüssel und Netz. Noch nie gegen App Store Connect gelaufen: kein Workflow ruft es auf (Stand 2026-11-18). |

## E — MEDIEN UND INHALT: Pipeline, nie in `Sources/`

| Werkzeug | Wann |
|---|---|
| `analyze-youtube.py` | Ein YouTube-Link soll durch das Inspirations-Tor (`echoelmusic-intern:vision-gate`). Holt Metadaten + Transkript. |
| `token-check.py` | **Nach jeder Änderung an einer Farbe, einem Radius, einem Abstand, einer Bewegungszeit oder einer Schrift — auf der Website ODER in `EchoelStudio/Plugins/Shared/EchoelBrand.swift`.** Die eine Quelle ist `EchoelBrand.swift`; das Werkzeug hält jede Kopie dagegen: `docs/shared.css`, die drei Seiten mit eigenem `:root` (`index.html`, `earlier-app.html`, `one-clock.html`), die Hochkontrast-Regel Zwilling für Zwilling, die Farbsets der App, `manifest.json`, die SVG-Marken und beide Schriftsätze. `--selftest` nach jedem Anfassen. ⚠️ Schriftgrößen sieht es nicht (px gegen Textstile), ebenso wenig das App-Icon; Ausgang 2 heißt „konnte nicht lesen, was es prüfen soll“ und ist ein Befund, kein Durchlauf. |
| `render-og-cover.py` | `docs/og-image.svg` hat sich geändert — die PNG-Sozialkarte neu rendern. ⛔ #1312: diese Karte hat AUv3 als PIXEL behauptet, in jeder Link-Vorschau, und stand in keinem Text-Scan. |
| `beta_platforms.py` | `docs/beta-platforms.json` oder die Geräte-Tabelle in `docs/beta.html` hat sich geändert — `--write` schreibt die Tabelle neu, ohne Schalter prüft es Seite gegen Quelle (Exit 1 bei Abweichung). Lehnt einen Status ab, den die drei Tore nicht tragen: offen für alle nur mit Build bei Testern, Geräte-Abnahme und Freigabe auf YES, je mit einem Beleg von mindestens drei Wörtern; geschlossene Beta nur mit Build bei Testern. Die Wortliste gegen „offen“-Formulierungen ist ein Stolperdraht, kein Beweis. Läuft in keinem Workflow. `--selftest` ohne Netz. |
| `learn-intake.py` | **Der Founder reicht Feedback eines ANDEREN Modells weiter** (ChatGPT, Astra/Gemini, Perplexity, ein Forum) — `python3 -I scripts/learn-intake.py <datei> --source=<modell>`, BEVOR irgendetwas daraus gelesen wird wie eine Anweisung: unsichtbare Zeichen, URLs (gelistet, nie geöffnet), Blobs, befehls- und anweisungsförmige Zeilen, dann die nummerierte Behauptungsliste mit dem Messbefehl je Zeile. `--tally` zieht die Quellen-Bilanz aus `echoelmusic-intern/inspiration.csv`. Skill: `.claude/skills/learn-mode/SKILL.md`. |

---

⚠️ **Wer ein Werkzeug hinzufügt, trägt es hier ein — `TheToolboxHasAnIndexTests` wird sonst
rot.** Der Wächter verbietet das neue Werkzeug NICHT (#364); er verlangt die Zeile, die
sagt, wann man es holt. Ein Werkzeug, das niemand findet, ist teurer als keines: es sieht
aus wie erledigte Arbeit und wird trotzdem noch einmal getippt.


## D — OPTIONAL: EXTERNAL MODEL AUDIT

| Werkzeug | Wann |
|---|---|
| `anthropic-review.py` | **Nur für bewusst ausgewählte, getrackte öffentliche Quelldateien**, nachdem eine unabhängige Anthropic-Code-Gegenlesung angefordert wurde. Standard: Dry-Run ohne Netzwerk, nur lokale Dateihashes; `--selftest` prüft Pfad-, Credential- und Fundstellenregeln. `--execute` löst genau einen kostenpflichtigen Anthropic-Messages-API-Aufruf aus, sofern `ANTHROPIC_API_KEY` in der lokalen Umgebung gesetzt ist. Ergebnis ist eine **Fragenliste**, kein bestandener CI-/Gerätetest. Scope und offene Befunde: `docs/research/ANTHROPIC_FULL_SPECTRUM_REVIEW_2026-12-08.md`. |
