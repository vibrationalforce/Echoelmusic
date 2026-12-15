# Mixer layout verification for the next internal iPhone/iPad beta

Scope: [ST-020](../FEATURE_MATRIX.md) mixer and ST-034 camera pulse. The mixer keeps its camera
guidance in the existing transport pulse slot, with one full-text sheet. Camera state no longer
adds or removes a row there. The slot keeps the same width and height when the camera is off,
starting, acquiring or locked. Outside the mixer, existing inline camera guidance is unchanged.

All channel headings reserve two lines and are followed immediately by the primary fader and
meter; optional sends, spatial, routing and master automation stay in the same scrollable strip
below its level/pan controls. No audio, parameter range, precision, mapping, sensor or song
format change. The change addresses camera-cue reflow, not every possible window-size change
or other banner from the operating system.

## Device gate (not implied by Linux source checks)

1. Open a scratch song with an Instrument, an Audio track, a Return and the Master. Use both
   a one-line and a two-line track name. In portrait and landscape, compare rail tops, thumbs
   for matching levels, and meter tops. Check horizontal scrolling as well as vertical access
   to sends, FX, 3D object, routing and master automation. Repeat on iPad split-width and with
   an accessibility Dynamic Type size.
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
