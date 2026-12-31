# The Echoel song format (formats 5–8)

A song is a folder ending in `.echoel` — a package of the type `com.echoelmusic.song`, which the
Files app shows as one file and opens in Echoel:

```
My Song.echoel/
  project.json        the song, UTF-8 JSON
  Media/              the audio and video files the song uses, copied in on import
```

A song shared from the app ("Share Song") is the same package, written fresh: `project.json` and
the files in `Media/` that the song names, nothing else. A file the song names but the package
lacks is left out, and the song opens without it, as it would where it came from.

`project.json` is written pretty-printed with sorted keys, so the same song always produces the
same bytes and a diff shows only real changes. Nothing in it is encrypted, compressed or signed.
Every audio and video file is a plain file you can take out of `Media/`. A `project.json` larger
than 64 MiB (67 108 864 bytes) is refused before it is read, and Echoel never writes one: a save
that would be larger fails, and the song on disk stays as it was.

## Versioning

- `formatVersion` (integer) is required. This document describes **5–9**. The current reader opens formats 1 through 9.
  Format 9 preserves the range a pitch curve states for itself and the turn of a moving object; format 8 preserves hidden MIDI beyond a clip playback end; format 7 preserves pitch curves on individual notes. A song with authored spatial objects otherwise uses format 6. Other songs use format 5.
- A file with a **newer** number is refused rather than opened with parts missing; a number below
  1 is refused as damaged.
- Saving selects the version required by the song. Undo or removal restores the lowest version that can preserve the remaining song.
- Where this document says what an earlier format-4 build does with a field added inside format 4
  (ignores it, opens the song without it), it speaks of files a format-4 build wrote. A song saved
  as format 5 opens in no format-4 build: each refuses it as newer by its `formatVersion`, before it
  reads any other field ("Format 4").
- Inside one format, fields are only ever **added**. A reader treats a missing optional field as
  its default; the fields marked *optional* below were added after the first format-1 builds and
  older files lack them.
- A key it does not know is ignored, except inside an instrument's `values`, where it is kept
  for the build that knows it.
- **A name it does not know** follows one rule. Where the field only chooses how the song plays —
  an instrument's `device`, the `tuning`, the `scale`, a track's `monitor`, a tempo change's
  `curve` — the song opens, the name is kept and saved back unchanged, and it plays as the
  field's fallback: silent, twelve equal steps, chromatic, `auto`, `step`. A track's `kind` decides what the track holds and has no
  fallback, so a new kind comes with a new format number and an unknown one refuses the song.
  The same holds for a parameter address's owner (`project`, `master`, `track`): a new owner is
  a new format number, and an address with an owner this build does not know refuses the song.
  A modulation route, an insert or a body take with a name it does not know is kept but plays
  nothing — see "Reading newer songs".
- On open, the song is checked against the same rules the editor enforces (ranges, unique ids,
  references that resolve, what each kind of track holds, names). A file that breaks one is
  refused, not repaired silently.

## Units

| quantity | unit |
|---|---|
| time on the timeline | ticks, **960 per quarter note**, integers, from 0 |
| tempo | beats per minute, 20 … 999 |
| level | decibels, −144 (silence) … +6 |
| pan | −1 (left) … +1 (right) |
| pitch | MIDI note number 0 … 127 |
| velocity | MIDI 1 … 127 |
| pitch bend | 14-bit, 0 … 16383, centre 8192 |
| controller | number 0 … 119, value 0 … 127 |
| audio offsets and lengths | sample frames of the audio file |
| video offsets and lengths | units of the video file's `sampleRate` per second (Echoel writes 48 000) |
| ids | UUID strings — unique in the song, except a note's (unique in its clip) and a placement's (unique on its track) |
| names | the song's, a track's, a clip's, a scene's, a media file's: never empty or only spaces; the editor keeps them within 128 characters, a reader takes up to 256 |

## `project.json`

| key | type | |
|---|---|---|
| `formatVersion` | integer | required |
| `name` | string | required |
| `tempo` | number | required; the tempo from tick 0 |
| `tempoChanges` | `[{tick, bpm, curve}]` | optional; ticks rising, after 0; `curve` optional (below) |
| `timeSignature` | `{numerator, denominator}` | required; denominator a power of two ≤ 32 |
| `timeSignatureChanges` | `[{tick, numerator, denominator}]` | optional; ticks rising, after 0, each on a bar line (below) |
| `markers` | `[{tick, name}]` | optional; ticks rising from 0, each once, at most 1 000 (below) |
| `film` | film | optional, added inside format 5 (2026-12-31); the picture the song is written to (below) |
| `lighting` | light show | optional; fixtures, cues and where cues start (below) |
| `subtitles` | `[{id, start, end, text}]` | optional; timed text on the timeline, starts rising, never overlapping, at most 10 000 (below) |
| `context` | musical context | optional; absent = C, chromatic, 12 equal at 440 Hz, straight |
| `master` | mixer strip | required |
| `masterInserts` | `[insert]` | optional; effects after the master fader |
| `tracks` | `[track]` | required |
| `scenes` | `[{id, name}]` | required; rows of the session grid |
| `media` | `[media file]` | optional; the audio and video files in `Media/` |
| `midiMappings` | `[mapping]` | optional; learned controllers |
| `automation` | `[lane]` | optional; one lane per parameter |
| `modRoutes` | `[route]` | **required** in format 3; sources that move parameters |
| `bodyTakes` | `[body take]` | optional, format 5; how body sources moved during a recording, one take per source (below) |

