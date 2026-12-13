# Acoustic Morph XY

Choose Instrument → Sound → Acoustic Morph XY → Nylon String, Steel String, Marimba or Glockenspiel. Play a note. Tap the pad to place the sound, or enable Drag to morph and play across it. The four buttons change only the two coordinates. Choosing a factory sound also sets Character, cutoff and release.

| Position | String at X = 0 | Bar at X = 1 |
| --- | --- | --- |
| Y = 1 | Steel | Glockenspiel |
| Y = 0 | Nylon | Marimba |

The track's Sound panel also has two numeric fields, MIDI Learn and optional body mappings. A pad gesture groups both axes in one undo step. While writing during playback, both automation points use the same tick. The synth Audio Unit exposes the pair as rampable parameters 22 and 23 and offers its own pad. A host controls how it records and undoes AU parameter changes.

## Signal path

The engine is appended at index 11. The existing oscillator Morph remains at 4. The four sounds join the factory list at its end and are searchable through the Genesis landscape. Their names describe intended timbres. They are original, hand-tuned approximations without sampled instruments or fitted measurements.

One voice holds a fundamental, eight stretched string partials, three upper wood modes and four upper metal modes. Pitch, temperament, slides and bends use the same increment as the rest of the synth. Two smoothed controls change the mixture and energy loss without resetting phase. The contact depends on velocity, Character and a deterministic per-strike variation. Three fixed band-pass resonances colour the string path. An optional Room insert gives the instrument a separate stereo environment. The existing convolution path is for baking and export.

The string model omits bidirectional bridge coupling. The bar approximation omits a full mallet collision and resonator tubes. The acoustic models do not simulate bow friction or airflow. The pad is one track control, not an independent two-axis controller for every MPE note.

## Evidence and limits

Run the package tests from EchoelStudio. The targeted checks include AcousticMorphTests, InstrumentTests, StoredNamesTests, FormatGoldenTests, TexturePlaybackTests, SynthKernelTests, EngineLoudnessTests and KernelParameterContractTests. The invalid engine sentinel moved from 11 to 12. All historical example documents are unchanged.

Before device acceptance, check long drags and scrolling with VoiceOver, very large Dynamic Type, a switch of songs mid-gesture, the synth in an AU host, and timing under sustained load on hardware. Compare level-matched takes of real instruments with the models at several velocities and pitches. Spectral agreement at selected modes cannot establish perceptual realism.

## Technical references

- [Ducceschi, Russo and Webb, DAFx 2026](https://www.dafx.de/paper-archive/details/KZ0Ws85vmVK5-Tceo9RZ1w) modelled 65 guitars with measured bridge and radiation responses. This motivates a separate body path and a future fit to authorised recordings.
- [Rucz et al., JASA 2021](https://doi.org/10.1121/10.0004216) coupled mallet excitation, bar modes and air resonators. The current model separates excitation from modal decay.
- [Wilkinson, Reiss and Stowell, DAFx 2017](https://dafx.de/paper-archive/details/ieV4kwal_pSvSYf4Rg2dug) explored learning excitation and modes from recordings for controllable synthesis.
- [Ducceschi et al., DAFx 2026](https://dafx.de/paper-archive/details/BZvkKHP0soUYwChHf6Y4_A) extracted modal room parameters and early reflections from a collection of impulse responses. The current Room effect uses the existing feedback delay network.
