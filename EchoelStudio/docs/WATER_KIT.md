# Water to Kit: portable preparation

This prototype takes a short, user-selected original recording, not live input or factory
sounds. Existing native BreakSlicing gives candidate start frames. Four independent source
windows become Kick, Snare, Hat and Texture. The roles are suggestions by spectral and envelope
shape, not an instrument recognizer. Original PCM stays untouched; only new in-memory shots get
color, short edge fades, and stereo-linked level protection.

`WaterKit.prepare` is portable Swift and must run off the main and render threads. Session
control passes one to eight seconds of 8–96 kHz mono/stereo float PCM and 4–16 relative starts;
shorter windows are accepted if there are four usable slices. Quiet/invalid windows do not get
fake replacement sounds. Tests use synthetic audio only. There is no mic tap, library mutation,
app button, user recording, upload, external dependency, or release change in this slice.

## Before enabling in Studio

1. Reuse the staged media proposal and original-media checks from PR #685. Include the exact
   selected range and document generation before previewing or committing. Cancel and discard the
   proposal on song, source, route, or unsupported context change. Consume the same immutable
   `Draft` output at its declared rate for every audition and explicit commit.
2. Keep the four generated PCM payloads separate from the original sampler file. Do not assign
   source indices as if they pointed to material in a different file. Wire an explicit new kit
   or four labeled sampler tracks, not a destructive rewrite of the user's sample or an untested
   same-track multizone kernel. Stage generated media and the editable notes as one transaction
   with failure cleanup and one Undo.
3. On iPhone and in host: VoiceOver and large controls, short anti-phase stereo input,
   buffer/event identity with independently decoded attached media, one-step Undo, project
   save/reopen, stale/expired proposal rejection, no output during recording or streaming, and
   source file byte equality. Do not distribute proprietary samples or claim public product use.

## Portable audition handoff

The Engine's `WaterKitAudition` joins a native BreakSlicing proposal and exact left/right PCM
with a document generation. It validates the decoded frame count and rate, prebuilds the same
SampleBuffer shape that PreviewPlayer consumes, and retains the original four prepared pads
for an eventual explicit commit. A new song generation or changed sampler invalidates both.
This is a metadata and context check, not a byte hash of a changed file; the future decoder
must read a stable package file and fail on decode short-read/replacement.

Do not enqueue this private preview on the current App's shared AVAudio source node. The
existing live-stream tap is attached to that node, downstream of PreviewPlayer. A UI guard
alone cannot establish that a preview is absent from the first packet of a concurrent stream
start. Before adding the App button, provide and test a local monitor output not connected to
that tap. Drive an independent stream sink while transitioning the stream and play all four
pads; compare its samples against the same song without audition. Keep the existing transport,
recording, route-change and background checks, and test hardware output and VoiceOver.

## Local monitor route candidate

The new host component attaches a separate stereo source to an unused input bus of the final
hardware mixer. It refuses to attach to a running graph, non-stereo formats, an unrouted
program node, or a program route that does not go straight to that mixer and the device.
The existing program tap must stay on the program source node, upstream of the private/device
sum. Never tap the main mixer or provide these buffers to export, input, or streaming code.

`WaterKitLocalMonitor` owns its own PreviewPlayer at −18 dB, not the shared Studio player.
Invalidation is final. A sample-rate mismatch seals that monitor; a replacement starts empty.
Install at graph construction, invalidate on route/output/interruption/background/document
change, and do not move a queued pad to the new route. Disable when input or recording is
active; downstream acoustics (a room microphone hearing the device) are not a graph guarantee.

The two program and device endpoints are exercised by the Apple-only offline test. It checks
that a nonzero private signal reached the hardware mix and that the nonempty program tap retained
its exact baseline instead. There is intentionally no App connection or Water Kit button until
the Apple graph test is confirmed and the real stream start/stop, hardware route changes and
accessible workflow pass on iPhone.
