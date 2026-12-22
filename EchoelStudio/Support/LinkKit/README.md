# Link rehearsal on iPhone

## Native LinkKit 4.1 · iOS app only

This branch builds a native follower. Builds 10105 and the locked 10106 candidate still use the MIDI route below. Do not copy this branch into a signed release until provisioning and the two-device test are complete.

1. Review the [SDK terms](https://github.com/Ableton/LinkKit/blob/LinkKit-4.1/LICENSE.md). From the repository root run `python3 EchoelStudio/Support/LinkKit/prepare.py` before `xcodegen generate --spec EchoelStudio/project.yml`. The script downloads the [official archive](https://github.com/Ableton/LinkKit/releases/tag/LinkKit-4.1), verifies size and SHA-256, then stages the static library, resources and license locally. Never commit Vendor or redistribute the SDK.
2. Run `python3 -B EchoelStudio/Support/LinkKit/test_integration.py` and `swift test --package-path EchoelStudio/Engine --filter LinkClockGridTests`. The fixture tests and grid tests do not establish device connectivity.
3. For signing, confirm Apple's multicast capability for com.echoelmusic.app and matching development and distribution profiles. Keep it out of the AUv3. Run `python3 EchoelStudio/Support/LinkKit/check-product.py --signed /path/to/Echoel.app` on the provisioned product. Verify the network disclosure before distribution.

## Device test · disconnected until selected

- Stop transport and recording. Disconnect Jam, timecode chase and all MIDI clocks. Leave AUM closed. In Song → MIDI → Ableton Link → Link Settings enable Link, then choose Follow Link. Check permission denial first, then allow access. Verify peer count on the MPC and the connected state here. Leave Link and verify that the peer disappears.
- First use tempo only at 150 → 100 → 150 BPM. Then enable Start/Stop Sync on both devices. A fresh start follows a four-beat boundary. Cancel before the boundary. Drop the peer, reconnect to a playing session, interrupt and resume audio. Expect no unrequested starts. Restart the peer deliberately after a timing gap. Confirm transport does not stop a continuous recording.
- At both 44.1 and 48 kHz, capture both outputs on separate channels. Log build, devices, route, rate, buffer, first transient offset and offset every 15 minutes through 120 minutes, dropouts, temperature warnings and recovered duration. Measure drift from the change in offset, not the initial latency. Record native and bridge runs separately.
- The app converts Link session beats to host-timestamped 24-PPQN messages on the main actor. It follows tempo and new starts, without song-position sharing, outbound tempo edits, audio exchange or a guarantee of sample-accurate playback. See [Ableton’s integration test plan](https://ableton.github.io/linkkit/).

## Local MIDI alternative via AUM

1. Stop transport and leave Jam, timecode chase and any previous clock source. In Song → MIDI → Ableton Link via MIDI, open **Echoelmusic Clock In**. This publishes one local CoreMIDI destination. It can accept clock and transport from any app with access to it while open. Use one sender. It is not a trusted peer list.
2. On the iPhone run AUM, join the same local network as the MPC, enable Link on both peers and turn on Start/Stop Sync on both. In AUM use MIDI Clock Send to **Echoelmusic Clock In**. If the sender does not list virtual destinations, use a physical MIDI port via the router and select it under MPC Sync instead of opening the local port.
3. Start from the top. Check that the BPM is initially absent, then follows 150 → 100 → 150. Verify Stop, fresh Start, Continue and optional Song Position Pointer. Check output suspension on the router. A MIDI signal does not prove a Link connection. Check peers in the Link host.
4. Record separately. Stop and start the peer while recording synthetic input. Verify the continuous set is not cut by transport changes. Repeat during an interface swap, backgrounding and an interruption. Do not rely on AUM and Echoelmusic sharing audio hardware until tested.
5. Turn the endpoint off, replace the clock or quit the app. A new endpoint must not replay old commands. No audio, notes, controller values, SysEx or remote record commands go through this port.