**Tempo change:** `{tick, bpm, curve}`. `curve` says how the tempo reaches the change: `step`
(absent = `step`) — the tempo jumps on `tick`; `linear` — it glides from the tempo before the
change, its beats per minute rising or falling evenly per tick, and arrives at `bpm` on `tick`
(an accelerando or ritardando; a linear change right after the song start glides from `tempo`).
Either way the tempo then holds until the next change. Echoel writes `curve` only for `linear`,
so a song without ramps is stored exactly as before; a build that predates ramps opens a song
with them and plays every change as a step. A standard MIDI file has no ramps: an export writes
a ramp as a tempo step on every sixteenth note.

**Time signature change:** `{tick, numerator, denominator}`. `timeSignature` is the first bar's;
from `tick` the song counts bars of the change's signature until the next change. `tick` must fall
on a bar line of the signature before it — a file with a change off a bar line, or with a
signature no song can have, is refused. Echoel writes the key only when a song has a change, so a
song without one is stored exactly as before; a build that predates changes opens a song with
them and counts the first bar's signature throughout (its notes and tempo are unaffected).

**Mixer strip:** `{volumeDB, pan, isMuted, isSoloed}`.

**Musical context:** `{root, scale, tuning, concertPitch, swing}` — `root` a pitch class 0 (C) …
11 (B); `scale` one of `chromatic` `major` `minor` `dorian` `phrygian` `lydian` `mixolydian`
`locrian` `harmonicMinor` `melodicMinor` `majorPentatonic` `minorPentatonic` `blues` `wholeTone`
and, added on 2026-11-27, `lydianDominant` `altered` `bebopDominant` `bluesMajor`
`diminishedWholeHalf` `diminishedHalfWhole` `phrygianDominant` `harmonicMajor` `hungarianMinor`
`doubleHarmonic` `neapolitanMinor` `neapolitanMajor` `romanianMinor` `persian` `hirajoshi` `iwato`
`insen` `yo` `inSakura` `egyptian` `pelog` `enigmatic` `prometheus` `augmented` `tritone`
`hungarianMajor` `bebopMajor` `majorLocrian` `lydianAugmented` `spanishEightTone` `kumoi`
`messiaen3` `messiaen4` `messiaen5` `messiaen6` `messiaen7` `marwa` `purvi` `todi` `malkauns`
`charukeshi` `hamsadhwani` `shanmukhapriya` (an earlier build that opens such a song keeps the
name and plays chromatic); `tuning` a tone-system id (`edo12` and others); an unknown scale or tone
system is kept by name and plays as chromatic or 12 equal;
`concertPitch` 400–480 Hz; `swing` 0 (straight) … 1 (triplet feel). It frames what is played and
writes no notes.

**Track:** `id`, `name`, `kind` (`instrument` · `audio` · `returnTrack` · `video`), `colorIndex` (a palette
slot, not a colour), `mixer`, `clips`, `placements` (`{id, clip, start}` on the timeline),
`slots` (`{scene, clip}` in the session grid: a scene of the song and a clip of this track, one
per scene) — all required; optional: `instrument`, `regions`
(audio on the timeline), `inserts`, `sends` (`{target, levelDB}` into a return track), `output`
(first channel of an interface stereo pair, absent = master), `input` (the interface input an
audio track records from, 0-based, absent = the first; one the interface lacks is kept, and the
track records the first), `inputChannels` (added inside format 4, 2026-11-06: 1 or 2, absent = 1;
2 records `input` and the next input as left and right, within the first 64; an earlier format-4
build ignores it and records mono from `input`), `midiFileChannel` (optional inside format 5;
0–15 on imported instrument tracks, preserving the source channel on MIDI export. Absent in
older projects; the exporter then assigns a channel), `monitor`
(`auto` · `in` · `off`; another name is kept and behaves as `auto`), `arpeggio` (an instrument
track's arpeggiator, absent = none: `on` (bool, absent = true), `rate` (`quarter` `eighth`
`sixteenth` `thirtySecond` `quarterTriplet` `eighthTriplet` `sixteenthTriplet` `thirtySecondTriplet`,
absent = `sixteenth`), `order` (`up` `down` `upDown` `downUp` `asPlayed` `random`, absent = `up`),
`octaves` 1 … 4, `gate` 0.05 … 1 (the share of a step a note sounds, 1 legato), `latch` (bool),
`seed` 0 … 4294967295 (the random order's sequence); a rate or order a reader does not know is kept
by name and plays as `sixteenth` or `up`. It re-times the notes the track plays and never writes
one), `notation` (added inside format 5, 2026-12-30: how an instrument track is written in the score,
absent = at concert pitch with the clefs its range needs: `transposition` −36 … 36 semitones from the
written to the sounding note, absent = 0, `staves` (`automatic` `treble` `bass` `alto` `tenor` `grand`;
another name is kept and written as `automatic`); it changes no sound, and an earlier format-5 build
ignores it), `takeGroups` (take folders, below). What a track holds follows
its kind: an instrument track has MIDI clips and no regions; an audio track has audio clips (in
session slots only) and regions of audio files; a return track has effects only — no clips,
placements, slots or regions; a video track has regions of video files only — no clips,
placements, slots, inserts, sends or output. A video track is never heard: Echoel does not play a
video's own sound, and the song's mix is the sound of a video export. Where two parts of video
tracks overlap, the top track shows, and within a track the part that starts later.

