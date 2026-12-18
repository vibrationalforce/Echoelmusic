# Echoelmusic · Atem und Filter

Internal offline listening and export exercise. Open `index.html` in a browser. Select **Abspielen**, switch modulation on and off, then compare the three guided examples. Set **Signal → Von Hand** for manual control. The optional reading button requires a local German system voice. No microphone, camera, tracking, live sensor or model is requested. The sound is a synthetic engineering fixture. Keep it out of release and promotional material.

## Source and signal

* The Studio 10103 reference is [BodyVoice.swift](https://github.com/vibrationalforce/Echoelmusic/blob/094fb258f24277516d09bb28bd543481e94f79bb/EchoelStudio/Core/Sources/EchoelCore/BodyVoice.swift). With one isolated route and no clipping, its normalized offset is `0.18 × depth × x²`, with depth 1 by default. The exercise scales depth from 0 to 1. A missing input contributes zero. The test oscillator and the illustrative Hz scale are local to the exercise. The separate wide mode spans four octaves at full depth.
* The eight-bar 4/4 exercise has a fixed 150 BPM clock. Only the test lead changes. Import a local, exactly 12.8 s, 48 kHz, 16-bit mono or stereo PCM WAV to filter your own material instead. The exercise downmixes, applies 5 ms edge fades and uses a mono signal. The browser accepts files up to 4 MiB. It keeps the old selection on an invalid replacement. WAV export renders the selected parameters as a full loop.
* The plotted curve, optional scroll checkpoints, stacked record deck, alternative visual proposals and video share the same control model. Scroll never changes the sound. Keep or discard a visual proposal. Reduced motion holds the figure still. Local changes are transient. Leaving the lab discards its unsaved state.
* The video tool always renders the reference curve at full depth with the contour view. The optional source and voice are selected separately on the command line. Video captions describe the curve. A voice recording may require separately reviewed subtitles. No publication or account access.

## Local build

Run in this directory with Python 3.11+ and Node 20+. Use new output paths outside the checkout. The default HTML needs no runtime dependencies.

```sh
python3 pack.py /tmp/hear.html
node --test test_sound.js test_lab.js
python3 -B -m unittest test_pack test_render
python3 browser.py /tmp/hear.html --engine webkit
```

With a separate local checkout of the reviewed [Studio source](https://github.com/vibrationalforce/Echoelmusic/tree/094fb258f24277516d09bb28bd543481e94f79bb), build a portable version alongside the original three tools. The packer only reads five allowlisted, hash-pinned files. It rejects a changed host template, user knowledge packs and stale inputs. Search for **Atem**, **Filter** or **breath**, then use Back to restore focus. The existing assistant retains its own user-activated destinations.

```sh
python3 pack.py /tmp/assistant.html --assistant-root "$STUDIO_10103"
python3 browser.py /tmp/assistant.html --engine chromium
python3 browser.py /tmp/assistant.html --engine firefox
python3 browser.py /tmp/assistant.html --engine webkit
```

The browser checks require Playwright and matching browsers. Review with VoiceOver, keyboard, large text and an audio route change on real devices separately. The portable tool is independent of the installed app and hosted services.

## Render and verify

Use FFmpeg with libx264 and AAC, plus ffprobe. The default backend uses local Playwright Chromium. The alternative uses Node and `@napi-rs/canvas` (tested with 0.1.100). Only render trusted local HTML. Use your own rights-cleared WAV recordings for content drafts.

```sh
python3 render.py /tmp/reference.mp4 --node --srt
python3 render.py /tmp/own.mp4 --source /path/loop.wav --voice /path/voice.wav --srt
```

Default 1080 × 1920, optional `--width 540`. A 16-bit mono/stereo voice WAV may be shorter, up to 12.8 s at 8–192 kHz. The renderer decodes and verifies all 384 video frames and 614400 mono samples on one clock, then links the finished file into place without replacing an earlier output. The destination filesystem needs hard-link support.

## Design references

Independent implementation of ideas from [Visualize](https://github.com/Aaryan1524/Visualize), [Scrolltide](https://github.com/scrolltide/ai-studio-skill), [Claude Shorts Skills](https://github.com/fahniazz/claude-shorts-skills), [Antialgorithm](https://github.com/mankidev/antialgorithm) and [Sprite Stacking](https://github.com/danielwh2/sprite-stacking). No third-party skill, template, media or hosted build is installed by this exercise.
