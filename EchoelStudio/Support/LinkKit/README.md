# Link rehearsal on iPhone

## Default build, no new SDK or network permissions

1. Stop transport and leave Jam, timecode chase and any previous clock source. In Song → MIDI → Ableton Link via MIDI, open **Echoelmusic Clock In**. This publishes one local CoreMIDI destination. It can accept clock and transport from any app with access to it while open. Use one sender. It is not a trusted peer list.
2. On the iPhone run AUM, join the same local network as the MPC, enable Link on both peers and turn on Start/Stop Sync on both. In AUM use MIDI Clock Send to **Echoelmusic Clock In**. If the sender does not list virtual destinations, use a physical MIDI port via the router and select it under MPC Sync instead of opening the local port.
3. Start from the top. Check that the BPM is initially absent, then follows 150 → 100 → 150. Verify Stop, fresh Start, Continue and optional Song Position Pointer. Check output suspension on the router. A MIDI signal does not prove a Link connection. Check peers in the Link host.
4. Record separately. Stop and start the peer while recording synthetic input. Verify the continuous set is not cut by transport changes. Repeat during an interface swap, backgrounding and an interruption. Do not rely on AUM and Echoelmusic sharing audio hardware until tested.
5. Turn the endpoint off, replace the clock or quit the app. A new endpoint must not replay old commands. No audio, notes, controller values, SysEx or remote record commands go through this port.

## Optional native LinkKit follower, excluded until the following are complete

There is no SDK in this repository. No use of the GPL C++ source in the app. The separate Linux Link diagnostic is not an iOS acceptance test.

- Review the [iOS SDK terms](https://github.com/Ableton/LinkKit/blob/master/LICENSE.md). Acquire and pin an official, non-beta [LinkKit release](https://github.com/Ableton/LinkKit/releases), such as LinkKit-4.1. Verify and record the asset digest before using it in CI.
- Obtain Apple's **com.apple.developer.networking.multicast** capability for the app ID, update development and distribution profiles, add the app entitlement, then inspect the signed app and profile. Never apply it to the AUv3. No entitlement or profile change is made by this draft.
- Once the project and CI guard updates are authorized, link the static LinkKit.xcframework and libc++, copy LinkKitResources.bundle to the iOS app, and expose its supplied headers in HEADER_SEARCH_PATHS. Set SWIFT_OBJC_BRIDGING_HEADER to Support/LinkKit/EchoelLinkKit.h and add ECHOEL_LINKKIT to SWIFT_ACTIVE_COMPILATION_CONDITIONS only for that app. Add NativeLinkClock.swift to the network audit and teach its scanner to recognize LinkKit calls, including bridge imports.
- In the app Info.plist add ABLLinkStartStopSyncSupported as a Boolean true and include opt-in Link tempo and playback sharing in NSLocalNetworkUsageDescription. Keep ABLLinkAudioSupported and arrangement sync off. Update the network disclosure before signing.
- Run the app under both compile configurations. In Link settings enable Link, then choose Follow Link. Check permission denial, peer appearance and disappearance, the four-beat launch boundary, reconnect into an already running session, background audio and no stale starts after interruption. Compare two physical output recordings at 44.1 and 48 kHz, measuring launch error, drift and dropouts. The draft converts the local session to host-timestamped 24-PPQN clock on the app thread. It follows tempo, and aligns *new* transport starts when Start/Stop Sync is on. It is not a sample-accurate render scheduler, does not transmit tempo edits, and does not share audio.
- Read [Ableton's integration guide and test plan](https://ableton.github.io/linkkit/) and [AUM's Clock Options](https://kymatica.com/aum/help). Record results separately for the MIDI bridge and native SDK.

Run the pure grid and follower tests with `swift test --package-path EchoelStudio/Engine --filter LinkClockGridTests` on macOS with the repository's Xcode toolchain.
