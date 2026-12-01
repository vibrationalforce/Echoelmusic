# Studio hand-filter measurement

The Studio app exposes the local hand filter and song tools under **Kreativmodus**. A musician chooses an internal synth, calibrates a comfortable resting position, and can immediately switch off motion or edit the cutoff with buttons. The model-free song tools preview edits and group the accepted commands for Undo. The Studio Core and Engine test suites exercise these product paths.

Run the paced comparison with Swift 6.2.3 from the repository root:

```sh
swift run -c release --package-path Experiments/StudioPhysicalControl MeasureTilt
```

Four alternating passes render a four-note chord with synthetic poses in 256-frame blocks at 48 kHz. Each pass warms up for two seconds and measures ten seconds. Compare render time and late scheduled finishes separately. Hardware I/O, motion permissions, VoiceOver interaction and sustained device thermals require an iPhone or iPad.
