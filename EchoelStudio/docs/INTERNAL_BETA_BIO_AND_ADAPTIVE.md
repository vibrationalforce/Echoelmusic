# Internal iPhone/iPad beta: capture and adaptive editing

Baseline: TestFlight 1.0 (10102), source `d1d53bdf4a3ac256ba7320ef3b2f4a782aae2a35`. This follow-up does not interpret a CI success as a device or host pass. Leave store copy, prices, external beta groups, and publication unchanged.

## Candidate gates against the feature matrix

| Matrix | Scope in this candidate | Independent gate |
|---|---|---|
| ST-026 / ST-034 | Explicitly print one camera- or strap-driven stereo pan route into editable song automation. No raw sensor samples or Apple Health input. Other destinations, loop recording and general multitrack capture are not part of this slice. | Compare live and replayed pan with sensor disconnected, after reopening the song; original automation is protected, and one Undo restores the previous state. |
| ST-020 | Mixer stays in context. A signal-status change must not move the touched fader or write a value. | Measure screen position in both orientations, including Dynamic Type and with VoiceOver. Verify an intentional drag still works and does not create multiple Undo edits. |
| ST-139 / ST-140 | Transport drag and +/- retain fractional tempo; the formatted display can abbreviate it. This does not change all number-entry controls. | Use a known fractional starting BPM, add/subtract without discarding its fraction, then save and reopen the same project. |
| ST-014 | Session/Arrange uses the existing workspace. A shared selection across views and separate launch/edit controls remain follow-up work. | No full single-workspace acceptance inferred from these fixes. |
| ST-101 | Vision Pro spatial role. Native spatial controls and iOS compatibility are different deliverables. | Verify focus, tracking, comfort and output on the actual headset. |
| ST-036 / ST-103 / ST-104 | Watch remains a lightweight iPhone transport remote, not a workstation UI. | Play/stop receipts must match on a paired Watch and iPhone, including reconnect after reboot. No shipping claim based on compilation. |

## Physical check, five tasks

1. **Capture and reopen.** In a scratch song choose a stereo track with no prior pan automation, map one live pulse source to stereo pan, play without a loop, and record from Mapping Presets. Stop and reopen with the sensor off. The lane should play and remain editable. Undo must restore the live route as well as remove the new lane.
2. **Protect the project.** Try an existing pan lane, an inactive source, and a route change during recording. Do not overwrite another edit or store readings. Share only if you intend to share the resulting pan movement.
3. **Hold a mixer fader.** With automation write armed on a scratch copy, hold still while the camera signal changes; the fader and its project value must not jump. Drag afterward to check intentional movement. Repeat in portrait and landscape with VoiceOver and larger text.
4. **Keep the fraction.** Enter 128.25 BPM, tap + and −, then drag. Verify the values in the reopened document; check the adjustment action with VoiceOver and no drag.
5. **Audio and compatibility.** Play across a route interruption and return; do not infer a Sunrizer fix from this release. Check that the existing instrument and mixer still work. Record exact device, OS, build, and the actual audible result.

## Release sequence

Clean candidate source → matrix and focused regression checks → green exact Apple iOS source build → signed internal archive and upload → Apple processing VALID → internal group can see it → separate physical acceptance. Never spend the physical gates early by calling a source build market-ready. No public release from this work.

For the pan A/B, use the same tick and input in live and reopened playback. The engine fixture compares left and right gains at three sampled positions. It does not assert equality between samples or verify the physical timing of a camera or strap. A shared pan curve may reveal changes in that source even though the file contains no raw readings.
