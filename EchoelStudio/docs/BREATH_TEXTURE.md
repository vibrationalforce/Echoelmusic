# Breath Texture in Studio

1. Open Instrument → Body Voice. Turn on the existing playable Body voice and choose **Add Breath Texture**.
2. Play the pad. Only if you want to use an estimate, explicitly enable Camera Pulse or a compatible heart-rate strap in the existing Body source menu. No new sensor, entitlement, background access or model is requested by the route.
3. When the estimator produces a usable breath value, the filter opens by up to 18% of its normalized range. A squared curve gives a gentler bend near the bottom. Missing or expired breath contributes zero; the stored or automated cutoff and any other active routing remain in effect. The synth has its existing cutoff glide. This is not a measurement of respiratory health.
4. Undo removes the add as one edit, or manage the route with the existing modulation controls. An existing Breath → Filter mapping is not duplicated, enabled or overwritten.

No pulse waveform or breath samples are recorded or added to the song by this feature. The project saves the mapping settings. Offline render does not read a live breath input. Existing routes, the body source-selection rules and clocks do not change.

Acceptance on a real iPhone (not implied by package tests): using VoiceOver, add the route with sensors off and check for no permission prompt; hear the same held note before and after the edit with no signal; deliberately enable a compatible source; use a usable signal and then interrupt it; compare the held audio and cutoff transition to the source-off baseline; verify one Undo, source-switch behavior, and identical WAV export before and after a breath session for the same deterministic fixture. The app does not infer a breathing rate when no trustworthy estimate is available.