**Instrument:** `device` (`synth` · `drums` · `sampler` · `plugin`; a name a reader does not know
is kept as written and that track stays silent — the song still opens), `preset`, `values` (parameter
key → number, e.g. `synth.cutoff`: the synth's `synth.*`, the drums' `drums.level` (0 … 1, absent plays 1) and, from 2026-11-04, the kit's sound —
`drums.kickGlide` (0 … 4, how far the kick's pitch falls; 1 the kit's own drop), `drums.hatModel` (0 noise,
1 metal), `drums.tomModel` (0 sine, 1 modal) and per piece `drums.<piece>.tune` (semitones, −24 … 24),
`drums.<piece>.decay` (a factor on the piece's length, 0.1 … 4) and `drums.<piece>.level` (0 … 1) for the
pieces `kick` · `snare` · `clap` · `lowTom` · `highTom` · `closedHat` · `openHat` · `crash`, and, from 2026-12-04,
`drums.kickModel` (0 sine, 1 punch), `drums.snareModel` (0 noise, 1 shell), `drums.clapModel` (0 noise, 1 hands),
`drums.sideStick` (the piece note 37 plays: 0 the clap, 1 the rim), the rim's `drums.rim.tune`, `drums.rim.decay` and
`drums.rim.level`, and the same three for the `cowbell` (note 56) and the `clave` (note 75), ranged as the other
pieces' rows, then `drums.midTomNotes` (what notes 47 and 48 play: 0 the high tom, 1 the mid tom),
`drums.rideNotes` (what notes 51, 53 and 59 play: 0 the crash on 51 and 59 and nothing on 53, 1 the ride on all three)
and the same three rows for the `midTom` and the `ride`, then `drums.percussionNotes` (what notes 56 and 75 play: 0 nothing, as before, 1 the cowbell and the clave); absent plays the kit as it always sounded — the sampler's
`sampler.root` (0 … 127, the key that plays the sample at its own speed), `sampler.attack`,
`sampler.release` (seconds), `sampler.level` (0 … 1) and `sampler.mode` (0 gate, 1 one-shot); a key
absent plays its default, and every device's values are kept whichever device plays), optional
`sample` (a media id), `plugin` (a plugin component) and `pluginState` (the plugin's own saved
state, base64, at most 8 MiB), and — added inside format 4, 2026-11-04 — `slices` (the break
slicer: the sampler's file cut into pads, 1 … 16 objects `{start, tune?, reverse?}` — `start` a frame
of the file, rising and inside it; `tune` semitones −24 … 24, absent 0; `reverse` absent false. Slice
*n* (from 0) plays on note 36 + *n* from its start to the next one's, the last to the file's end, at the
file's own speed — the root key moves nothing. Absent plays the file across the keys; never written
empty; a list that does not rise, starts past the file or names no file refuses the song) and `wavetable`
(`{media, frames}`: the audio file the synth's Wavetable engine is cut from and the number of
single cycles, 2 … 64, spread across it; absent plays the built-in shapes; a file the song lacks
or a count outside the range refuses the song). How a file becomes cycles (a pitch estimate,
zero crossings, band limits) is the player's and is not stored; the count is, so a position
finds the same cycle in every build. `synth.engine` stores the index of the synth's engine:
0 Classic, 1 Supersaw, 2 FM, 3 Sub, 4 Morph, 5 Mallet, 6 DDSP, 7 Choir, 8 Pluck, 9 Wavetable,
10 Texture, 11 Acid. Acid uses the existing waveform, character (drive), filter, accent and slide
parameters. New engines go at the end. A build that predates an engine reads its index as out of
range and refuses the song, as for any value outside a parameter's range. The Texture engine (added
inside format 4, 2026-11-04) reads four values of its own, each absent plays its default: `synth.textureRule` the index of an elementary
cellular-automaton rule, by Wolfram's number 0 `90`, 1 `30`, 2 `110`, 3 `150`, 4 `184`, 5 `45`, 6 `73`,
7 `105` (absent 0; a new rule goes at the end); `synth.textureDensity` 0 … 1, how many of the sixteen
harmonics may sound (absent 0.6); `synth.textureRate` 0 … 40 generations per second, 0 holds the row
(absent 8); `synth.textureSeed` 0 … 9999, the row every note starts from — 0 a single cell in the middle
of sixty-four (absent 0). How the row shapes the partials is the player's; rule, seed and rate are
stored, so a song grows the same rows in every build. The DDSP engine (6) reads `synth.ddspProfile` (added inside format 4, 2026-11-06),
the index of its spectral profile: 0 Character (the spectrum `synth.character` sets, the engine's
sound before profiles), 1 Metallic, 2 Hollow, 3 Bell, 4 Flat, 5 Bowed, 6 Brass, 7 Low Bowed, 8 Reed,
9 Double Reed — absent 0; a new profile goes at the end. Which partials each profile weights how is
the player's; the index is stored, so a song plays the same profile in every build.

An audio or instrument track may carry `spatialObject` with a one-based `number` and
`position` (`azimuth` in −180…180 degrees, positive left, `elevation` in −90…90 degrees
and normalized `distance` in 0…1). The number stays with the track UUID across reorders.
The three optional automation lanes use the existing track address and point format with
keys `object.azimuth`, `object.elevation` and `object.distance`. ADM-OSC and the exported
ADM BWF use the same authored coordinates. An ADM BWF object ID uses the hexadecimal value
0x1001 plus the assigned number. With the optional `turnsShortWay` (format 9), the azimuth between two
points turns the shorter way, also over ±180 degrees behind the listener; without it the numbers are
followed through 0. The flag covers the whole lane: a lane that already holds a step of more than half a
circle without it keeps following its numbers, also in steps added later. Absent an authored position, the stereo pan supplies the
azimuth with zero elevation and unit distance as in earlier songs. Songs with an authored object require at least format 6, so earlier native readers
refuse them before editing. Removing the last object, including through Undo, restores format 5.

**Plugin component:** `{type, subtype, manufacturer, name, manufacturerName}` — an Audio Unit by
the three codes the system finds it by, each the four ASCII characters as one big-endian integer
(`aufx` = 1635083896), plus the names shown while it is not installed. `type` says what it is:
`aumu` an instrument, `aufx` or `aumf` an effect. A song keeps a plugin that is missing here; that
track stays silent and names it.

**Insert:** `{id, plugin, state, isBypassed, keyInput}` — an effect (a plugin component of an effect type)
on a track or the master, in signal order; `state` optional, as `pluginState`. At most 8 in one place.
`keyInput` is optional, added inside format 5 on 2026-12-04: `{track}`, the id of a track of this
song whose sound the effect's detector hears in place of its own. The sound is taken before that
track's own inserts and fader, so a muted track still keys. Only Echoel's Compressor hears a key;
any other effect plays as without one, and so does the Compressor while the engine cannot take a
key from that track (today it takes one from instrument tracks, for effects on instrument and
audio tracks). Without the field the effect hears itself. A build from before reads the song
without the field and writes it back without it: the setting is lost there, nothing else.
The Studio track insert `aufx/eIR1/Echo` saves a property list with `impulseMedia`, the UUID of
a mono or stereo audio file in the same song package. It convolves each stereo channel with
the corresponding IR channel when exporting or baking a region. A mono IR processes both sides
independently. The first version accepts responses up to one second and 192,000 source frames.
Playback of the original track is dry through this insert. A baked region plays the printed tail.
For Echoel's own standard effects the state is a property list that may carry, since 2026-11-04,
`echoel.values`: an array of `[identifier, number]` pairs in parameter order (the identifiers of
`EffectKernel.parameters`, never renamed). The master suggestion writes only these; a state with
both these and the unit's own snapshot plays these. A state without them opens as before.

**Media file:** `{id, name, path, frameCount, sampleRate}` plus, for a video only, `kind`:
`"video"` (absent is an audio file; a kind a reader does not know refuses the song) — `path`
inside the package, always under `Media/`, never absolute or with `..`; `frameCount` above 0;
`sampleRate` 1 000 … 768 000. An audio file's `frameCount` counts its frames at `sampleRate`; a
video's counts its length in units of `sampleRate` per second, so a region cuts both alike.

**Audio region:** `{id, media, start, offset, length}` on an audio track's timeline — or, of a
video file, on a video track's — `start` in ticks, `offset` and `length` in the file's units,
inside it. Cutting a region never changes its file. The file plays at its own speed, so
a tempo change moves where a region starts, never how it sounds — unless it follows the tempo
(warp, below).

Optional, added inside format 4 (AUD-2, 2026-11-04); absent, the region plays as every earlier
build played it, and an earlier build that meets them ignores them:

- `fadeIn`, `fadeOut` — frames of the file (integers ≥ 0) the region rises over from its start
  and falls over to its end; absent or 0 is none. Together they fit inside `length`; a file whose
  fades are longer than their region is refused.
- `fadeInCurve`, `fadeOutCurve` — how each fade moves: `linear` (absent), `equalPower`,
  `exponential`, `sCurve`. A curve name a reader does not know is kept, saved back unchanged and
  plays `linear`.
- `gainDB` — the region's own level in decibels, −60 … +24, before the track's fader; absent is
  0 dB. Echoel writes it only when it is not 0.
- `nativeBPM` (20 … 999) and `followsTempo` (true or false, absent false) — warp: with both set,
  the region follows the song's tempo, its pitch unchanged, stretched from `nativeBPM`. Echoel sets
  warp on audio regions and, inside a clip's `audio`, on audio clips. `nativeBPM` is kept while warp is off, so switching it back on finds it.
- `warpMode` — how a warped region stretches (added 2026-11-06): `beats` (each attack is kept on
  its beat and played once), `tones` (absent; the stretch every earlier build played) or `rePitch`
  (tempo and pitch move together, like tape). A name a reader does not know is kept, saved back
  unchanged and plays `tones`. Kept while warp is off.
- `transposeCents` — the region's pitch in cents, −2400 … +2400, its timing unchanged, warped or
  not (added 2026-11-06); absent is 0. Echoel writes it only when it is not 0.

- `bake` — the region plays a file Echoel rendered from another file of the song (W3, added
  2026-11-04): `{source, sourceOffset, pitchCorrection?, texture?}`. `source` is the media id of
  the original audio file, `sourceOffset` the frame of it the rendered file's first frame came
  from; the two files run frame for frame at one sample rate, so the region at `offset` plays what
  the original plays at `sourceOffset + offset`, and reverting points the region back there.
  `pitchCorrection` is `{strength, retune, notes?}` — 0 … 1 of the correction toward the nearest
  note of the song's key and scale in its tone system, and the seconds it takes to arrive,
  0 … 0.5; `notes` (added inside format 5, 2026-12-04) are the notes moved by hand in the pitch
  editor, each `{start, length, cents}` — the first frame and the frame count of a note in the
  original, and how far it moves, −1200 … +1200 cents and never 0 — rising and apart, at most
  10000, the last one ending inside the original; they apply after the correction toward the key,
  so at strength 0 only they sound. An earlier build ignores `notes` and plays the rendered file.
  `texture` is a granular texture, `{size, density, scatter, pitch, seed}` — grain length in
  seconds 0.01 … 0.5, density 0 … 1, how far around its moment a grain reads in seconds 0 … 0.5,
  transposition in semitones −24 … 24, and the random sequence 0 … 4294967295. At least one of the
  two; with both, the correction comes first. The settings are kept so the bake can be opened and
  rendered again; the sound is in the rendered file, never recomputed on open. A bake naming a
  file the song lacks, a value outside its range, or an original that cannot hold the region's
  stretch refuses the song. An earlier format-4 build ignores the key and plays the rendered file.

- `grade` — a video part's colour correction (COLOR, added inside format 4, 2026-11-05):
  `{exposure, contrast, saturation, temperature, tint, lift, gamma, gain}`, every key optional and
  absent at its standard value — exposure in stops −3 … 3 (0), contrast 0 … 2 (1), saturation
  0 … 2 (1), temperature −1 (blue) … 1 (amber) (0), tint −1 (green) … 1 (magenta) (0), and on the
  picture's luma lift −0.5 … 0.5 (0), gamma 0.25 … 4 (1) and gain 0 … 2 (1). Only a video track's
  regions carry it; Echoel writes it only when a value differs from its standard, and writes then
  all eight. The file is never changed. The part shows its file, encoded sRGB 0 … 1 per channel,
  through: the gains red `2^(e + t + n/2)`, green `2^(e − n)`, blue `2^(e − t + n/2)` in linear
  light (`e` exposure, `t` temperature, `n` tint); contrast per channel around 0.46; saturation
  scaling each channel's distance from the Rec. 709 luma; the luma `Y` brought to
  `gain · (Y + lift · (1 − Y))^(1/gamma)` and the change added to every channel — each step held to
  0 … 1. How the picture is drawn through it (a colour cube) is the player's. A value outside its
  range, or a grade on an audio region, refuses the song. An earlier format-4 build ignores the key
  and shows the file as it is.

**Take folder:** `{id, takes, comp}` in a track's `takeGroups` — added inside format 4 (Recovery 4,
2026-11-04); Echoel writes the key only when the track has a folder, so a track without one is
stored exactly as before, and an earlier format-4 build opens the song and plays every take as an
ordinary region or clip. Only an audio track (its takes are regions) and an instrument track (its
takes are placements) have folders. `takes` lists 2 … 64 ids of the track's regions or placements,
oldest first — the lanes from top to bottom; a take is in one folder only. `comp` is
`[{start, end, take}]`: stretches of the timeline in ticks, rising, never overlapping,
`start` < `end`, each naming one of the folder's `takes`, at most 4 096. Over a stretch only its
take sounds; where no stretch lies the folder is silent. A stretch may reach past its take, after a
trim for example, and is silent there; drawn out again, the take sounds in it again. The stretches
of a track's folders do not overlap in what Echoel writes; a song from an earlier build may hold
some that do, and there both takes sound. The takes are never changed by a comp: a
region keeps its file, offset and length, a placement its clip. At a cut between two stretches the
outgoing take falls and the incoming one rises with equal power over 5 ms either side of the cut,
also between stretches of two folders of a track (unless both are pieces of one file that a split
left side by side); where a stretch meets silence
inside a take it rises or falls over the same span; a take's own edges keep its own fades. On an
instrument track a note sounds when it starts inside a stretch of its take, ended at the
stretch's end, and so do its bends and controllers. How the crossfade is drawn is the player's
and is not stored. A folder naming a take the track lacks, a take in two folders, or stretches
of one folder that overlap or name another folder's take refuse the song.

