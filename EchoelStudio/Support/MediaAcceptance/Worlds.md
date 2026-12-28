# Four worlds in Field and Film Director

Use **Field → Looks → Quick Looks** for a live performance. Each entry reuses the Field renderer and its existing sound, display and motion limits. A/B restores the previous selection. On entry, **Film Director → Visuals → Vier Welten** offers a button for the exact Field choice if the meter is off. Accept it to create a film interpretation. The editor receives a stable ID. A live picture, sensor readings and the master bus stay in Field.

| World | Native live look | Director shot | Starting point |
| --- | --- | --- | --- |
| Weltatem | Aurora and rings | Layered membranes, scattering, particles | Let a full turn breathe across a single 12.8 s shot. |
| Elbe | Water and thin film | Sky, tidal waves, port and moving reflections | Start at 0% fantasy for dusk, raise it for the nocturnal scene. |
| Genesis | Standing waves and thin film | Faceted minerals, occlusion, mountainous basin and reflected light | Use the phase slider to place the strongest silhouette at a cut. |
| Infinity | Rings and depth | Perspective through repeating vaulted arches | Keep a common phase for seamless forward travel. |

## Elbe underwater shot

Choose **Elbe · Tiefenstrom** for a full turn. To dive beneath the surface in just one shot, select **Alle vier im Schnitt**, tap a slot, choose **Nur die aktuelle Szene**, then tap **Elbe · Tiefenstrom**. Use **Rückgängig** to restore the previous shot. Neither the four Field offers nor the default four-shot sequence changes.

The variant uses the existing Director timeline, shader cache, envelopes, privacy controls and export paths. A pixel traces back through four finite-core vortices and two shears. The area-preserving maps are analytic, so scrubbing works in either direction without replaying particle history. The effect depicts suspended sediment in moving water. It does not solve the Navier–Stokes equations or estimate environmental conditions. Fantasy alters the twist and palette. Bass shapes the suspended blue material, mids change the mineral highlights, and treble lifts the particles. Time alone yields a seamless 384-frame turn at constant levels and phase settings.

The new shot ID is `strom`. Use this revision or newer to reopen a project containing it. Older editors reject unknown shots. For earlier builds replace that variant with **Elbe** before saving a separate copy.

## Shoot and edit

1. Select **Alle vier im Schnitt** for a sequence or tap a world for a full turn. The four animation slots start at frames 0, 96, 192 and 288. They are independent of title edits. Use the scene buttons and choose one scene or all four before changing world, fantasy or start offset.
2. For photographic detail use a cleared, stable video with a clear subject. Select **Eigenes Video öffnen** and then a world. Start with **Licht über Video** at 10–25%. This screen blend adds light. It cannot infer geometry, mask foreground subjects or recover clipped highlights. For an original procedural plate use the world alone. Review the edges after any match cut.
3. For sound control choose a local mono or stereo WAV. The first 12.8 seconds drive three smoothed envelopes. The 180 Hz and 3 kHz splits use per-channel energy. Only 384 RGB-like three-byte control samples are stored. No file names, sources, sample data or sensors are added. Rendered video is silent. Match it with the same passage in Arrange for final sound. For a strict loop, inspect the first and last audio levels or unlink the envelope.
4. Save **Projekt und Export → JSON sichern** to keep an editable shot. Use PNG for a clean plate, scroll HTML for a local interactive review, or silent 1080 × 1920 MP4 for a phone edit. WebGL 2 is required for worlds and the built-in MP4 path needs H.264 WebCodecs. External video is excluded from PNG and scroll HTML. Scroll files include project text and any active envelope.
5. Under **Fassungen**, label a snapshot and record the source and review note. Search by title, world, state or note. Updating a note keeps the stored cut unchanged. Save the collection before closing. Reopen it with **Hinzuladen**. Resolve name collisions before merging. Reselect external footage manually and verify the source against the note. “Ausgewählt” is a private review state, never permission to publish.

## Verification

Run `node EchoelStudio/Web/Tests/worlds.cjs` and the existing browser suite. The browser test reports whether WebGL rendered or only the missing-GPU recovery ran. Test **Reduce Motion**, app backgrounding, cancellation, retried file saves, the Field suggestion, screen rotation and a full H.264 decode separately on iPhone. Check the real display for flashing, motion comfort, heat and dropped frames before performance. These recipes do not certify a flash rate. No account, model, tracking pixel, third-party media or upload is part of this feature.
