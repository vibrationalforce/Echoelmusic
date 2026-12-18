# Opt-in stereo objects in ADM export

Studio's ordinary ADM path still renders one centered stem per part, folds ordinary object
stems to one channel and writes the bed first. **Export → More Formats → Export ADM with L/R
Objects…** lets the musician keep the two channels of one main-routed audio track for this
export. It does not change the song, the other objects' slots, IDs, PCM or bed, the track's
ADM-OSC number, or IAMF; repeat with the ordinary ADM command for the legacy channel count.

The original object slot becomes the left object and its ID stays unchanged. New right objects
follow the old slots in song order; each has its own pack, channel, track UID and PCM channel.
The two samples are exactly the separate sides of the same centered stem (not a post-fold
reconstruction or a new gain setting). Existing stem effects and gain remain as rendered.
A mono stem remains mono-derived; choosing two objects does not create stereo detail.

Both move around the original authored center. Nominal azimuth offsets are +15° left and −15°
right, keeping the original elevation, distance and block timing. The width narrows
symmetrically near ±180° to avoid an artificial wrap. These are authoring choices, not a
renderer-level loudness or spread guarantee.

The file uses the separate object-to-track relationship described by [ITU-R BS.2076-2](https://www.itu.int/rec/R-REC-BS.2076-2-201910-S/en)
and the existing [BW64 channel mapping](https://www.itu.int/rec/R-REC-BS.2088-1-201910-S/en).
The tests decode the PCM and CHNA rows, parse AXML references, and exercise an anti-phase
fixture that would null in mono. Separately test import and audition in your intended renderer
and host. This is not a Dolby Atmos certification or DAW compatibility claim.
