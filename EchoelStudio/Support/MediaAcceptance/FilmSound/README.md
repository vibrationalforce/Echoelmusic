# Film Sound on iPhone

These six-second cue sheets describe the same five events. Earshot uses fractional frames at 30 fps. Real SFX uses seconds. Both files omit audio and project paths.

1. Save both files in Files. In a stopped test song, open EchoelAI → Film Director → Film Sound. Leave Openverse search and Snap to sixteenths off.
2. Choose **Import Earshot or Real SFX JSON** and select one file. Starting with an empty draft, expect five enabled cues at the absolute times below, even with the playhead elsewhere.

| Song time (s) | Role | Target sample at 48 kHz |
| ---: | --- | ---: |
| 0.125 | click | 6000 |
| 0.750 | hit | 36000 |
| 1.500 | whoosh | 72000 |
| 3.000 | rise | 144000 |
| 4.000 | chime | 192000 |

3. Choose **Generate Missing Sounds**, then **Render and Listen to SFX**. Check the attack of the click, hit and chime and the crest of each sweep. Sample numbers above are cue targets from song zero. Regions can start earlier.
4. Choose **Add Effects to Arrange**. Expect five new tracks with one region each. Undo once and verify the original song returns. Reopen Film Sound with an empty draft and repeat with the other file.
