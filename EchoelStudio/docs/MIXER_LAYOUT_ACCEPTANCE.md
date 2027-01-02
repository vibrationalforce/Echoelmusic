# Mixer layout verification for the next internal iPhone/iPad beta

Scope: [ST-020](../FEATURE_MATRIX.md) mixer and ST-034 camera pulse. The mixer keeps its camera
guidance in the existing transport pulse slot, with one full-text sheet. Camera state no longer
adds or removes a row there. The slot keeps the same width and height when the camera is off,
starting, acquiring or locked. Outside the mixer, existing inline camera guidance is unchanged.

A strip holds a channel's name, fader, meter, level readout, pan, mute, solo and **Details**, in the
same rows everywhere, so every fader has one height and takes the height the view has, whatever the
number of returns. The master stands beside the scrolling tracks. **Details** holds effects, sends,
routing, 3D object, body mapping and the master's automation and modulation: beside the strips from
700 pt of width on, over them below that. No audio, parameter range, precision, mapping, sensor or song
format change. The change addresses camera-cue reflow, not every possible window-size change
or other banner from the operating system.

## Device gate (not implied by Linux source checks)

1. Open a scratch song with an Instrument, an Audio track, a Return and the Master. Use both
   a one-line and a two-line track name. In portrait and landscape, compare rail tops, thumbs
   for matching levels, and meter tops. Scroll the tracks sideways, open **Details** of a track and of
   the master, reach sends, FX, 3D object, routing and master automation, and close them: the same
   strip must be in view. Repeat on iPad split-width and with an accessibility Dynamic Type size.
   With VoiceOver, Details takes the focus to its heading and Done returns it to the strip.
   With the Field window in a lower corner, scroll up until the master's Details button and the
   last control inside Details come clear of it.
2. On Camera, go to Mixer and observe starting, finding pulse, lock and loss. With Write
   enabled on the scratch song, hold a fader stationary without first moving it. Rail/meter
   position and scroll offset must not shift at cue transitions; the song level and its
   automation points must not change. Repeat with an active drag and a hold, then finish the
   gesture and verify one Undo. Also verify the camera-off case and a denied permission.
3. In Mixer, open **Camera pulse help**. In landscape with no room for status words, the
   question-mark icon opens the full camera text. Verify Done returns to the same strip
   and Settings is available if denied. Under VoiceOver, focus the help control and read
   the current status without needing to touch and hold. Then reach the fader by heading,
   make an adjustable action and enter an exact number on the level readout. Verify that
   fader adjustment and Play/Record remain reachable with no camera or help open.
4. Switch out of Mixer and verify the existing inline cue can still be found. Repeat with
   Bluetooth strap to verify its reading (not a camera-help affordance).

## Separate platform roles and gates

| Platform | Role | Separate acceptance, not provided by this change |
| --- | --- | --- |
| iPhone/iPad | Primary editable workspace and transport | Rotation, size class and Dynamic Type device tests above |
| visionOS / XR (ST-101) | Place spatial objects in the session | Native focus and hand/pointer controls, Reduce Motion, accessibility fallback and actual device validation |
| Watch (ST-036, ST-103) | Paired Play/Stop remote, not a full mixer | Reachable paired-device commands, acknowledgements, retry/reconnect and no duplicate transport actions |