**Clip:** `id`, `name`, `length` (ticks; the loop length), `notes` — required; optional `audio`
(`{media, offset, length}` in frames: an audio loop, on an audio track, with no notes or controls,
in session slots only; since 2026-12-04 also an audio region's warp keys `nativeBPM` and
`followsTempo`, read as a region's: with both set the clip follows the song's opening tempo, its
pitch unchanged, and a tempo outside 20 … 999 refuses the song) and `controls`.

A clip that more than one placement or session slot names is a **linked copy** (an alias): every
one of them plays the same notes, and an edit to the clip is heard in all of them. Nothing else is
stored for a link — the shared clip id is the link. Echoel's Make Unique writes a copy of the clip
under a new id and points one placement at it. An export (MIDI, DAWproject) writes each placement
as a copy of its own.

An opt-in original MPE performance lives at `Media/MPE/<clip UUID>.mid` in the song package.
The ID names the first retained clip of the take, including a take recorded over several loop passes.
The original uses Standard MIDI File format 0, 960 PPQ and a fixed 120 BPM timebase.
It preserves MIDI 1.0 member channels, note release velocity, bend, pressure and controllers
from the selected input. Audition follows the recorded elapsed time. Editing the arrangement
changes its ordinary notes and controls. The original remains available for sharing and playback
on an MPE destination. A clean song copy includes originals for clips present in the document.
No field in `project.json` is required.

