# Display controls for Studio 1.0 (10102)

Open **Song → App → Display** or **Field → Looks → Display**. Image level and preview choices stay on this device. They do not change the song, audio clock, stage lighting, stream encoder, export gains or system brightness. A mirrored screen still mirrors the local workspace. A separate external Field has its own renderer.

| Control | Effect |
| --- | --- |
| Image level | Original, 80, 60, 45 or 30 percent. A black overlay shades the workspace over 1.8 s. The number describes the app mix. It is neither nits nor a PWM duty cycle. System surfaces, menus and presented sheets can remain bright. Return to Original if labels become hard to read. |
| Fine Tune · Static Grey | A still neutral patch over black with the same overlay, a one-point stepper from 30 to 100 and an undimmed Done button. Only use an external sensor to infer light output. The patch stops local previews. |
| Black Studio · tap to return | Covers this window in black, leaving audio and the separate stage running. Tap anywhere, activate Show Studio with VoiceOver or press Escape. Input stays intercepted through the 1.8 s return. The cover is transient. System overlays and alerts can appear. This does not power down the panel. |
| Low Flicker | Reduces movement and compresses bright peaks. Off keeps automatic adaptive smoothing. Reduce Motion remains independent. |
| Previews Off | Stops the Field including its separate display, meters inside the Field and both video previews. The eye on the video card is a shortcut. [Dim Flashing Lights](https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilitydimflashinglights) forces this state while enabled. It preserves local choices. Other Studio controls, lamps and haptics remain independent. |

## Physical limits and optical comparison

[Apple's brightness property](https://developer.apple.com/documentation/uikit/uiscreen/brightness) exposes a main-screen level. It gives no phase reference for an inverse pulse. The app never writes it. [Display Pulse Smoothing](https://support.apple.com/de-de/guide/iphone/iph3e2e1fb0/ios) is a system option on supported newer phones. The iPhone 16 Pro Max is outside that list. A [measured 16 Pro Max](https://www.notebookcheck.com/Test-Apple-iPhone-16-Pro-Max-Viele-kleine-Verbesserungen-fuer-das-Top-Smartphone.898518.0.html) showed 240 Hz at minimum and 480 Hz slightly above. The crossover is not a universal slider setting. In a [controlled OLED experiment](https://pubmed.ncbi.nlm.nih.gov/41411543/), the visible stroboscopic effect varied with luminance, frequency and duty cycle. No single frequency proves comfort or safety. No inverse flashes, phase guessing, camera estimation, model lookup, telemetry or health inference.

1. With the phone fixed and a fast, linear, DC-coupled photodiode shielded from room light, record the same spot in the middle of Static Grey. Keep the same orientation, ambient light, white point, display settings, power mode, sensor bandwidth, gain and sampling rate. Record auto-brightness state and avoid drift. Log the device and OS locally.
2. A uses the usual comfortable system level and Original. B tests another comfortable system level, e.g. slightly above minimum if A is at minimum. Use the app stepper to match mean optical output. Wait for the overlay and panel to settle. If the level is uncomfortable, stop. There is no need to test at maximum brightness.
3. Alternate A/B at least three times. For this engineering comparison collect at least one second each at 20 kSa/s or higher with suitable anti-alias filtering. Check the detector bandwidth, dark offset, noise floor and clipping separately. Aim for mean readings within 5% and compare only with the same setup. These are local protocol choices. [CIE TN 012](https://cie.co.at/publications/guidance-measurement-temporal-light-modulation-light-sources-and-lighting-systems) is guidance for lighting measurements, not certification of a phone.
4. Record mean, modulation depth (max − min)/(max + min), RMS deviation divided by mean, and spectrum. Check harmonics and low-frequency envelopes. A smaller peak-to-peak value alone is insufficient. Verify any improvement again on representative content and a different grey level. Retain the original choice if results depend on a single trial.

## What changes on screen

- Each preview observes intervals between draw callbacks. A jittery or very slow cadence gradually reduces contrast. A return to steady callbacks holds the reduction for one second of bounded steps, then fades it out. A stall cannot spend more than 1.25 estimated intervals or 33.3 ms of Field motion on the next draw. An internal level control previously allowed a 0.06 step after a long gap. Following steady 60 Hz callbacks its limit is now 0.0125 or less.
- The Metal Field and the composite video preview apply the same curve once, after blending. At full strength the largest linear sRGB channel is at most 0.08 before output rounding. Very red colours approach an equal-luminance grey. Near-black colours also approach grey to avoid isolated red codes. Automatic operation blends towards this result and preserves the original colour at a steady cadence.
- The plain video view limits layer opacity over black. This path has no per-pixel colour correction. Both film paths keep the existing decoded-frame checks on real time. The Canvas fallback uses bounded brightness steps and a still image in Low Flicker. Meters use the existing reduced-motion mode.
- The draw clock measures app scheduling. Panel PWM, a projector's light engine, temporal dithering and the physical refresh cycle require optical measurement. No medical or whole-screen conformance claim follows from the numerical limits. [W3C guidance](https://www.w3.org/WAI/WCAG22/Understanding/three-flashes-or-below-threshold.html) distinguishes general flashes, saturated red, visual extent and time.

## Verification

Run the following from the repository root.

```sh
swift test --package-path EchoelStudio/Core --filter 'StudioDisplayPolicy|DisplayFlicker|Field|VideoFlash|VideoFramePresentation|ExportFlash|LightShow|Chladni|FlashLimit'
bash EchoelStudio/Support/CI/release_checks.sh
```

The timing tests inject steady 24, 30, 48, 50, 60, 90 and 120 Hz schedules, missed callbacks, time discontinuities, rapid preference changes and an irregular schedule. These are synthetic inputs. An off-screen Metal test checks actual sRGB bytes against the reference on a supported Apple GPU. A skip leaves that check open.

Before device acceptance, check the following with a steady scene and a normal song. Keep provocative test patterns off public displays.

1. With VoiceOver, confirm one-point steps and Done at the largest text size. Use Black Studio while playing, check for unwanted instrument input on repeated taps and confirm that the external Field continues. Confirm that Previews Off stops it. Change the local setting, switch the system preference on and off, reopen the app and confirm the local choice survives. Check window, full screen, grid, meter, plain video and composite, including the first frame after backgrounding.
2. Check on a phone, a tablet and an external screen. Record the device, OS, brightness, route, power mode, measured draw intervals and any frame drops. Confirm the preview never replaces the source in a saved file and the audio timeline keeps running.
3. Analyse captured output for frame changes. Independently compare emitted light from a static reference and the same scene using a calibrated high-speed photodiode at several brightness levels. Keep optical results separate from frame data. A screen recording cannot establish the panel waveform.
