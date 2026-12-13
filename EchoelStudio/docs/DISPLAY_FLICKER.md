# Field and preview flicker reduction

In **Field → Looks → Display**, automatic smoothing is active by default. Turn on **Low Flicker** to reduce movement and compress highlights continuously. When the system [Dim Flashing Lights preference](https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilitydimflashinglights) is on, the menu shows **Low Flicker · System**. Turning that system setting off restores the previous local choice. Reduce Motion remains independent.

The setting lives on the device. It leaves the song, tempo, sound, streams, exported pictures, stage lighting and display brightness controls alone. It uses no camera, device identifier, body measurements or network. A connected Field window reads the same preference and keeps its own timing state.

## What changes on screen

- Each preview observes intervals between draw callbacks. A jittery or very slow cadence gradually reduces contrast. A return to steady callbacks holds the reduction for one second of bounded steps, then fades it out. A stall cannot spend more than 1.25 estimated intervals or 33.3 ms of Field motion on the next draw. An internal level control previously allowed a 0.06 step after a long gap. Following steady 60 Hz callbacks its limit is now 0.0125 or less.
- The Metal Field and the composite video preview apply the same curve once, after blending. At full strength the largest linear sRGB channel is at most 0.08 before output rounding. Very red colours approach an equal-luminance grey. Near-black colours also approach grey to avoid isolated red codes. Automatic operation blends towards this result and preserves the original colour at a steady cadence.
- The plain video view limits layer opacity over black. This path has no per-pixel colour correction. Both film paths keep the existing decoded-frame checks on real time. The Canvas fallback uses bounded brightness steps and a still image in Low Flicker. Meters use the existing reduced-motion mode.
- The draw clock measures app scheduling. Panel PWM, a projector's light engine, temporal dithering and the physical refresh cycle require optical measurement. No medical or whole-screen conformance claim follows from the numerical limits. [W3C guidance](https://www.w3.org/WAI/WCAG22/Understanding/three-flashes-or-below-threshold.html) distinguishes general flashes, saturated red, visual extent and time.

## Verification

Run the following from the repository root.

```sh
swift test --package-path EchoelStudio/Core --filter 'DisplayFlicker|Field|VideoFlash|VideoFramePresentation|ExportFlash|LightShow|Chladni|FlashLimit'
bash EchoelStudio/Support/CI/release_checks.sh
```

The timing tests inject steady 24, 30, 48, 50, 60, 90 and 120 Hz schedules, missed callbacks, time discontinuities, rapid preference changes and an irregular schedule. These are synthetic inputs. An off-screen Metal test checks actual sRGB bytes against the reference on a supported Apple GPU. A skip leaves that check open.

Before device acceptance, check the following with a steady scene and a normal song. Keep provocative test patterns off public displays.

1. With VoiceOver, change the local setting, switch the system preference on and off, reopen the app and confirm the local choice survives. Check window, full screen, grid, meter, plain video and composite, including the first frame after backgrounding.
2. Check on a phone, a tablet and an external screen. Record the device, OS, brightness, route, power mode, measured draw intervals and any frame drops. Confirm the preview never replaces the source in a saved file and the audio timeline keeps running.
3. Analyse captured output for frame changes. Independently compare emitted light from a static reference and the same scene using a calibrated high-speed photodiode at several brightness levels. Keep optical results separate from frame data. A screen recording cannot establish the panel waveform.