With MIDI 2.0 In and original recording enabled, a native MIDI 2.0 source can instead
supply a MIDI Clip File at `Media/MPE/<clip UUID>.midi2` (M2-116-U). Its fixed 120 BPM
and 24,000 ticks per quarter encode elapsed capture time at one tick per 48 kHz frame.
The current clip name supplies the exported filename. Renaming the clip or changing the
project tempo preserves both the raw file and its playback timing. The first native
source to strike a note owns the take across all its groups. Valid channel-voice UMP
word pairs retain their original group, channel, note, attributes and controller bits.
If the source disconnects or recording stops with held keys or pedals, the recorder
adds their releases at that boundary. Source identity is local to the capture. The
shared file contains the performance and never includes a device identifier.

**Note:** `{id, pitch, velocity, start, length}`, start relative to the clip.

**Note pitch curves (format 7).** A note with a recorded MIDI 2.0 pitch gesture contains an optional
`pitchBends` array. Each point has an `offset` in whole ticks from the note attack and a `value`
between 0 and 4,294,967,295 inclusive. The neutral value is 2,147,483,648. Offsets increase strictly,
starting at zero or later and ending before the note length. A value holds until the next point or
the end of the note. The built-in synth reads such a curve over ±2 semitones, video pads over ±48. A single-channel MIDI 1
file carries the notes and channel wheel. A native MIDI 2.0 performance can preserve its original
addressed messages separately.

**A pitch curve with its own range (format 9).** A point may also carry `range`, a whole number of
semitones from 1 to 96 that full scale stands for. An instrument that bends single notes then plays
`(value - 2,147,483,648) / 2,147,483,648 × range` semitones, whatever its own range is. A point
without `range` keeps the reading above. An older build would play the curve too narrow, so it
refuses the song.

