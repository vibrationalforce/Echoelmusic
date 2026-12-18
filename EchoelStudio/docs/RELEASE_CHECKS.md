# Release checks for Echoelmusic

The release branch combines the workstation and the website. A draft can build and run checks without signing, uploading to TestFlight or opening sales. Build 10101 predates these changes.

## Reproduce the checks

Use a checkout with history. The device ledger checks historic release commits and the assistant verifies the exact sources behind its five public answers.

```bash
bash EchoelStudio/Support/CI/release_checks.sh
for package in Core DSP Engine; do
  swift test --package-path "EchoelStudio/$package" || exit 1
done
bash EchoelStudio/Native/Tests/WatchStatusDelivery/check.sh
for browser in chromium firefox webkit; do
  bash EchoelStudio/Support/CI/release_web.sh "$browser" || exit 1
done
```

The browser tests use Python Playwright, the selected engines and ffmpeg. Each engine runs eight journeys. The headless Firefox path can report a missing audio device and must keep the recovery button usable. Check the log for playback evidence. The monitor uses intercepted providers. It cannot verify a broadcast account.

| Check | What stops promotion | What still needs observation |
|---|---|---|
| Studio integration | A stale [feature ledger](../FEATURE_MATRIX.md), missing format assignment, changed Audio Unit identity, new static render finding, unreviewed knowledge card, mismatched web resource or invalid beta and sales evidence | Device latency and audio dropouts at the intended sample rate and buffer size |
| Swift packages | Core, DSP or Engine failure on Linux or the macOS host | Apple GPU shader compilation and readback if skipped by the runner |
| iOS application | Simulator build, extension inventory, launch or unsigned device build failure | Touch and VoiceOver on iPhone and iPad, including scrolling past values without editing them, EchoelAI, Loopmaker in an AU host, and Genesis preview, discard, commit and undo |
| Mac application | Built extension inventory mismatch, wrong stereo timing, missing wet signal, incorrect bypass or corrupted prior output after failure | Audition in independent hosts, automation and reopening saved sessions |
| Watch | Wrong pairing, mismatched run or command IDs, missing or unordered Play and Stop receipts | Real paired Watch, cold starts, app switching and reconnection |
| Other Apple platforms | Media reference, native tvOS or visionOS role, or shared package build failure | External monitor sync and spatial placement on hardware |
| Web | Mixer round trip, bilingual assistant, audiovisual sketch, monitor, guide, keyboard navigation or storefront journey fails | Real audio output and accessibility on supported devices |

## Read the evidence

The [format inventory](../PLUGIN_FORMAT_MATRIX.md) assigns 196 actions to 13 families. The four instruments include Loopmaker. Forty effects and a legacy alias bring the source inventory to 45 identities. Both Apple extension builds check every identity. Proposed modules, desktop adapters and video interfaces have separate acceptance criteria. Desktop package verification stays in its own repository.

The render comparison uses the 33 static matches at main revision `8adc6e4b`. It counts matching expressions by file, function and class so removing one cannot hide a different addition. Each new match needs inspection. Existing matches include offline work. Measure live p99 and maximum callback time independently. To inspect the current list, run `python3 EchoelStudio/Support/CI/render_hazards.py`.

The simulator may report an installed watch late. The harness registers the companion again after a reboot and reopens the phone once before testing. Success requires matching command results from both devices in the same run. A session activation alone cannot pass.

Review each workflow for the candidate revision. A cancelled, missing or failed run leaves the affected platform open. TestFlight uses its own exact-revision Studio check. A PR merge simulation cannot replace that check. Before broad availability, confirm individual access, actual installation, song compatibility and device results. The website retains its separate beta, purchase and publication decisions.

### Tuning and location on upgrade

- Open a copy of a project saved with custom tuning. Check A4, key, tempo and playback before and after saving. Restore the last tab and inspect the Pulse view. There should be no location prompt, stored place or automatic camera activation.
- In Song Tools choose Tune by Request and type "Period 0.1 s". Check the 160 Hz calculation and A4 preview. Apply, verify that tempo is unchanged and undo. Repeat with the language model unavailable. Also check the direct request field on a supported device.

### Sensor recovery on iPhone

- Choose Camera Pulse, make a short video take, switch the pulse off during the take, then finish the take. The torch stays off until a new explicit selection. On retry, accept fresh samples only. Also test denial followed by granting access in Settings.
- Interrupt the pulse capture until it reports failure. A later video take must leave the failed pulse off and leave the lens idle. Choose Retry Camera Pulse once and confirm that the displayed input and the mapped target recover together.
- With a Bluetooth test peripheral advertising Heart Rate, withhold the connection, services, characteristics or notification acknowledgement in separate runs. Each setup must allow retry after 20 seconds. An old callback cannot restore a value. Confirm successful notification setup remains live past the deadline and Off clears all mapped values.

### External timecode after losing an audio output

Chase a continuously running MTC sender with headphones connected. Disconnect the headphones and keep sending full and quarter frames, then reconnect the MIDI source. Playback must stay paused with no speaker output or automatic seek. Check the message in Chase MTC. After a successful Play, a fresh timecode sequence can lock again. Test an ordinary timecode Stop and restart separately, with the audio route unchanged.

Repeat the lost-output check with MIDI Clock Start, Continue and Song Position messages, then with a Jam guest waiting on the announced bar. None may start playback or move the paused playhead. Start locally with the output verified and confirm fresh commands still work. During recording, interrupt a followed clock long enough for a hard phase jump. Verify the take ends before the jump and does not append events from the new timeline position.

### Hosted plug-in state during Undo and reopening

- Add a fresh delay, note its default timing, choose a clearly different preset and undo once. Check what is heard before leaving the panel, then save and reopen. Both must match the initial timing. Redo must restore the chosen preset.
- With a slow-loading test unit, undo or redo before instantiation completes. The first rendered buffer after loading must use the final requested settings. Repeat with a track instrument and master insert. No unit may change state on the render thread.
- Restore a saved instrument sound with edited parameters in a host. Check that the host no longer labels it Init. Explicitly choosing a factory or user preset must still show that preset.

### MPE consent and the stage monitor

- With synthetic inputs driving pressure and slide, hold a note. Turn off body sharing, then immediately play a second note. Check that the held note receives pressure 0 and CC 74 at 64 once, and that the second note starts with these defaults. Repeat with the mapping removed, a missing reading and a local-only reading. Verify that a non-body mapping remains live. Check both MPE and the MIDI 2.0 output.
- Join a 3/4 session with a local 4/4 project. At tick 3840 both the phone and the stage display must show bar 2, beat 2. Leave the session. At the same tick the saved song must show bar 2, beat 1.
