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

## Resonant Detail and Echoel Resonance

Resonant Detail is the continuous synth AU parameter at address 24. The four original sounds default to zero and keep their original excitation and mode sums. Four appended factory sounds use the new control. They are also available through Genesis.

| Sound and movement | Start X, Y | Full crest X, Y | Role |
| --- | --- | --- | --- |
| Chamber Harp | 0.025, 0.19 | 0.20, 0.84 | A soft pluck opens into a brighter string |
| Bronze Strings | 0.04, 0.92 | 0.86, 0.69 | A bright string crosses into a struck tone |
| Hollow Wood | 0.94, 0.035 | 0.08, 0.27 | A short wooden strike moves to a softer pluck |
| Glass Bells | 0.96, 0.97 | 0.66, 0.09 | A long ring becomes shorter and darker |

In a stopped song, place the playhead, choose an acoustic sound and open **Resonance · 16 beats** below the XY pad. Pick a path, depth and one to eight phrases. **Add Resonance to both lanes** writes ordinary automation with one Undo. The first phrase starts on the 16-quarter grid at or before the playhead. X and Y start and end at the current manual pad position. The path chooses the destination only. Gentle travels 40 percent of the distance. Each phrase uses 64 linear segments on the 960 PPQ grid. The maximum analytical interpolation error per axis for this cosine is below 0.00061. An existing X, Y or Engine lane blocks the whole proposal.

The transport view samples the same 16-quarter cosine directly, including after a loop wrap or a seek. There is no dependency on a private session. The track still accepts its own explicit MIDI and modulation routes. A host sees ordinary parameters, without a new unit, transport, permission or purchase.

### What comes from measurement

- [Woodhouse et al., 2012, equations 2–4 and Table I](https://doi.org/10.3813/AAA.918531). The string stretch and internal loss coefficients for new nylon and steel strings use the six open-string measurements. The nearest lower open pitch in standard guitar tuning selects a register, with the two outer registers extending to the keyboard limits. This is a pitch proxy for a string, without fret or fingering data. The nth ratio is normalised by the fundamental so changing the material does not detune A4. Onset Y interpolates the stiffness. Subsequent Y movement changes decay while preserving phase. The radiative loss and the quiet detuned companion mode are designed by ear. New attacks take the current detail amount. On held notes the amount controls only the smoothed companion mix.
- [Le Carrou, Gautier and Foltête, 2007, Fig. 4 and 7](https://doi.org/10.1121/1.2384842). Two of the radiating harp modes in the measured instrument motivate the 152.2 and 168.5 Hz pair in the private accompaniment. A second bank follows six note frequencies using the chosen concert pitch. The decay times, coupling strength and spread are design choices. These feed-forward banks operate on an internal signal only.
- [Le Carrou et al., sympathetic harp modes](https://researchportal.ip-paris.fr/en/publications/sympathetic-string-modes-in-the-concert-harp/) motivate a second, slightly displaced spectral component. This low-cost approximation leaves out the physical feedback between strings and bridge.
- [Ducceschi, Russo and Webb, 2026](https://www.dafx.de/paper-archive/details/KZ0Ws85vmVK5-Tceo9RZ1w) demonstrate the further step of coupling nonlinear strings to measured bridge motion and sound radiation. No individual guitar response or sample from that dataset is included here.
- [Percussion review, 2026](https://www.mdpi.com/2624-599x/8/2/34) covers how geometry and resonator coupling change bar modes. The wood and bell settings are designed colours. There is no fit to a particular glass, bell or marimba. [Zhang et al., 2026](https://doi.org/10.5334/tismir.267) distinguish fidelity, responsiveness, control and adaptability. The existing spectral and timing tests should be supplemented by level-matched blind comparisons and device tests for these four settings.
