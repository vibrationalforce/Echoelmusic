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

## World Jam

Open [World Jam](WorldJam/WorldJamClient/index.html) in both browsers, or open **Song → Jam → World Jam** in an iOS build containing this feature. For the portable browser file, run `python3 EchoelStudio/Web/WorldJam/standalone.py Echoelmusic-World-Jam.html`. The client also works from an HTTPS static host. Microphone support depends on browser permissions and secure-context support.

The host selects the tempo and creates an invitation. The guest pastes it, chooses **Use partner’s code**, and sends the reply back. The host pastes the reply and chooses **Use partner’s code**. Exchange codes with the intended partner through a private channel. For restrictive NATs or firewalls select **Private TURN relay** on both ends and enter the operator’s short-lived credentials. The app supplies no relay or account. The selected discovery/relay service is first contacted when creating or answering a code.

Both players hear local pads immediately through their own audio hardware. In **One bar later**, remote pad events preserve the strike’s beat position one 4/4 bar later. **Live** plays them as soon as the peer receives them. The host owns the fixed tempo. The optional metronome shares its phase. Clock offset uses the midpoint of the freshest low-RTT probes, so directional network asymmetry can shift playback. The display reports the sample’s RTT and offset uncertainty. Events missing their scheduling deadline are skipped. **Share microphone** adds live WebRTC audio with the delay of that device and network. Headphones prevent the partner’s audio feeding back. End the connection on either device to stop sharing.

Once connected, open **Check connection quality** to see whether WebRTC selected a direct or TURN-relayed path. When the partner shares a microphone, supported browsers also show inbound RTP jitter, recent mean jitter-buffer delay, changes in packets reported lost and samples concealed. The jitter-buffer value is the change in seconds spent buffered divided by the change in emitted samples, converted to milliseconds. The panel samples locally while it is open and visible, does not initiate microphone sharing or transmit or save readings, and does not display network addresses. These values and pad round trip are separate from physical instrument-to-headphone delay.

Run the diagnostic counters and lifecycle fixtures with `node --test EchoelStudio/Web/Tests/jam_diagnostics_test.cjs`. Run the two-browser check with `python3 EchoelStudio/Web/Tests/world_jam.py --chromium /path/to/chromium`. It uses local connections and a synthetic microphone. A two-country headphone/loopback recording remains a separate acceptance test.

### Studio Together in World Jam

Tap **Edit a loop**. Pick a track, bar and pitch, then tap a sixteenth to set it or tap the same pitch again to clear it. **Play loop** is local. Connected players hear the same four-bar phase when their clocks agree. Edits affect upcoming steps after the scheduling window. They are not sample-locked across devices. A rendered track waits for the next bar 1. The host sets tempo. Connecting never sends the sketch by itself.

1. To work together, exchange the usual World Jam codes and both choose **Merge & share notes**. Each player shares their current two tracks, random revision IDs and subsequent edits. Only collaborate with a trusted partner. There is no account, identity verification, cloud history or automatic disk save.
2. Save **both revisions** before leaving. After a disconnect, edit locally and merge again with a fresh pairing or exchange the JSON files offline. This is a union of the sketches you select, not an automatic project lookup. At a conflict, listen to each version and keep a value or a chord of up to four notes. An unresolved step is silent and blocks song and WAV export. Undo will not overwrite a newer remote choice.
3. For an unavailable sound, bounce a mono/stereo WAV (16-bit PCM, 24-bit PCM or 32-bit float) at 22.05–48 kHz starting on bar 1, up to four bars. Load it on the corresponding lane, then choose **Offer this WAV**. The other player must accept. Both hear the render instead of the synth. Changing notes on that track or changing tempo removes the stale render. There is no installed plug-in detection or distribution of plug-ins. A short render leaves silence. Float peaks above full scale are attenuated equally on both channels for preview and the stereo mix. The source samples in the package are unchanged. Only share audio you have permission to share.
4. Save the JSON for later merging (no audio). **Export .echoel ZIP** writes a new format-5 song with the original MIDI tracks and any active WAVs, muting the MIDI underneath each render. Unzip and open the .echoel folder in Echoelmusic. **Render stereo WAV** produces the four-bar mix at 48 kHz. Neither export includes live pads, microphones, bio signals or connection credentials. Use the portable browser file if your embedded browser cannot save downloads.

