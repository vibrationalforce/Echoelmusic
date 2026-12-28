# Local first-order IAMF export probe

Package an authored first-order AmbiX soundfield as a lossless IAMF scene and listen through a separate reference renderer. The host command accepts a single 48 kHz, 16- or 24-bit integer PCM WAVE. Confirm the ACN channel order W, Y, Z, X and SN3D normalization with the input's author. Speaker positions in an ordinary four-channel WAVE header cannot establish this.

Use Python 3, ffmpeg and ffprobe with IAMF and FLAC support. All processing runs locally. Install these tools separately. This experiment adds no binary, model, permission or dependency to the app.

```sh
python3 pack_ambix.py --acn-sn3d scene.wav scene.mp4
python3 pack_ambix.py --acn-sn3d scene.wav scene.iamf
python3 -m unittest -v
```

The first command writes an IAMF track in MP4. The second writes an elementary IAMF bitstream. Each output has one first-order scene, four mono FLAC streams and one mix presentation declaring stereo playback. The command inspects the scene, decodes all four components and compares their sample hashes with the input. It publishes a verified result atomically and refuses to overwrite an existing destination. Source and destination are local paths. Choose an output volume that supports hard links.

**Observed compatibility.** With FFmpeg 7.1.5 the raw IAMF reader rejected the final packet of a directional test scene whose last component was silent. The raw export verification then stopped before publishing. The same scene passed in MP4 and rendered in the correct directions with the AOMedia reference decoder. Use MP4 for that input. A soundfield retains spatial direction. Individual editable ADM objects, track identities, ADM automation metadata and multichannel capture are outside this profile. Studio's existing ADM-BWF export remains available.

## Reference playback

Place a separately built AOMedia `iamfdec` on PATH to include the directional rendering test. A full reference build is available from [AOMedia](https://github.com/AOMediaCodec/libiamf). Select stereo sound system A and disable the peak limiter for a reproducible comparison.

```sh
iamfdec -i1 -o3 stereo.wav -s0 -d 24 -disable_limiter scene.mp4
iamfdec -i0 -o3 raw-stereo.wav -s0 -d 24 -disable_limiter scene.iamf
```

On Linux we used FFmpeg 7.1.5, libiamf `67eaf127c78e4ca02f84c187a1511e731a459ad4`, its pinned OAR dependency and libFLAC 1.4.2. The listening fixture used the Studio offline renderer on a synth track, then the Studio Ambisonics encoder with a scripted azimuth and elevation trajectory. At 48 kHz the scene contained 144,137 frames. All four decoded components matched the source exactly. Both containers produced byte-identical 24-bit stereo WAVE output through libiamf. For this input libiamf logged a short final FLAC frame, 137 samples versus the nominal 960, and returned the exact source length. A separate plus/minus 90-degree test placed more signal energy in the intended stereo channel on both sides.

This is a desktop experiment. Native mobile export, higher orders, loudness authoring, additional players and codec distribution terms all need separate verification. [IAMF specification](https://aomedia.org/specifications/iamf/)
