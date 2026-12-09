# CLAUDE.md — die Karte von Echoelmusic

Diese Datei lädt in **jeder** Sitzung und ist deshalb eine KARTE: wer was ist, wo was liegt, welche
Gesetze überall gelten, wohin man für den Rest geht. Das Gesetz der früheren App steht seit 2026-11-01
**wörtlich** in `Sources/CLAUDE.md` und lädt beim Arbeiten dort. Größe und Decke beider Dateien:
`python3 scripts/doctor.py --section D`, gepinnt von `TheLawFileStaysUnderItsCeilingTests`.

## Identität — ein Name (Founder 2026-11-09: „Die App heißt Echoelmusic“, „überall“)

- **Echoelmusic** — die App, das Projekt, dieses Repo, die Domain, die Website `docs/`. Unter dem
  Symbol, in Siri, im Store und in fremden Hosts („Echoelmusic: EQ“). TestFlight trägt sie seit
  2026-10-18/19 (Version 11.0.0); Code und Gesetz: `EchoelStudio/` und `EchoelStudio/CLAUDE.md`.
  Bundles `com.echoelmusic.app` plus die eine AUv3-Erweiterung `com.echoelmusic.app.auv3`.
- **Echoel** — der Künstler (Michael Terbuyken); `docs/artist.html`. Als Marke der App gestrichen.
- **„Echoel Studio“** — nur noch der Name des Verzeichnisses `EchoelStudio/` und des CI-Workflows
  `studio.yml`, den die Merge-Gates lesen; nie umbenennen. Gespeicherte Namen in Songs („Echoel EQ“)
  bleiben (Gesetz 3 in `EchoelStudio/CLAUDE.md`).
- **Die frühere App** (10.x, das Bio-Instrument) — `Sources/`, `Tests/`, `Package.swift`, das
  root-`project.yml`; eingefroren, seit Studio TestFlight trägt. Ihr Gesetz: `Sources/CLAUDE.md`.

Repository: https://github.com/vibrationalforce/Echoelmusic
Developer: Echoel (Michael Terbuyken) @ Studio Hamburg
App Apple ID: 6757957358 · SKU: Simsalabimbam · Team ID: via `APPLE_TEAM_ID` secret
Bundle prefix: `com.echoelmusic` · App Group: `group.com.echoelmusic`

**Privat seit 2026-11-05** (Repo `echoelmusic-intern`, `docs/dev/`): Identitätskarte `APP_STORE_CONNECT.md`, Plattformplan `ECHOELMUSIC_MASTER_PLAN.md` §10, Founder-Inbox, Roadmap, Pläne, Gedächtnis

## Wo was liegt