**Retained MIDI beyond the playback end (format 8).** A MIDI clip may carry an optional
`retainedTail` object `{sourceLength, notes, controls}`. The visible `length` remains the
playback boundary; the optional tail preserves original event IDs, ticks, durations, velocity,
per-note pitch and controller order without making them sound. Its event starts lie in
`length..<sourceLength`. At least one retained event is required, and IDs remain unique across
the active and hidden events of that clip. Lengthening restores eligible events; the field is
omitted when none remain hidden. Earlier readers must refuse a format-8 document rather than
silently omit the hidden MIDI. Audio clips cannot carry the field. This is separate from pulling
out a repeated loop or discarding material with a destructive edit.

**Control change:** `{id, kind, start, value}` where `kind` is `{"pitchBend": {}}` or
`{"controller": {"number": n}}`. A placement that bends the wheel or holds the sustain pedal
returns it to rest where it ends.

**Parameter address:** one string, the owner followed by the parameter key — `project/<key>`,
`master/<key>` or `track/<track id>/<key>`, e.g. `track/7A000000-0000-4000-8000-000000000004/mixer.volume`.
Everything after the owner is the key, slashes included. Keys: `tempo`, `key.root`, `key.scale`,
`tuning.system`, `tuning.concertPitch`, `groove.swing` (the song's); `mixer.volume`, `mixer.pan`
(master and tracks); `mixer.send/<return track id>`; an instrument's own (`synth.cutoff` and the
others in an instrument's `values`: `synth.*`, `drums.*`, `sampler.*` — a mapping or a lane may
name any of them, and a lane plays while its device plays the track); `plugin.instrument/<n>` and `plugin.insert/<insert id>/<n>`,
where `n` is the Audio Unit's own parameter address. A key a reader does not know is kept.

**Marker:** `{tick, name}` — a named position on the timeline, at most one per tick, ticks rising
from 0 to the song's last tick, the name never empty. Added inside format 4 (2026-11-04); Echoel
writes the key only when the song has a marker, so a song without one is stored exactly as before,
and an earlier format-4 build opens a song with markers and shows none. A MIDI export writes each
as a Marker event (FF 06) in the first track; a WAV or stem export as a cue point (`cue ` chunk)
with its name as a label (`LIST`/`adtl`/`labl`), at its frame from the song's start.

**Film:** `{rate, dropFrame, start, points}` — the picture the song is written to; Echoel writes
the key only when the song has one, and an earlier format-5 build opens the song without it and
drops the key when it saves. `rate` is `{numerator, denominator}` in frames a second (`30000/1001`
for 29.97), 1 to 240 rounded. `dropFrame` (absent = false) counts SMPTE 12M drop-frame, only at
30000/1001 and 60000/1001. `start` is the timecode frame at tick 0, counted from 00:00:00:00.
`points` — at most 1 000 `{frame, name, hit}`, frames rising from 0 after the song's start, each
once, the name never empty; `hit` absent = false, a cue. A point keeps its **frame** when the tempo
changes, a marker its tick. The exports that write markers write each point on the tick nearest its frame.

**Light show:** `{fixtures, cues, placements}` — added inside format 4 (CUES, 2026-11-05); Echoel
writes the key only when the song has a fixture or a cue, so a song without one is stored exactly
as before, and an earlier format-4 build opens it and shows no rig.

