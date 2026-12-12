# Echoelmusic Browser Studio

Open `index.html` directly from this checkout. The editor and its fonts load locally. Choose a native `.echoel` folder or a ZIP with the song package inside. Rename the song or its tracks, adjust audio gain and stereo pan, mute or solo tracks, and edit the starting tempo. Later tempo-map points and curves keep their values. The supported inputs correspond to the Studio commands for project/track names, track level and pan, mute, solo and initial tempo. Pan ranges from −1 (left) through 0 (centre) to +1 (right). Mixer controls edit the saved song. Reopen the exported copy in a playing Studio host to hear them.

**Export copy** downloads a ZIP containing a new `.echoel` folder. Extract it and open that package in Studio. The original is opened read-only. Where the browser provides a directory handle, the editor rereads the folder automatically before export. With ZIPs or the directory-upload fallback, select the same source again. A changed project, changed media or added or deleted file stops the export and leaves the edits on screen.

The editor supports native format versions 1–7 with an explicit name, tempo and track list. Format-6 files keep their complete spatial-object data and automation, including when only a song or track name is edited. Format-7 files also preserve each note’s pitch-bend offsets and 32-bit values. Future versions and files labelled with a version too old for their spatial or pitch data are refused. All local media the project references must be present. It edits the original UTF-8 JSON at the specific scalar tokens selected in the UI, preserving the remaining text, including unknown fields and large numbers. Files in the song package pass through byte for byte. The ZIP workflow requires a package that fits browser memory. The directory-upload fallback exposes files and their paths; a browser may omit empty directories.

ZIP handling uses [JSZip 3.10.1](https://github.com/Stuk/jszip/tree/v3.10.1). Its bundled license is in `vendor/JSZip-LICENSE.md`. The typeface is the repository's Atkinson Hyperlegible.


To create the standalone offline download from this checkout, run
`python3 EchoelStudio/Web/standalone.py Echoelmusic-Browser-Studio.html`.
The Chromium integration check for native song copies is
`python3 EchoelStudio/Web/Tests/format6_roundtrip.py Song.echoel copy.echoel.zip`.
It accepts a native format-5 package, a spatial format-6 package or a format-7 package with note pitch bends, uses Playwright's installed Chromium
(or `--chromium /path/to/chromium`), verifies the source and downloads an edited copy.

The offline mixer regression opens a narrow browser window, edits pan, mute and solo, checks a source conflict, then saves and reopens the mix. Run it with Playwright in Chromium, Firefox or WebKit:

    python3 EchoelStudio/Web/Tests/mixer_roundtrip.py --browser firefox

Pass `--song Song.echoel --output edited.zip` to check an existing package and keep the edited copy.


## EchoelAI

The app and website share the bilingual task chooser in `Assistant/EchoelAssistant.html`. Run
`python Assistant/build.py --docs ../../docs` after changing the assistant, browser mixer, monitor or rehearsal.
Use `--portable EchoelAI.html` to build a single local file. Run `python Tests/assistant.py --browser webkit`
(or firefox/chromium) to exercise the published routes and offline package. iPhone routes open existing studio
screens. Opening a task never starts a broadcast or charges a purchase.

## Live tools

Open `CreatorRehearsal.html` to prepare a fictional channel and show entirely offline. EchoelAI opens the same file on iPhone. Use Go Live for an actual transmission.

Open `StreamMonitor.html` in a browser on the second display. Local video files work directly. For embedded YouTube or Twitch players, serve the file from HTTPS or localhost. Each player requires a deliberate load. Exporting a viewing list writes only canonical watch links. Share that file privately with collaborators when appropriate. A viewing list gives each browser its own playback controls. It carries no project edits, timing synchronization or ingest credentials.

Run `python Tests/live_tools.py --browser chromium` from this directory. Firefox and WebKit are also accepted.

The Pages route is `/live/`. After editing `StreamMonitor.html`, copy it to `docs/live/index.html`. The browser acceptance test checks the staged asset against the app resource byte for byte.

### Reviewed knowledge

The public assistant reads five source cards from its bundled catalog. Run
`python Assistant/knowledge.py` to check the source digests and anchors offline.
After a reviewed source change, update its revision, translated summary and digest in
`Assistant/knowledge.json`, render with `knowledge.py --write`, then build and test both editions.
`Tests/immersive_assistant.py` reads the exported WAV independently.

The owner edition accepts a separate, private register of repository names, commits and optional
approved SHA-256 digests. A contributing repository can explicitly export
`echoelai/export.json` with schema `echoelai-owner-cards/v1` and a list named `cards` of
`title` and `finding` strings. Review the export in its source repository, then pin its digest.
Run `Assistant/owner_catalog.py --help` for the offline build. It compares with a baseline,
reports changes and rejects missing repositories, lost approvals and modified export contents.
It does not train a model, deploy changes or execute repository text. Keep owner HTML and
registers outside the public checkout. To revert, use the previous reviewed register and bundle.

### Use a language model without Apple Intelligence

Build the portable assistant with its optional chat and serve it alongside a
local instruction-tuned GGUF model using llama.cpp. From the repository root:

    mkdir echoelai-web
    python3 EchoelStudio/Web/Assistant/build.py --portable echoelai-web/EchoelAI.html --model-server
    llama-server -m path/to/instruct-model.gguf --alias echoelai --path echoelai-web --host 127.0.0.1 --port 8080

Open http://127.0.0.1:8080/EchoelAI.html and choose **Ask the local model**.
Only the question is sent on submit. The model returns text, and the existing
music tools run in the browser. Windows, Linux and macOS can run the host.
A phone or tablet can use the same page from an authenticated HTTPS deployment
that serves the HTML and the chat endpoint on the same origin. On a phone,
127.0.0.1 refers to the phone itself. The ordinary portable download still works
offline without a model server.
