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
it. Without a reference path, the fields below are exhaustive. UTF-8 ASCII subset, no string escapes,
at most 8192 bytes. Exactly four shots, integer BPM 40–240, bars 4/8/16,
30 fps, 9:16 or 16:9, preview/hd/uhd, strength 0–100. Enumerations are
defined in AvatarStage. The i-th absolute cut is nearest(i × bars × 1800 / bpm)
for i = 0…4, rounding ties up. Intervals exclude their upper bound.

```json
{"kind":"echoel.motion.v1","bpm":150,"bars":8,"fps":30,"aspect":"9:16","quality":"preview","performer":"tide","strength":78,"shots":[{"move":"sway","camera":"wide","prop":"halo","take":"a"},{"move":"step","camera":"arc","prop":"ribbons","take":"a"},{"move":"conduct","camera":"portrait","prop":"moons","take":"a"},{"move":"rise","camera":"push","prop":"halo","take":"a"}]}
```

### Reference movement

Use your own footage in the local EchoelAI editor. Review the fitted movement,
choose one target and save the plan. In Film Director open Avatar Studio and
select Review EchoelAI plan. Check the target, key count and duration before
applying the four shots. Scrub or play the result. Undo import restores the
previous plan. Remove a path in the shot controls to stop using it. Restore
previous setup can reverse this edit while the timing is compatible.

The local plan contains the path coordinates. Share it only if you intend
to share those movements. Media, filenames, live readings and annotations
stay out of the exchange. No extra service or model is required.

With one or more paths the kind becomes `echoel.motion.v2` and every shot has
a required `track` field. Its value is null or an object like this one.

```json
{"target":"camera","frames":96,"keys":[[0,1000,5000],[48,7500,5000],[95,1000,5000]]}
```

The v2 limit is 16,384 bytes. Use integer literals and no extra or duplicate
fields. Each track stores 2 to 128 triples. Frame indices increase strictly
from zero to frames − 1. The frame count must match that shot's exact length
and be between 5 and 720. X and Y range from 0 to 10,000 with the origin at
the upper left. Both coordinates interpolate linearly. The first point is the
neutral position. The avatar's strength scales the displacement.

The body target shifts the upper body over planted feet. The hand target
drives the screen-right arm within joint reach. The camera target pans the
view so the projection moves opposite the tracked point. These are mappings
from a single point. The path carries no skeleton or camera calibration.

The fixed guide locks bars and tempo while a path is present. Swaps and
preset restores require compatible shot lengths. Music Clips instead uses the
same movement over the selected song segment's existing musical bar phase.

## Acceptance

Run swift test --package-path EchoelStudio/Core and, on a Mac with the iOS
simulator, bash EchoelStudio/Support/MediaAcceptance/run.sh. The disposable
simulator probe exports an original, revision, isolated replacement and the
same replacement with a camera track. verify-motion-guide.py checks 960
decoded timestamps, no audio, and frame identity outside the edit. Nine
samples compare the horizontal shift in decoded luminance against an
independently calculated pan with 1.5 px tolerance. The negative paths cover cancellation and invalid
indices. On iPhone review VoiceOver, Reduce Motion, Dim Flashing Lights,
background interruption, storage pressure, sensor loss, portrait and landscape,
repeated UHD exports, and stale song changes before distribution.