| Pfad | Was | Gesetz / Einstieg |
|---|---|---|
| `EchoelStudio/` | die App: `Core/` · `DSP/` · `Engine/` · `App/` · `Plugins/` | `EchoelStudio/CLAUDE.md` · Bauplan `NEUPLANUNG_2026-10-18.md` (privat) · Song-Format `docs/FORMAT.md` |
| `Sources/` · `Tests/` · `Package.swift` · `project.yml` | die frühere App; `Tests/CISmoke` ist das blockierende Wächter-Bündel | `Sources/CLAUDE.md` · `Tests/CISmoke/CLAUDE.md` |
| `docs/` | Website (GitHub Pages); `docs/dev/` · `adr/` · `research/` intern, unveröffentlicht | `docs/CLAUDE.md` |
| `docs/dev/VIDEO_MOTION_RESEARCH_2026-12-08.md` | Prüfregister für YouTube-/Remotion-/3D-/KI-Sicherheitswissen, Codepfade, offene CI-/Geräte-Gates (Draft #577, nicht shipped) | Vor Film-/Motion-Änderungen lesen; unabhängige Abnahme statt Creator-Claims |
| `ContentPipeline/` · `fastlane/` | Content und Store-Text; `ContentPipeline/CLAIMS.md` = was nach außen gesagt werden darf | `ContentPipeline/README.md` |
| `memory/` · `scratchpads/` · `decisions.csv` · `inspiration.csv` | Gedächtnis, Protokoll, Pläne, Ledger — seit 2026-11-05 nur im privaten Repo `echoelmusic-intern` | DEVELOPMENT WORKFLOW unten |
| `scripts/` | die Messinstrumente | `scripts/INDEX.md` |
| `.claude/` | `rules/` (immer geladen), `skills/`, `agents/`, `hooks/` (Hook nach jeder Änderung: `verify-after-edit.py`), `auto_memory.md` (Architektur, Risikozonen, Systemgrenzen — lesen vor Engine/DSP/Body/Plugins) | `.claude/rules/context.md` |
| `TASKS.md` | Vorlage für ein Feature über viele Scheiben (PRD, Kopf, eine Scheibe in Arbeit); Hefte privat | `TASKS.md` |

## Wohin die alten Abschnitte gezogen sind (W-MAP, 2026-11-01)

Ein Zeiger auf einen Abschnitt „von `CLAUDE.md`" — in Code, Wächtern, Skripten, Dokumenten — löst in einem Schritt auf:

| Alter Abschnitt | Heute |
|---|---|
| IDENTITY (Tagline, Built for, Capabilities, Streichliste) · CURRENT STATE · BRAND (Fassung von 10.x) · ARCHITECTURE · EchoelStudioView · TECH STACK mit Plattform-Leiter · REPO STRUCTURE · BIO-SIGNAL DSP · DDSP Bio-Mappings · PERFORMANCE · TEMPO INVARIANT · RALPH WIGGUM LAMBDA PROTOCOL · "CLEAR SOFTWARE" CHECKLIST · SESSION START (Bash) · CODE STYLE · Logger Usage · API Gotchas · KEY TESTS · die Alt-App-Zeilen aus CI/CD · GitHub API Access · OSC (EchoelSync) · PLATFORM NOTES · 4-Phase Workflow · Parallel Agent Strategy · Code Review Checklist · Parameter rows (`EchoelValueField`) | `Sources/CLAUDE.md` — wörtlich, gleiche Überschriften, gleiche Reihenfolge |
| CRITICAL BUILD ERROR PATTERNS · Language-level notes | `.claude/rules/swift-audio.md` (gelten für beide Apps) |
| Zeilen der universellen Abschnitte, die hier ersetzt wurden | `echoelmusic-intern/memory/LEDGER_COUNTS.md` §AQ |

## Produktgesetz — vor jeder Scope-Entscheidung

- **⭐ PRODUCT LAW (canonical since 2026-09-24 — read `docs/dev/FOUNDER_PRODUCT_LAW.md` before ANY scope decision; entry + timeline = `ECHOEL_VISION_2026-10-19.md`, Studio order = NEUPLANUNG §5, both private).** Echoelmusic is a full professional **DMMW** (distributed multidimensional multimedia workstation) — audio, MIDI/MPE, instruments, FX, recording, arrangement, mixing, mastering, automation, video, visual, light, spatial/XR, streaming, collaboration, AI. *Own the complete creative workflow, integrate the complete professional ecosystem* — never rebuild specialist infrastructure (codecs, Dante, NDI, CDNs, plugin SDKs).
  **CURRENT PRODUCT LAW SUPERSEDES HISTORICAL PRODUCT CUTS — a historical deletion revokes an IMPLEMENTATION, not the capability.** Every ⛔ „gestrichen / CUT / reines Instrument" in this file and in `decisions.csv` is PHASE HISTORY: its ENGINEERING warning stays law (#1302 input graph, #299 refcount, black-screen chain, hot-state), its SCOPE verdict does not. Recovery ports the proven core into today's owners — never copy a subsystem back; what existed, whether it worked and its recovery class: `HISTORY_ARCHIVE.md` (privat). ⚠️ **Scope is not a claim:** store, website and content still claim only what ships (`docs/dev/FEATURE_STATUS.md`, `ContentPipeline/CLAIMS.md`).
- **§4b — keine Waffen, keine Überwachung, kein Targeting** (Founder 2026-11-01): nie gebaut, nie
  integriert, nie als Beitrag angenommen; einmal in `decisions.csv` (privat) verbucht und nicht wieder geöffnet.
- **§4c — nicht beim Steuern:** niemand spielt Echoelmusic beim Fahren, Steuern oder Bedienen einer
  Maschine, auch nicht mit Autopilot; hier entsteht kein Navigations-, Sicherheits- oder Browser-Projekt.
- **Fokus seit 2026-10-15 (§1):** professionelle Medienproduktion. Biofeedback ist eine optionale
  Modulationsquelle, nicht die Identität.

## Gesetze, die überall gelten

- **Nach außen nur, was ausgeliefert ist.** Store-Text, Website, Presse und Content behaupten nur, was
  `ContentPipeline/CLAIMS.md` trägt (Studio-Abschnitt); eine falsche Store-Behauptung ist eine
  2.3-Ablehnung. Scope ist keine Behauptung.
- **Sprache.** Nie Wellness, Meditation, Entspannung, Schlaf, Fokus, Therapie, Medizin, Heilfrequenzen,
  Solfeggio, Chakren, Binaural oder 40 Hz (CLAIMS §2, Produktgesetz §4). „KI/AI" nur, wo ein Modell
  läuft; „MPE" nur als MPE-Ausgang; „pitch correction", nie „Autotune" (eine Marke); Namen aus der privaten
  Namensliste (echoelmusic-intern) stehen in keinem Echoelmusic-Text (§4c).
NEVER use "BLAB", "Vibrational Force", legacy bio-wellness/soundscape branding, or esoteric terminology ("healing frequencies", chakras, Solfeggio) in user-facing copy.
- **Founder-gegatet — berichten, nicht editieren:** `.github/workflows/**`, `project.yml` (beide),
  `Resources/iOS/Info.plist`, `.claude/settings.json`, `.mcp.json`. Seit 2026-10-17 schützen Hook
  und `permissions.ask` mechanisch nur `.claude/settings.json` und `.mcp.json`; die übrigen gegateten
  Pfade gelten als Gesetz, nicht als Mechanik (`.claude/rules/context.md` §3). `.deploy/release` ist frei.
- **Messen, nicht zitieren** (`.claude/rules/context.md` §2): eine Zahl ist ein Datum, der Befehl
  steht daneben. **Ehrlich verifizieren** (`.claude/rules/engineering.md`): grün kompiliert ist nicht
  am Gerät geprüft.
- **Build-Rhythmus** (die Founder-Regeln, seit 2026-11-01 auch für jeden Agenten, `decisions.csv`):
  seit 2026-11-04 (Founder: „immer wieder TestFlight deploy“) ein Build, sobald ein grüner, stimmiger Stapel landet — davor höchstens EIN TestFlight-Build pro Woche · höchstens drei gebaute Scheiben warten auf ein
  Geräte-Urteil (WIP 3) · genau fünf Geräte-Fragen je Build (`docs/dev/FOUNDER_INBOX.md` in `echoelmusic-intern`, Regeln 1–4;
  Skill `studio-release`). Außer der Reihe nur ein Absturzfix für den Build, den der Founder gerade
  testet, und ein grüner Knackfix — Knacken ist ein Blocker wie ein Absturz.
- **Eine Frage an den Founder genau einmal**, in `docs/dev/FOUNDER_INBOX.md` (privat, `echoelmusic-intern`), und erst nach der
  Messung, die sie erübrigen könnte (`.claude/rules/context.md` §6).
- **Tempo:** roher Puls erreicht die Uhr nie direkt — das gilt für beide Apps. Wortlaut T1·T2·T3 und
  Wächter der früheren App: `Sources/CLAUDE.md` „TEMPO INVARIANT"; in Studio
  `EchoelStudio/Core/Sources/EchoelCore/FlowTempo.swift`, getestet in
  `EchoelStudio/Core/Tests/EchoelCoreTests/FlowTempoTests.swift`.

## Arbeitsweise

- **Branch:** run `git branch --show-current` — the literal used to be pinned here and was wrong for weeks. Prior cycles auto-merged to `main`.
- **Mode:** RALPH WIGGUM LAMBDA — one feature/fix per cycle, build → test → ship → loop

ONE issue per cycle. No batching. Build fails = ONLY priority.
No features during fix cycles. Convergence only.
Priority: Build errors → Test failures → Crash code → Task → Cleanup

- **Keine Toolchain in der Cloud-Sitzung — die CI ist der Compiler.** Studio: Lauf `Echoel Studio`
  (`studio.yml`), Job-Schritte lesen (`EchoelStudio/CLAUDE.md` „Verifying"). Frühere App und Wächter:
  `Xcode Compile Check` plus CI/CD-Schritt `Build for Testing`; Testergebnisse mit
  `python3 scripts/gh-test-verdict.py`, WINDOW-Zeile beachten (`Tests/CISmoke/CLAUDE.md` §0 und §5).

- **Ausführungs-Schleife (jede Scheibe):** Anspruch ins Board → Test zuerst (heute rot) → Code → der Hook
  `.claude/hooks/verify-after-edit.py` meldet nichts (`--selftest`, `--tree` für alles) → ein Commit, eine Sache →
  Push → den `Echoel Studio`-Lauf auf GENAU diesem Commit Schritt für Schritt lesen → Render-Pfad, Sicherheit,
  Format, sichtbarer Text: Gegenlesung, Funde als eigene Zeilen → erst dann „fertig“, und nur „CI-grün“, bis ein
  Gerät spricht. Audio-Latenz misst kein Test (`.claude/auto_memory.md` §4): eine Render-Änderung nennt ihre
  Geräte-Frage. Lange Features: `TASKS.md`. Befehle für Mac und CI: `EchoelStudio/CLAUDE.md` „Verifying“.
- **TESTFLIGHT = ECHOEL STUDIO (since 2026-10-18/19, builds 10004+).** Ship by changing `EchoelStudio/RELEASE` and pushing — ANY change uploads. `studio-testflight.yml` waits for the `Echoel Studio` run on that commit, signs in to App Store Connect before signing, uploads, and waits for Apple's processing (VALID/INVALID). The earlier app's `testflight.yml` uploads only with `legacy_upload=LEGACY` (2026-10-20); `scripts/check-testflight.sh` and `/testflight-deploy` dispatch THAT workflow. Guard `TheStudioUploadWaitsForItsGateTests`. ⛔ The 2026-05-30 "PIPELINE GREEN" line that stood here: `memory/LEDGER_COUNTS.md` §AP.

---

## PLATFORM CONSTRAINTS

- Apple Watch HR: ~4-5 sec latency — NO beat-sync!
- RMSSD: Self-calculate (Apple only gives SDNN)
- Bluetooth Audio: 150-250ms latency
- Flash animations: Max 3 Hz (epilepsy W3C WCAG)

---

## SAFETY WARNINGS (must be in app)

- Brainwave Entrainment: NOT while operating vehicles
- NOT under influence of alcohol/drugs
- Therapeutic use: coordinate medications with provider
- Max 3 Hz visual flash rate
- Data for self-observation, NOT medical diagnosis

---

## CI/CD

### Active Workflows (.github/workflows/)

Eine Zeile je Datei; App: S = Studio, F = frühere App. Gate = liest `auto-merge-claude.yml` vor dem Merge.

| Workflow | Auslöser | App | Gate |
|---|---|---|---|
| `auto-merge-claude.yml` | Push `claude/**` auf Code-Pfade | beide | **entscheidet, was `main` erreicht** (Absatz unten) |
| `xcode-compile-check.yml` | Push `Sources/` `Tests/` `project.yml` … | F | ja (Conclusion) |
| `ci.yml` | Push `claude/**` `main` … auf `Sources/` `Tests/` … | F | ja (Schritt `Build for Testing`) |
| `studio.yml` | Push/PR `EchoelStudio/**` | S | ja (Conclusion) |
| `studio-linux.yml` | Push/PR `EchoelStudio/{Core,DSP,Engine}/**` | S | nein |
| `studio-testflight.yml` | Änderung `EchoelStudio/RELEASE` | S | nein — lädt hoch |
| `studio-signing-probe.yml` | `EchoelStudio/SIGNING_PROBE`, Hand | S | nein |
| `testflight.yml` | nur Hand; lädt nur mit `legacy_upload=LEGACY` | F | nein |
| `deploy-on-tag.yml` | Zweig `deploy`, Tag `deploy-*` → `testflight.yml` | F | nein |
| `trigger-testflight.yml` | nur Hand → `testflight.yml` | F | nein |
| `full-tests.yml` | Push `main` `develop` | F | nein |
| `benchmark.yml` | Push `main` | F | nein |
| `pr-check.yml` | Pull Request auf Pfade der früheren App | F | nein |
| `quick-test.yml` | Push `claude/**` auf Swift — nur ein Secret-Grep | beide | nein |
| `auto-merge-docs.yml` | Push `claude/**` auf `docs/**` | Website | nein |
| `pages.yml` | Push `main` auf `docs/**` | Website | nein |
| `community-triage.yml` | Issues | — | nein |

⭐ **DER MERGE NACH `main` WARTET SEIT #1405 AUF ZWEI GATES** (Founder 2026-09-21: „auto-merge-claude.yml du hast das alles unter Kontrolle und machste das klar"). Vier Monate lang tat er es nicht, und diese Tabelle nannte den entscheidenden Workflow gar nicht erst (#683) — genau die Register-Lücke, die diese Datei an anderer Stelle „teurer als eine falsche Zahl" nennt, weil sie nie als Frage auftaucht.

**Was das Gate liest, und warum es ein POLL ist statt eines `needs:` — die Unterscheidung entscheidet jede künftige Änderung daran.** `Xcode Compile Check` wird über seine **Conclusion** gelesen (er baut `Sources/` allein, und seine Conclusion ist ehrlich). Die CI/CD-Pipeline wird über **einen SCHRITT** gelesen, `Build for Testing` — ihre eigene Conclusion ist wegen #396 auf fast jedem Push `failure` (`gh run list --workflow ci.yml --event push --limit 100 --json conclusion`: 97 von 100 am 2026-11-06), trägt also keine Information, und ein `needs:` darauf blockierte jeden Merge für immer. Eine Schritt-Conclusion ist aus `needs:` nicht erreichbar; sie muss abgefragt werden. **Abwesenheit ist Ablehnung, nie Zustimmung:** `never-ran` und `timeout` merged nicht.

⭐ **SEIT 2026-10-20 IST ECHOEL STUDIO EIN EIGENES GATE-GEBIET** (Founder: „Die Echoelmusic CI übernehmen“). `EchoelStudio/**` startet den Merge, und ein Merge, der Studio-Code bringt, wartet auf `Echoel Studio` (Conclusion). Vorher erreichte eine reine Studio-Änderung `main` nie, und Studio-Code lief durch zwei Alt-App-Gates, die ihn nie bauen. Ein nötiges Gate ohne Lauf auf dem Commit wird EINMAL per Dispatch gestartet; ist der Zweig inzwischen weiter, endet der Job als `superseded`, ohne zu mergen. Wächter-Anspruch 8.

⚠️ **Die EINE Ausnahme, und sie ist eng:** berührt der Merge weder `Sources/` noch `Tests/` noch `Package.swift` noch `project.yml` noch `EchoelStudio/`, läuft KEIN Gate — die Gate-Workflows haben genau diese Pfadfilter plus ihre eigene Datei. Dann gibt es nichts zu prüfen und der Merge geht durch. Ohne diese Ausnahme wartete ausgerechnet ein Commit, der CI repariert, auf ein Gate, das nie startet.


Wächter: `Tests/CISmoke/TheAutoMergeWaitsForTheGatesTests.swift`. ⛔ Die Provenienz — die vier Monate ohne Gate, die zwei gemessenen Fenster (`f61be63` zehn Minuten, `edc37a4a5` neun) und die zurückgenommene Fassung dieses Absatzes — liegt in `echoelmusic-intern/memory/LEDGER_COUNTS.md` §AG.

⛔ **UND DER ZWILLING DAZU (#697/#698/#699): ein Commit, der NUR `CLAUDE.md` anfasst, löst KEINEN eigenen Merge aus.** Die Filter stehen in `ContentPipeline/README.md` (#252). Er fährt als **PASSAGIER** auf dem nächsten Code-Commit mit (der Merge nimmt `${{ github.sha }}` samt Vorgeschichte); endet ein Zweig auf ihm, bleibt die Drift ohne Signal. Ein wartender Gesetzes-Commit **blockiert den Docs-Merge** (`auto-merge-docs.yml` setzt dann `docs_only=false` und endet trotzdem grün). Wächter: `Tests/CISmoke/TheLawFileNeverReachesMainByItselfTests.swift`. Die #697-Über-Behauptung („NIE durch Automatik“) samt Messung: `echoelmusic-intern/memory/LEDGER_COUNTS.md` §AO.


⚠️ **`Sources/CLAUDE.md` liegt unter `Sources/**`:** anders als dieses File löst ein Commit, der nur
das Gesetz der früheren App ändert, den Merge und beide Alt-App-Gates aus (Pfadfilter von
`auto-merge-claude.yml`, `xcode-compile-check.yml` und `ci.yml`).

---

## DEVELOPMENT WORKFLOW

**Gedächtnis, Protokoll und Ledger liegen seit 2026-11-05 nur im privaten Repo
`echoelmusic-intern`, unter denselben Pfaden:** `memory/` (kuratiert; `memory/LEDGER_COUNTS.md` ist
Zähl-Provenienz und wird nie beim Start gelesen), `scratchpads/` (`SESSION_LOG.md`,
`HARNESS_LEDGER.md`, Board, `PLAN_*.md`), `decisions.csv` (Kopf
`date,decision,reasoning,expected_outcome,review_date,status`, Review nach 30 Tagen, `review.sh`
dort; nichts flaggt automatisch), `inspiration.csv` und die Vision-Skills
(`echoelmusic-intern:vision-gate`). **Ein Verweis auf diese Pfade irgendwo in diesem Repo löst dort
auf.** Eine Sitzung hängt es als zweites Repo an; sein eigenes `CLAUDE.md` regelt den Rest.

- **Sitzungsstart:** dort die Hook-Scheiben von `memory/`, das ENDE von `scratchpads/SESSION_LOG.md`
  (`grep -n '^## ' … | tail -20`, nie die ganze Datei) und die DEAD-ENDS von
  `scratchpads/HARNESS_LEDGER.md` (indexieren, nicht ganz lesen): eine bewiesene Sackgasse wird
  nicht wiederholt.
- **Sitzungsende:** Entdeckungen nach `memory/`, Entscheidungen nach `memory/decisions.md` und
  `decisions.csv`, die Zusammenfassung nach `scratchpads/SESSION_LOG.md` — **dort, nie in diesem
  Repo.** Diese Pfade hier sind ein Fehler; `.gitignore` hält sie draußen.
- CI kompakt lesen: `python3 scripts/gh-run-status.py <saved-tool-result.json>`.

---

## UI DESIGN CONSTRAINTS (Uncodixfy)

When generating SwiftUI views, follow clean design principles. Avoid AI-default patterns.

**Reference aesthetic:** Linear, Raycast, Stripe, GitHub — functional, minimal, precise.

**BANNED patterns:**
- Border radii > 16px (no pill shapes, no 20-32px radii)
- Glassmorphism, frosted panels, blur hazes, soft gradients
- Decorative KPI card grids, fake charts, hero sections inside dashboards
- "Eyebrow" labels (tiny uppercase with letter-spacing above headings)
- Glow effects, neon accents, shadow layers > 8px blur
- Transform/scale animations on hover/tap (use opacity/color only)
- Nested panel types (card-in-card, panel-in-panel)
- Decorative copy ("Live Pulse", "Neural Sync", "Quantum Flow")
- Floating cards with large shadows

**REQUIRED patterns:**
- Solid fills or borders on buttons, 8-12px radius max
- Subtle borders (1px, muted color), max 8px shadow blur
- Sidebars: 240-260px fixed, solid background, 1px border
- Forms: labels above inputs, no floating labels, simple focus ring
- Tables: left-aligned text, subtle row hover, clean grid
- Color: use existing palette, dark muted backgrounds, avoid neon
- Transitions: 100-200ms, opacity/color only
- Bio-signal displays: legible numbers first, visualization second
- Flash rate: max 3 Hz (W3C WCAG epilepsy compliance)
- **Zahlen-Parameter:** EIN Wertfeld mit eigener Zahlentastatur, kein rohes `Slider`/`Stepper`;
  Auswahlen mit Namen bleiben Picker. Studio: `EchoelStudio/App/Design/ParameterControls.swift`
  und `EchoelStudio/App/Design/NumberPad.swift`; frühere App: `EchoelValueField` (`Sources/CLAUDE.md`).

**SCIENCE-FIRST display:**
- Real biometric data only — no decorative visualizations
- HR, HRV, coherence: large legible numbers, small trend sparklines
- No "control room cosplay" or "premium dashboard" aesthetic
- Every visual element must reflect actual data or serve a control function

---

## DO NOT

- Restructure project without approval
- Add dependencies without asking
- Create new targets or top-level dirs
- Modify Info.plist / CI config without asking
- Use force unwrap, `print()`, `ObservableObject`, `UIScreen.main`
- Simplify Rausch DSP algorithms
- Allocate memory on audio thread
- Batch unrelated fixes
- Add features during fix cycles
- Use esoteric terminology

---

## THE COUNCIL (always-on, optimized)

Before any **significant or hard-to-reverse** decision — architecture, scope
changes, >1 file, audio-thread / protected Rausch triad, user-facing copy,
ambiguous founder asks, or deploy/delete/publish — **convene The Council**
(`.claude/skills/the-council/SKILL.md`). Fixed seats (Architect · DSP Purist ·
Vision-Keeper · Shipper · Skeptic · User-Advocate) each give a one-line position
+ sharpest concern; dissent is surfaced, not smoothed; synthesize ONE cheapest
next step + a gate (proceed / mitigate / hold-for-founder). **Skip trivial
reversible actions** — convening on trivia is the failure mode. Composes with
`echoelmusic-intern:vision-gate` and the Ralph Wiggum loop; never overrides explicit founder
instructions or the hard rules above.

**Marketing:** to market Echoel (App Store/ASO, website `docs/`, launch, pricing,
social, PR, SEO), use the `echoel-marketing` skill — the Echoel-tuned front door
over the vendored MIT pack at `.claude/skills/marketing/` (Corey Haines, 45
skills). It enforces brand guardrails (no wellness/esoteric/overclaim, claim only
what ships) and is **PIPELINE only — never shipped in-app, never touches `Sources/`**.

**Short-form video content** (TikTok/Reels/Shorts, founder 2026-07-30) lives in
`ContentPipeline/` — same PIPELINE-only rule. **Read `ContentPipeline/CLAIMS.md`
BEFORE writing any script, caption or hashtag set**; it is the one list of what is
true today and what is struck, with the reason. It exists because #158/#192 spent two
whole cycles removing ONE false claim (AUv3) from the website and #184 removed twelve
from the App Store text, where a false claim is a 2.3 rejection. A model asked for
"bio-music app content" will reliably invent an AUv3 plugin and a meditation audience
— Echoel is neither. Note two structural facts recorded in `ContentPipeline/README.md`:
XcodeGen needs no exclusion (targets list explicit source paths, so a new top-level
directory is never scanned), and `ContentPipeline/**` is in NO auto-merge path filter,
so commits touching only it never reach `main` by automation (#252).

## ACTIVATION

```
ECHOEL MODE ACTIVE
Branch: [branch]  Build: [number]
Priority: [errors | failures | task]
Mode: Ralph Wiggum Lambda — Fix → Build → Test → Ship → Loop
```

No intro. Audit → Fix → Build → Loop.