- `fixtures` — at most 512 `{id, name, profile, universe, address}`. `profile` one of `dimmer`
  (intensity), `rgb`, `rgbw`, `rgbaUV` (red, green, blue, amber, UV), `movingHead` (pan coarse,
  pan fine, tilt coarse, tilt fine, intensity, red, green, blue) or `strobe` (intensity, then the
  fixture's own strobe rate, which Echoel always sends as 0); the channels follow `address`
  (1 … 512) in that order inside `universe` (1 … 64, counted from the universe set in the app's
  Connections). A profile a reader does not know is kept by name and saved back; that fixture
  stays dark and holds only its `address`. Two fixtures of one universe whose channels overlap,
  or a fixture that runs past channel 512, refuse the song.
- `cues` — at most 1 000 `{id, name, fade, look, values}`, in list order (the order GO walks).
  `fade` the seconds a cue takes to arrive from what was showing, 0 … 600; `look` optional —
  `song` lights the cue from the song (the key's colour, the level, the beat) and keeps its
  positions; `weave` (added 2026-11-06, inside format 4) lights it so, but each fixture only
  while its cell of the song's Bar Weave row is lit — fixture i of n, in list order, reads cell
  ⌊(i + ½)·61 / n⌋, so a small rig reads few cells and can stay dark for the first bars — and an
  earlier build plays it as the snapshot; absent, or a name a reader
  does not know, plays the snapshot. `values` is
  `[{fixture, values}]`, one per fixture at most: a fixture's id and its values by attribute name —
  `dimmer` `red` `green` `blue` `white` `amber` `uv` `pan` `tilt` — each 0 … 1 of the channel's
  travel; pan and tilt travel on 16 bits. An attribute a reader does not know is kept. A value the
  cue does not set rests: dark, a head at its centre. A cue naming a fixture the rig lacks, a
  value outside 0 … 1 or a fade outside its range refuses the song.
- `placements` — at most 1 000 `{tick, cue}`, ticks rising from 0, each once: the cue starts there
  while the song plays and fades in linearly from what the one before it showed at that moment
  (pan and tilt on their 16-bit grid). A placement naming no cue refuses the song.

How fast the light may change is the player's and is not stored: every light-making channel
follows its target no faster than three flashes a second allow, so a cut or a GO is slowed, never
a flash.

**Subtitle:** `{id, start, end, text}` — added inside format 4 (SUBS, 2026-11-05); Echoel writes
the key only when the song has a subtitle, so a song without one is stored exactly as before, and an
earlier format-4 build opens it and shows none. `start` and `end` are ticks, `start` < `end`; the
list is in start order and a cue never starts before the one before it ended. `text` is one line of
plain text — no line breaks or control characters, single spaces, nothing at either end — that
breaks into at most two lines of 42 characters: the words are laid in order, each line as full as
the next word allows, a word longer than a line cut at 42. A cue out of order, overlapping, empty,
needing a third line or sharing an id refuses the song. How the text was found (Transcribe, speech
recognized on the device) is not stored. An SRT or WebVTT export writes each cue at its times in
milliseconds from the song's start, half a millisecond rounding up, broken into those lines; an
OTIO export writes it as a cyan `Marker.2` spanning the cue, the text in its `comment`.

**Mapping:** `{control: {channel, number}, target}` — `channel` 0 … 15 (shown as 1 … 16),
`number` 0 … 127, `target` a parameter address. One mapping per control. The controller's travel
spans the parameter's whole range.

**Automation lane:** `{target, points}`, one lane per parameter and none on a song-wide one;
`points` is `[{tick, value, curve}]` with ticks rising from 0, each once, at most 10 000. `value`
is in the parameter's own unit and range (decibels, pan, hertz …; a plugin parameter as 0 … 1 of
its travel). `curve` −1 … 1 bends the line to the next point, 0 straight; optional, absent = 0.
A parameter whose values are choices or whole steps (the synth's `synth.waveform`, the sampler's
`sampler.root` and `sampler.mode`) draws no line: each point holds its value, taken to the nearest
whole step, until the next point, and `curve` has no effect there.

**Modulation route:** `{id, source, target, depth, curve, polarity, enabled}`, every key
required. `source` one of `body.heartRate` `body.hrv` `body.coherence` `body.breath` `lfo.1`
`macro.1` `midi.cc.1`, and — added inside format 4 (2026-11-04), the phone's own motion —
`body.motion.tiltX` `body.motion.tiltY` `body.motion.rotation` `body.motion.energy` (sideways tilt
and forward tilt, 0.5 lying flat; turning, 0.5 at rest; movement without gravity, 0 lying still).
A format-4 build from before that date refuses a song with one of these four, as it refused any
source it did not know until 2026-11-05; and — added inside format 4 (2026-11-06) — `weave.1`,
which a build from 2026-11-05 (when unknown sources began to be kept) to that date keeps inactive
and an earlier format-4 build refuses with the song; and — added inside format 4 (2026-12-03) —
`envelope.1`, which a build from 2026-11-05 to that date keeps inactive and an earlier format-4
build refuses with the song; `target` a parameter address in its text form; `depth` −1 … 1; `curve`
`linear` or `square` (signed: `u·|u|`); `polarity` `unipolar` (the source's 0 … 1 as is) or
`bipolar` (centred, −1 … 1); `enabled` true or false. A route is never guessed: since 2026-11-05
a route with an unknown source, curve or polarity, or on a parameter this build does not know, is
kept inactive ("Reading newer songs"); a route that lacks a key or breaks a range refuses the song. Each source is normalized to 0 … 1; a parameter's
value is its stored or automated value plus each enabled route's `depth × curve(source)`, in the
order of the route ids, clamped to the parameter's range once, after the last route. A source
that is not measured at the moment adds nothing. `lfo.1` is measured from the song position, not
from the world: a sine over each bar of the song's meter at that position, 0.5 on the bar line,
1 a quarter of the way through the bar, 0 at three quarters; while the song stands it adds nothing
to an instrument value, and a mixer value keeps the reading at the position where the song stands.
`weave.1` is measured from the song position and the key in the same way: in each bar of the
meter, the share of the lit cells in that bar's row of the Weave — rule 90 on a ring of 61 cells,
started from the key's pitch classes as twelve cells at 24 … 35 (C at 24), one generation per bar
counted from the song's first bar. From the previous bar's share it glides into the bar's own over
the bar's first eighth (at least a sixteenth note, all of a shorter bar), along a smoothstep, and
holds it to the bar's end; the first bar starts at its own. `envelope.1` is the level of the
song's Envelope Follower (the standard effect `eEnv` on an insert that is not bypassed: the first
one, tracks in their order and each track's inserts in theirs, then the master's), 0 … 1, read
after the follower's last piece of audio, at least every 64 frames on the song's grid counted from
its first sample, at the same points in an export as in playback; with no such insert it adds nothing. A route stores how a source moves a
parameter, never what the source measured. How a body source moved during a recording is kept only
as its body take (below, format 5).

**Body take:** `{source, enabled, tolerance, runs}` in `bodyTakes` — how one body source moved during
a recording: positions on the timeline and the source's value at each, with gaps where it was not
measured. Added with format 5 (2026-11-27). Echoel reads, checks and keeps body takes; it does not
record or play them yet. It writes the key only when the song holds a take, so a song without one
is stored as before. A song holds at most one take per source and at most 64 takes, those kept from
a newer build ("Reading newer songs") included; two takes of one source, or more than 64, refuse
the song.

- `source` — a modulation source that measures the body, named as a route names it: `body.heartRate`
  `body.hrv` `body.coherence` `body.breath` `body.motion.tiltX` `body.motion.tiltY`
  `body.motion.rotation` `body.motion.energy`. A take of `lfo.1`, `macro.1`, `midi.cc.1` or `weave.1`
  refuses the song, and from 2026-12-03 one of `envelope.1` too (an earlier build keeps that take,
  as it keeps any take of a source it does not know).
- `runs` — `[{ticks, values}]`, at least one, in song order: the stretches in which the source was
  measured without a break. A run holds its points as two lists of one length, the n-th value at the
  n-th tick: at least two points in a run and at most 50 000 in the whole take. Every tick lies on
  the timeline, from 0 to the song's last tick, and after the tick before it in the take, so the
  ticks rise within a run and each run starts after the one before it ended. Every value is the
  source as a route reads it, 0 … 1 of its travel (the pulse: 0 at 40 bpm, 1 at 200): a value as it
  was read or, where a run ends or was cut, one held from a reading or taken from the line between
  two; never rounded, never clamped. Between two points of a run the source moves in a straight
  line, `v₀ + (v₁ − v₀) · (t − t₀) / (t₁ − t₀)`; outside every run it is absent, as a source that is
  not measured at the moment.
- `tolerance` — the stated error: the largest distance, as a share of the source's travel, between
  the take and any reading it was made from, measured at the reading's tick; 0 … 0.01, and 0 when
  every reading is a point. A writer thins a recording to 0.001 (for the pulse, 0.16 bpm). When the
  take would then hold more than 50 000 points, it uses the first of 0.002, 0.004, 0.008 and 0.01 at
  which the take fits, and states it; when not even 0.01 fits, the take keeps the recording only up
  to a reading at which it still fits, nothing after it, and states 0.01.
- `enabled` — `true`: a player reads the take where it would read the live source; `false`: the take
  is kept and nothing reads it.

A tick or a value outside its range, ticks that do not rise, two lists of a run that differ in
length, a run of one point, a take without a run or with more than 50 000 points, and a stated
error outside 0 … 0.01 refuse the song. Echoel writes no reading from Apple Health into a song.
Every route follows its live source, whether the song holds a take of it or not.

## Reading newer songs

Names are only ever added inside a format, so a song saved by a newer build can name something
an older build does not know. Since 2026-11-05 a reader follows one rule for it (FWD):

- **Where leaving the part out of the playback is safe, the song opens and the part is kept.**
  That is a modulation route whose `source`, `curve` or `polarity` the reader does not know, or
  whose `target` is a parameter it does not know of a track (or the master, or the song) that is
  in the file; an insert whose plugin `type` is not an effect type the reader takes in an
  insert slot (a MIDI effect `aumi`, or a type it does not know at all); and, from format 5, a
  body take whose `source` the reader does not know. A kept part plays nothing — a kept route
  moves no parameter, a kept insert is passed by as if bypassed, a kept take is read by no
  route — and the musician is told when the song opens: "This song was saved by a newer
  Echoelmusic. N items are kept but inactive until you update."
- **A kept part is written back as it was read.** The reader holds it as the JSON it found —
  every key, the ones it does not know included — and saving writes it again at its place in its
  list, byte for byte, so the newer build finds it unchanged. A part whose place an edit removed
  goes to the end of its list. Removing a track removes the kept routes on its parameters, as it
  removes every other route on them.
- **A kept part still obeys the rules of its list.** A route has all seven keys of their types,
  a depth within −1 … 1, an id unique among the song's routes, and an owner the reader knows
  whose track is in the song; an insert has an id unique among the song's inserts; a body take
  has all four keys of their types, obeys every rule of a take but the one on its source, and
  records a source no other take of the song records; kept parts count against the list's limit
  (64 routes, 8 inserts in one place, 64 body takes). A part that breaks one of these is damage
  and refuses the song, as before. An instrument (`aumu`) in an insert slot is no newer build's
  doing and refuses the song.
- **Where nothing can stand in for the name, the song is refused, naming it.** A track's `kind`,
  a media file's `kind`, a parameter address's owner, and a choice index past the end of its list
  (`synth.engine`, `synth.waveform`, `synth.filter`, `synth.textureRule`, `synth.ddspProfile`) — the reader says which
  name is missing and that a newer build is needed.
- The editor never makes a kept part: no command can name a source, an effect type or an id a
  kept part holds. Nothing here changes what a build writes for a song without kept parts.

Elsewhere the earlier rules hold: a key the reader does not know is ignored (so it is not
written back), and the names listed under "Versioning" are kept and play their fallback.

## Format 4

Format 4 is format 5 without `bodyTakes`. A reader of format 5 opens it with no takes and as the
same song in every other part; a format-4 file that carries `bodyTakes`, even an empty list, is
refused, since no format-4 build wrote one. A song saved again is written as format 5, and builds
before format 5 do not open it.

## Format 3

Format 3 is format 4 without video: no track of kind `video` and no media file with a `kind`. A
format-3 file that carries either is refused, since no format-3 build wrote one. A song saved
again is written as format 5, and builds before format 5 do not open it.

## Format 2

Format 2 is format 3 without `modRoutes`. A reader of format 3 or later opens it with no routes; a
format-2 file that carries `modRoutes` is refused, since no format-2 build wrote one. A song saved
again is written as format 5, and builds before format 5 do not open it (those before format 3
were Echoelmusic 10012 and earlier).

## Format 1

Format 1 is format 2 with one difference: a parameter address was an object, the owner in the
form `{"project": {}}`, `{"master": {}}` or `{"track": {"_0": "<track id>"}}` plus the key —
`{"owner": {"master": {}}, "key": "mixer.volume"}`, and it has no `modRoutes`. A reader of
format 5 opens it, and a song saved again is written as format 5.

## What is not in the file

No account, no device identifier, no usage data, no licence information. What you bought lives
with the App Store, not in your songs; a song made with the free app opens anywhere.

No reading from Apple Health: Echoel writes none into a song, a body take included.

The reference reader is `EchoelStudio/Core/Sources/EchoelCore/ProjectCodec.swift`; the files in
`EchoelStudio/Core/Tests/EchoelCoreTests/FormatGoldenTests.swift` are examples that every build
must keep opening.
