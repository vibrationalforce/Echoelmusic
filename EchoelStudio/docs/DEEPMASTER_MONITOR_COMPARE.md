# Deepmaster native offline comparison

This is a bounded DSP primitive, not a button or a live monitoring bus. It processes an excerpt
through a fresh Deepmaster instance with its adaptive match disabled, uses the instance’s
reported whole-sample latency, and makes separate listening buffers. The buffers use fixed,
attenuation-only gain derived from ungated K-weighted energy over the same excerpt. A common
attenuation provides −1 dBFS sample-peak headroom; it is not a true-peak guarantee or a
listening-level limit. Silence and implausible or inconsistent input are refused.

The number called **full-chain residual** is the RMS of processed minus original relative to
the original, both sample-aligned and before any listening attenuation. It includes all phase,
spectral, dynamic and gain changes; it is **not limiter Delta** and has no quality verdict.
An exact null has no finite relative dB. A separate limiter Delta would require taps bracketing
only the limiter, aligned with each other and isolated from downstream gain and preview match.

Current Studio PreviewPlayer can feed the source node also used by the stream tap, and the
existing settings A/B row changes song settings. Neither path is used here. No live-monitor,
export, stream, AUv3 or project path is modified. An A/B UI should not ship until a
monitor-only route and a real iPhone audio acceptance test prove isolation. A local render
uses a fresh state; it cannot represent the history immediately before a section in a song.
