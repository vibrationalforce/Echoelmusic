# Avatar Studio and Music Clips

In Film Director, open Avatar Studio · Motion Guide. The four shots use one
performer and a fixed 4/4 grid. The timing setting is independent of the song.
Use the scene strip to review a take and scrub its local frames. Play is manual.
The monitor uses the existing avatar projection, rasterizes it in shared memory
and scales it with Metal when available. It falls back to Canvas. The optional
pulse and breath control reads only existing inputs during rehearsal. No input
is opened, saved or used for rendering.

For a silent motion reference, select 480p, HD or UHD and assemble an MP4.
Change a single take and assemble again. The writer caches one independent
segment per scene during this session. Reuse requires the same motion,
timing, position, performer and output settings. Every assembled file is decoded
again, including the loop boundary. The last checked result is retained until
a successful replacement or editor dismissal. Check free space and device
encoder support before UHD. Only the guide has a UHD option.

Save the avatar preset on the device to carry the four creative choices
into Music Clips. Enable Avatar animation, load the preset and find clips.
This export needs arranged video and the existing song mix. Its four scenes
follow the chosen excerpt's meter and tempo map. It renders and checks the
entire composite with stereo audio. The standalone segment cache never
contains song footage, subtitles or audio.

## Private assistant exchange

Review the JSON in Avatar Studio before applying. Saving a plan never uploads
it. The fields below are exhaustive. UTF-8 ASCII subset, no string escapes,
at most 8192 bytes. Exactly four shots, integer BPM 40–240, bars 4/8/16,
30 fps, 9:16 or 16:9, preview/hd/uhd, strength 0–100. Enumerations are
defined in AvatarStage. The i-th absolute cut is nearest(i × bars × 1800 / bpm)
for i = 0…4, rounding ties up. Intervals exclude their upper bound.

```json
{"kind":"echoel.motion.v1","bpm":150,"bars":8,"fps":30,"aspect":"9:16","quality":"preview","performer":"tide","strength":78,"shots":[{"move":"sway","camera":"wide","prop":"halo","take":"a"},{"move":"step","camera":"arc","prop":"ribbons","take":"a"},{"move":"conduct","camera":"portrait","prop":"moons","take":"a"},{"move":"rise","camera":"push","prop":"halo","take":"a"}]}
```

## Acceptance

Run swift test --package-path EchoelStudio/Core and, on a Mac with the iOS
simulator, bash EchoelStudio/Support/MediaAcceptance/run.sh. The disposable
simulator probe exports an original, revision and isolated replacement.
verify-motion-guide.py checks 864 decoded timestamps, no audio, and frame
identity outside the edit. The negative paths cover cancellation and invalid
indices. On iPhone review VoiceOver, Reduce Motion, Dim Flashing Lights,
background interruption, storage pressure, sensor loss, portrait and landscape,
repeated UHD exports, and stale song changes before distribution.
