# Echoel Layer and Break Beat

This draft combines the stereo video pads, snapshot export and rhythm sampler. It uses existing song media, automation and instrument commands. No new document fields, stream, permissions or release marker are required.

## Rehearsal

1. Set a test song to 150 BPM in 4/4. Open Sound → Drums or Sampler → World Rhythms → Break Beat · 8 bars. Listen, change Feel and keep the new sampler. Add preserves the song clock. At other meters the pattern still contains eight four-four cycles.
2. In Film Director → Video Sampler, open a linked movie sampler. Choose Echoel Layer. Add a percussion track from the picker or the rhythm page. Select Center blend. Up to eight tracks can share the mix, with at least one linked movie. At a percussion corner the first active video can continue.
3. Try Follow played notes with a lower-zone controller. Pitch, slide and pressure move the available axes. Enable the local 3D wireframe. Map breath to pan, then enable local body pan. Body routing starts no sensor. It stays out of the mix take and external picture. Existing level mappings and fader automation block a new layer recording. Use the pan route for this rehearsal.
4. Start Arrange, record a layer pass and keep it after stopping. Keep Mix and Cut Film creates editable fader lanes and a strongest-picture cut in one undo step. Restore the playhead to the first bar of the music. Open Film Director → Music Clips → Echoel Layer. Choose Field alone or include arranged footage. Choose Prism or another supported look. Spatial headphone mix renders spatial cues to stereo AAC. A separate whole-film IAMF export remains available in Export Video.
5. Tap Render 8-bar Reel. The generated clip uses the full mix. The opening pair of bars shows the mix, followed by two bars each for up to three arranged parts, with repeating highlights for fewer parts. The mix line measures the actual mix. Other lines reflect note activity or region coverage and authored faders. Track names and live readings are omitted. Saved automation and recorded motion can affect the output. Preview, share manually or resample up to 30 seconds into eight linked video pads. The sampler uses the decoded stereo movie and keeps the original song intact. The temporary MP4 is cleared on leaving Music Clips. Use Share MP4 to keep a separate file.

## Verification

Run the Core, DSP and Engine suites. Focus on LayerReelPlan, LayerReelDrawing, WorldRhythm, VideoPadMix, WorldKitExpression and VideoPadSignal. Run Support/MediaAcceptance/run.sh on an Apple runner with Metal. The simulator fixture builds an expressive kit with a breath mapping and a spatial path, saves and reopens it, renders an eight-bar clip, checks all decoded timestamps, resamples it, and performs Undo. Independent FFmpeg checks cover both channels, picture movement, 384 frames and 614,400 expected samples at 48 kHz. A simulator without Metal reports this as unavailable.

## Five iPhone checks before promotion

1. Does Break Beat reopen with the same timing and stereo sound after editing pads, transposing a note, undoing and reopening?
2. Can two held controller notes change bend, slide and pressure independently through a loop wrap and a disconnect without a stuck voice?
3. Does losing the breath source leave the tempo unchanged and the local layer stable, with no live reading on the projector or in a kept take?
4. Can a performer blend a video and percussion, record an editable film and reverse both edits with one Undo using VoiceOver and large text? Check Still, Low Flicker, Reduce Motion, headphones and an output change.
5. Do both picture modes remain synchronized on the iPhone, with safe cancellation, a previous verified clip preserved after failure, audible stereo playback and eight new playable pads after resampling? Check 2, 4 and 8 layers for dropouts, temperature and memory.

No social publication or Apple distribution is triggered by rendering a reel. Hold promotion if the movie fails independent decoding, if a private signal crosses destinations, or if device checks find a dropout.
