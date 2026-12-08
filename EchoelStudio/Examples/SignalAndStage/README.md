# Swift packages for body signals and stage protocols

From the Echoelmusic checkout, run `python3 scripts/export-studio-libraries.py /tmp/EchoelPackages` with a new destination. Use `--revision <commit>` to select a source revision that includes this example. Each exported package includes its MIT license, upstream tests, and a SOURCE-REVISION file. Swift 6 or later can use either package as a local dependency.

**EchoelBodySignals** parses Bluetooth Heart Rate Measurement bytes, maintains a bounded history of fresh beat intervals, and derives musical modulation values from those intervals. The caller supplies the packets and a monotonic clock. Permission, sensor access and delivery belong to the caller.

**EchoelStageProtocols** constructs OSC float messages, ArtDMX packets and E1.31 data packets. The host application determines which network endpoints to use.

The independent client in the exported SignalAndStage directory reads a synthetic contact-bearing measurement and builds three packets. Run the package tests and the client from the export directory.

```sh
swift test --package-path EchoelBodySignals
swift test --package-path EchoelStageProtocols
swift run --package-path SignalAndStage SignalAndStage
```

An optional directory argument writes the three binary packets into an existing directory. Both libraries can be consumed without an iOS app, a network connection, or sensor hardware.

## Prepare a Hap movie for stage playback

Export the finished SDR video from Studio. On the playback computer, install
Python 3 and an FFmpeg build with the Hap encoder and ffprobe. From the checkout:

```sh
python3 scripts/export-studio-hap.py Studio.mp4 Stage.mov
python3 scripts/export-studio-hap.py --alpha Studio-Alpha.mov Stage-Alpha.mov
```

The first video track becomes Hap (RGB) or Hap Alpha (RGBA). The optional first
audio track becomes 24-bit PCM at its original rate and channel count. Both
dimensions must be multiples of four. Alpha mode requires a source pixel format
with alpha. Use an existing local destination directory on a filesystem with
hard-link support. The command only publishes a complete movie under a new name.
