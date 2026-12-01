# Studio physical control experiment

This package exercises the real Studio command and PCM paths for an optional, local hand-held tilt control. The calibration is relative to the musician's resting pose. The player can set the tilt range to 15°, 45° or 90°. The first current reading after enabling, resuming or reacquisition is neutral. It inherits Studio’s 80 ms tilt smoothing and 500 ms freshness threshold.

Run from the repository root with Swift 6.2.3:

```sh
swift test --package-path Experiments/StudioPhysicalControl
```

## Integration boundary

A single serial sensor owner calls `begin(range:)` on deliberate consent, captures its token, passes boot-relative CoreMotion timestamps and arrival times to `take`, and runs `expire` even during callback silence. After each transition, including pause, stop and expiry, it calls `publish(to:)`. The package only publishes to the local tilt cell. Integration must hand ownership of that cell to exactly one writer, fence late callbacks across source changes, quiesce on interruption/background and expose immediate off and a native adjustable filter for hands-free use. No new sensor or app entry point is installed by this package.

The tests render the Studio synth with 256-frame buffers at 48 kHz. They cover the stored cutoff while the source is missing, a sounding note through loss, end-of-run callbacks, local-only provenance, and explicit apply, rejection and undo of ordinary song commands without a model. Sensor input in these checks is synthetic. Device thermals, handling latency, camera combinations, VoiceOver and Switch Control need a physical device.
