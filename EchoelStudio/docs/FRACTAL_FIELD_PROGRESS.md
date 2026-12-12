# Field / audiovisual expansion — first bounded fractal implementation

Date: 2026-12-12. Baseline: 8adc6e4b087f999e13c22c9602c03b9e589d98a2. Scope: AV-03 / AV-04 of the proposed plug-in format matrix in #635, existing ST-045, ST-087, ST-172, ST-173. No changes to existing FieldPattern IDs, AU identities, saved project schema, or public claims.

## Inspiration boundary

The founder supplied a landing-page screenshot describing 3D fractal exploration, deep zoom, GPU path tracing, audio sync, mesh import and VR, and a recording demonstrating a visualizer with live parameter control and EQ-band audio mapping. These are functional ideas, not a licence to copy code, presets, meshes, art or product names. No claims about the external products beyond the supplied material.

## Fractal Lab on the integrated candidate

The parent is #637 at fc0f3356. Open Field in full screen, choose **Fractal Lab**, select **Tide**, **Prism** or **Ember**, then tap **Render**. Use **Pin A** to keep a still while exploring another setting. Render again to compare A and B. **Share PNG** exports the visible still on an explicit tap. A is temporary. Render requests save local settings and opening the lab can recover the older scene data. No song migration or new permission is required.

| In the lab | Implementation | Remaining check |
|---|---|---|
| Shape and transforms | The four optional operations mirror, roll, twist and fold run from top to bottom. Arrows reorder them without dragging. | Exercise large text, VoiceOver and the step buttons on a phone. Free wiring and branching remain open. |
| Camera | Perspective or equidistant fisheye, view angle, orbit, zoom, thin lens and manual or centre-ray focus. A miss keeps the previous distance. | Check framing on a device. Choose four or twelve samples and raise aperture for depth of field. |
| Light | Colour, edge light, exposure, haze, four ambient occlusion probes and an optional single indirect ray. | This is a bounded CPU effect. GPU path tracing with multiple bounces remains open. |
| Render | Preview uses 160 × 120 at one sample, Fine uses 256 × 192 at four and Final uses 384 × 288 at twelve. The primary ray takes up to 32–160 steps as selected and the secondary ray up to 48. A bilateral filter can reduce noise on multisample images. | Check latency, device temperature and audio under load before considering larger or moving frames. |
| Progress and sharing | The worker checks cancellation per row and pauses between batches. A generation token protects the previous complete image. | Check Pause, Resume, Cancel, backgrounding and PNG round-trip on iOS. |

### Evidence for this change

Run `swift test --package-path EchoelStudio/Core --filter Fractal` from the repository root. The nine new tests cover pixel changes, operation order and bypass, malformed settings, legacy data, focus hits and misses, lighting, denoising, row resumption and cancellation. The Swift 6.2.3 Linux run passed 15 fractal tests. One Metal readback test requires an Apple GPU. The existing Metal reference uses the original scene parameters only.

The sample strip was rendered from the Swift CPU code. For each of the three looks, start with `FractalShot.preset(look)`, set `samples = 12`, `aperture = 0.07`, `focus = 2.9`, `bounce = true` and leave denoising enabled. Use a 384 × 288 `FractalFilm`, call `advance(rows: 6)` until finished and read `rgb8()`. The strip places the three sRGB frames side by side. These are rendered pixels. iOS controls, sharing, the Metal backend and live stage output have separate acceptance checks.

## Original scene implementation

### Evidence matrix

| Capability | State on this candidate | Independent gate |
|---|---|---|
| Three original 3D distance-field forms | LOCAL_CPU_TEST_PASS | Actual rendered 320x240 RGB8 stills; distinguish hits and misses; finite colour; bounded 96 steps |
| Scene, camera, colour and detail | LOCAL_CPU_TEST_PASS | Codable roundtrip, fractional zoom 0...6, malformed/large values clamped |
| Bass/mid/high sample-clock mapping | LOCAL_CPU_TEST_PASS | Four rates, valid/future/stale values, seek/reset, Reduce Motion neutral; host FFT/feature adapter not connected |
| Metal compute kernel | SOURCE_CANDIDATE | Compile and actual CPU/GPU pixel readback on Apple GPU; Linux test explicitly skipped |
| Fractal Lab full-screen entry | SOURCE_CANDIDATE | Swift parse only; iOS build, installed navigation, cancel, accessible controls and image inspection open |
| Native live Field integration | PROPOSED | Shared snapshot/timebase, decoded full-frame flash gate, Reduce Motion, 30/60fps adaptive detail, RT/thermal check |
| Extreme deep zoom | PROPOSED | Current 64x FOV zoom only, no arbitrary precision; develop reference orbit and precision/error strategy |
| GPU path tracing | PROPOSED | Current ray marching and simple lighting are not path tracing; add progressive accumulation, materials, lights, denoise with reproducibility |
| Mesh import | PROPOSED | Bounded local OBJ/glTF/appropriate Apple import; validate geometry, sizes, coordinates, textures, licence and memory |
| Stereo VR / visionOS | PROPOSED | Per-eye projection, tracking, comfort, frame time, physical device |
| Timeline/MIDI/DAW automation, scene morph | PROPOSED | Canonical scene/state migration, host event and offline frame PTS fixtures |
| AUv3/VST3 and actual visual/VJ adapters | PROPOSED | Reuse the same scene contract; AUv3 has visual UI, not video buses. OFX/FFGL/ISF actual video/shader adapters with decoded output. |

Local verification used Swift 6.2.1 Linux, strict concurrency and warnings-as-errors module compilation. A temporary package containing exactly the four new Core source/test files ran 7 XCTest cases: 6 passed, 1 skipped (Apple GPU). No full EchoelCore or iOS build claimed. Exact tested blob IDs: FractalScene.swift 2f7156dd2cb7f344a1cb909d7ad80e13e2811a17; FractalMetalProgram.swift 22ae5895728394bcbb5ca627f967af422dbea76d; FractalSceneTests.swift b24c5f2021fde9b4ff620f1f1b2e8ef352e50a1d; FractalMetalTests.swift 023c22bfd135a4525617a50466b606f9fd97dfc2. The stills were generated with the same CPU renderer before the GPU-uniform method was added, which did not change pixel arithmetic. On that one Linux run at 320x240, including output writes: bulb 589.9 ms, sponge 191.9 ms, orbit 364.7 ms. Not a device benchmark or speedup claim.

The original lab is explicitly manual still-only, with row-level cancellation, off-main worker, stale delivery guard, local settings, sliders and stepper alternatives. No GPU waits or rendering on the audio thread. It does not expose a new live pattern before visual safety acceptance. Native GPU source is deliberately not yet enabled in the production renderer. Existing Field and stage behavior remains unchanged when the lab is not open.

## Next bounded acceptance

1. Run existing Linux Core/DSP/Engine gate and Apple Core/iOS compile; verify the source blobs and no regressions. Compile the Metal kernel and read its actual output versus CPU reference.
2. Connect a bounded timestamped FFT/band snapshot, never PCM/GPU work in the audio callback. Prove mapping and seek/reset, host automation, latency and non-blocking audio while visuals drop frames.
3. Use existing VideoFlashWatch on actual composed frame pixels including transitions, geometry, palette changes and export. Limit animated rates, respect Reduce Motion and actual accessibility. Until then retain still-only mode.
4. Integrate GPU render budget and scene morph; add independently checked zoom, materials/path tracing, mesh and VR incrementally, each with a measured gate. No format or release promotion until the specific host/build passes.