Each score travels on a second ordered, reliable WebRTC data channel. State is bounded to 128 multi-value registers, 64 authors, 8 simultaneous versions per step and 14,800 ASCII characters. Each write replaces only observed dots, including an explicit rest. An incompatible join is refused without replacing the local copy. Save revisions to recover. The editor uses complete bounded snapshots and coalesces changes while the channel is busy. Audio packets carry at most 8 KiB of samples plus base64/JSON framing. Verification uses SHA-256, full lane comparison and strict WAV parsing. Hashes check content, not identity. Stopping score sharing closes that channel until the next connection. The mic remains a separate control.

Run from the repository root with Node and Playwright installed.

    node EchoelStudio/Web/Tests/score_test.cjs
    python3 EchoelStudio/Web/Tests/together.py --browser chromium --output /tmp/together.zip
    python3 EchoelStudio/Web/Tests/together.py --browser firefox --offline-render-only
    python3 EchoelStudio/Web/Tests/together.py --browser webkit
    python3 EchoelStudio/Web/Tests/world_jam.py

The first browser harness uses a controlled message bus between pages. It measures the exported PCM with an independent reader. The second uses real WebRTC, including the optional TURN route. On Linux, check the exported document with the production codec using a fresh temporary directory.

    tmp=$(mktemp -d)
    unzip -q /tmp/together.zip -d "$tmp"
    swift build --package-path EchoelStudio/Core
    build=$(swift build --package-path EchoelStudio/Core --show-bin-path)
    swiftc -I "$build/Modules" EchoelStudio/Web/Tests/ReadTogether.swift "$build"/EchoelCore.build/*.swift.o -o "$tmp/read"
    "$tmp/read" "$tmp/Together.echoel"

For an independent source check, run the browser tests with files from the native writer, including 24-bit stems, a float render peaking above full scale and a private marker. The receiver must preserve every sample and drop the marker. From the repository root on Linux, run

    tmp=$(mktemp -d)
    swift build --package-path EchoelStudio/Engine
    build=$(swift build --package-path EchoelStudio/Engine --show-bin-path)
    swiftc -I "$build/Modules" EchoelStudio/Web/Tests/WriteJamRenders.swift "$build"/{EchoelCore,EchoelDSP,EchoelKernels,EchoelEngine}.build/*.swift.o -o "$tmp/write"
    "$tmp/write" "$tmp"
    python3 EchoelStudio/Web/Tests/together.py --browser chromium --native "$tmp"

## Echoel Resonance

Open the listening panel below the pads. The private page is built with
`python3 EchoelStudio/Web/WorldJam/private.py listening.html --lang de` (or `--lang en`).
It includes only local controls, timing and sound. Its content security policy blocks connections and pins the inline script by digest. No Jam, sharing code, microphone, storage or account is required. The browser and its extensions remain under the user's control.

Choose **World wave** on disconnected devices to join a ten-second UTC grid. The ordinary device clocks set the accuracy. There is no roster, synchronization service or automatic link. **World Jam** is different. With a trusted peer and a measured link, each player can independently follow the same 16-beat visual phrase while playing pads. No session choice is published. The wave can only read the existing anchor and tempo. A local microphone, a pending mic request, loss of a usable clock, excessive round-trip time or an anchor shift over 250 ms prevents or ends it. Incoming audio and existing collaboration can continue while following a Jam. Stop ends the wave only. End connection leaves the Jam.

Run `python3 EchoelStudio/Web/Tests/resonance.py --engine chromium` (or webkit or firefox). Use `--offline-sound` only for an environment without a working output. The simulated phase test drives the production clock reader with two offset clocks. Real direct and relay checks remain in `world_jam.py`; a run that times out during discovery cannot establish a network result.
