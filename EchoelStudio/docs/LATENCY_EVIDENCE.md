# Measure latency before reducing buffers

Record exact commit, OS/device, negotiated sample rate, buffer, route and conditions. Use repeated markers, p50/p95/p99/worst and counts of late, missing or rejected blocks. Keep units and direction. Code-level evidence and simulated impairment do not certify a physical endpoint.

| Path | What to measure next |
|---|---|
| World Jam | Two real peers on different networks; repeat direct and relay-only where possible. Record pad RTT, RTP loss/concealment, queue delay, and separate independent capture-to-playout marker offset. A two-network note exchange with a rest/accent at 150 BPM is a fallback proof, not low-latency voice. |
| Resonance | Measure local marker-to-output first, then compare captures of the same scheduled onset on two devices. Log clock uncertainty and late-event policy independently of network RTT; do not make a UTC phase estimate a device-latency claim. |
| Streaming | Distinguish input tap packet age, publisher queue age/drop, current transport throughput, capture-to-viewer delay and audio/video skew. Prefer fixed synthetic picture-and-click fixtures. Keep RTMPS for existing destinations. The synthetic fan-out harness models one blocked consumer without changing production threading. |
| Device | Compare real audio/MIDI placement against an acoustic/electrical loopback on a stable route. Test speaker, wired and A2DP separately; do not treat AirPlay as ordinary headphones. Record both API latency and measured offset. The two-tempo calibration corrects beat-cycle ambiguity; it does not lower physical latency. |

Run `python3 EchoelStudio/Support/CI/stream_fanout_diagnostic.py --test` for the deterministic slow-sink model and omit `--test` to print the modeled ages/drops and verify source structure. A 250 ms artificial encoder stall is a fixture, not a reported live observation.

## Rehearse output-offset changes before merging

Old one-tempo offsets are not reused. They may be wrong by one or more clicks. The new calibration uses two consecutive steady tempos, ignores the ends of each phase where a tap could belong to the wrong tempo, and saves only when a unique pair of estimates agrees. Misaligned, duplicate, contradictory or out-of-range taps do not silently produce a correction. Only a single built-in-speaker, wired-headphone or A2DP route is admitted. Unsupported routes use the system-reported latency with no correction.

Test on an iPhone: a known click recording loopback and no correction; stereo Bluetooth with both tempos; replug; revoke/switch output mid-run; start a stream while calibrating; try AirPlay and verify no new correction; then compare a new take with correction and an unchanged old take. Keep isolated local audio files. No device claim follows from the synthetic tests.

## External references, not dependencies

- Jamulus: [upstream](https://github.com/jamulussoftware/jamulus) / [COPYING](https://github.com/jamulussoftware/jamulus/blob/main/COPYING), standalone latency comparison only. JackTrip: [license](https://github.com/jacktrip/jacktrip/blob/main/LICENSE.md), native comparison only, different licenses by component. SonoBus: [upstream](https://github.com/sonosaurus/sonobus), copyleft and upstream explicitly states audio is unencrypted; no private session data.
- Browser-compatible live media: existing Opus/WebRTC first. [WHIP](https://www.rfc-editor.org/rfc/rfc9725.html) is ingest, not playback; [WHEP implementation](https://mediamtx.org/docs/read/webrtc) is a separate preview path. Plain RTMPS/AAC does not imply a WebRTC/Opus path. LL-HLS is for viewers, not play-along. QUIC/WebTransport datagrams do not provide playback, synchronization or shorter physical paths by themselves.
- **MediaMTX v1.22.1 not approved for installation (checked 2026-12-14):** resolved exact published source tag `1ac538a05a29c3050c46f159c56f1dbf57bfbb25`; public OSV Go batch query of 98 pins in its go.mod returned matches GO-2026-7051 and GO-2026-7052 for golang.org/x/net v0.63.0. This is a package-version match, not a reachability determination or an artifact scan. No binary downloaded or executed. Recheck a newer/fixed exact revision, full transitive inventory and artifact attestation in an isolated environment before reconsidering.
- No third-party skills or agents were copied or run. The repo skill `g-latency-evidence` is first-party Markdown with no executable, network or deployment hooks.
