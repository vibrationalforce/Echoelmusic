# Manipool8 / Whirltool: front panel

Whirltool is the motion-filter unit. Tape stays a separate effect. Neither the internal unit ID nor the AUv3 subtype or parameter addresses change.

## Editable Blender workbench

From this directory, with Blender installed:

```sh
blender -b --python-exit-code 1 --python build_scene.py -- --blend ./Manipool8-Whirltool-Workbench.blend
```

The Python source creates original, independently editable geometry, materials, lights and a front camera. No downloaded textures, generation service, stock or reference-image pixels. The Blender pointer is only a geometry placeholder; the scene is a technical design proof, not a functional plug-in or a release asset. Use `--qa-preview ./qa.png` only for local inspection.

## Native fronts

- Studio **Effects → Add Effect → Whirltool** and the **Whirltool AUv3** inside a host use the same material-inspired header. The reachable units and saved sessions keep their identifiers.
- Cutoff, Resonance, Filter, Curve, Cycle, Curve Depth and Mix are on the front shelf. More Controls keeps the remaining parameters in their original order. Studio still uses the existing parameter writer, automation, MIDI Learn and number input. AUv3 still writes the host parameter tree.
- The readout is the last applied cutoff after modulation, not output level, a nominal frequency or a VU meter. The audio path publishes one scalar after a rendered host block, without buffers, timers or view work on the render thread. A unit that is no longer rendering, or is bypassed, shows no live pointer. Reduce Motion hides the graphical pointer, not the numerical readout.

## Device and host acceptance

1. Open a track insert and an AUv3 insert separately. Feed dry audio and enable Whirltool. Set Curve Depth and Envelope Depth to zero: Live Filter Cutoff must converge to Cutoff. Then use a slow curve to see and hear it move. For a stable envelope check, set Cutoff to 440 Hz, Curve Depth to zero and Envelope Depth to +1 octave. After sustained half-scale input, expect about 622 Hz while the knob stays at 440 Hz. The 15 Hz screen reading samples the filter and is not suitable for judging the speed of a fast audio-rate sweep.
2. Bypass and stop the host. A stale/bypassed reading must disappear. Resume and confirm the new frequency. Check one-handed editing, VoiceOver names and values, large text, Reduce Motion and a narrow host window. Verify retained controls under More Controls.
3. Save, reopen and automate Cutoff in the host; verify retained parameter addresses and state. In Studio verify exact-value entry and undo. Compare render budgets before and after with the same project and host settings.
4. Any promotional shot needs owner review and a real functioning build. This source is not published media.
