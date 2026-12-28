# Slice an original sample in Studio
1. Add your own audio file to an instrument running the Sampler. Open Sound and tap **Prepare Slices**.
2. With the transport stopped, tap a numbered pad to listen to up to two seconds of the original audio from that boundary. The preview does not apply the pads, change the song, write a recording, or feed exports. Audition is disabled during recording and streaming; leaving the view stops only its own audition.
3. Choose whether to write the pattern, then **Add Pads and Clip** or **Apply Pads**. The existing slicer commands create playable MIDI pads and, optionally, an editable pattern after the last clip, as a single Undo action. There is no new file format or synthesis engine.

Device acceptance (not implied by CI): on iPhone with VoiceOver and the largest text size, audition three non-adjacent slices of an asymmetric stereo water recording, then discard. Independently compare saved song and export to a no-preview control. Repeat and add the clip; compare pad MIDI notes and sample boundaries, save/reopen, then in a fresh unsaved mutation repeat Add and verify one Undo. Try replacing the sampler file while analysis is pending, then try changing songs, starting transport, recording or streaming. Nothing may apply to another song or reach a stream. Compare render budgets before/after. Preview uses the raw source, not a resynthesis or per-pad tuning preview.

This change does not add multiple synthesis engines on one track, a new modulation graph, transport capture, or third-party assets. The release branch and TestFlight marker are separate.

## Gesture-free modulation routing

Open a track's **Modulate → Add Modulation Route…**. Choose Source, Target and signed Strength. Cancel does not edit the project or ask for sensors; Done adds or updates one route in one Undo step. Existing Mapping Presets, route lanes and source permissions remain separate. Only targets the existing studio graph supports are offered. This is not a standalone Manipool8 AU or a free-form modular patcher.

With the physical iPhone, use VoiceOver to select Bar LFO → Pan at −25.5%, check that only the intended track moves and Undo restores the previous state. Pick an unavailable camera source without authorizing the camera: no permission prompt and no modulation until the source is explicitly enabled and valid. Switch songs with an open draft and verify no route reaches the new song.
