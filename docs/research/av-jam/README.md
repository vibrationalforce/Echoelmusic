# A playable resonance field and a delayed jam

Open your own audio in a local browser preview or route your track to the audio input of an ISF 2 generator host. The three spectral inputs weight plate modes. Phase and blend remain under the musician's control. Still mode keeps the neutral field independent of the audio. The WebGL preview uses the same fragment program and respects the operating system's reduced-motion preference.

From this directory run `python3 build_preview.py` and open `Resonanzfeld.html`. For an ISF host use `Echoel-Resonanzfeld.fs` directly. Native ISF host and physical display acceptance are open. This study does not register an AUv3, VST3 or FFGL component.

## Hearing another performer

A musician can monitor their own playing locally. A distant musician hears that event after the propagation, capture, network and playback delays. A shared audio/video presentation timeline can absorb variable delays by scheduling future events. An interval jam lets the performers exchange original phrases while retaining each phrase's internal timing.

Run `python3 jam_simulation.py` to print the modeled distances and three deterministic link scenarios. At 150 BPM a sixteenth takes 100 ms. For each profile 1,200 calibration packets determine a fixed lead; 10,000 fresh events exercise it. Compensated timing errors assume a receiver-clock bound of 4 ms and scheduling needs of 8 ms. Late arrivals and losses remain observable. The model uses generated one-way delays and introduces no remote traffic. It does not evaluate audio packet concealment or clock offset estimation.

A regional profile played 9,964 events on time, dropped 10 late events and lost 26 before reception. A long-haul profile played 9,889 on time with 200 ms of intentional displacement, losing 111. These counts describe the simulation. A release needs directed impulse-to-output measurements between actual devices, late/duplicate counters, clock uncertainty, independent audio/video capture and a musician's audition.

The Studio candidate already implements local jam control and plate rendering. See [JamMessage](https://github.com/vibrationalforce/Echoelmusic/blob/010251abfddd421e1a5b7095af083847a9b1aa8c/EchoelStudio/Engine/Sources/EchoelEngine/JamMessage.swift) and [ChladniPlate](https://github.com/vibrationalforce/Echoelmusic/blob/010251abfddd421e1a5b7095af083847a9b1aa8c/EchoelStudio/Core/Sources/EchoelCore/ChladniPlate.swift). Worldwide WAN media remains ST-059.

## Reproduce the visual check

After building the preview, run `python3 check_preview.py /path/to/chromium` with Playwright, Pillow and NumPy installed. The script makes a temporary tone, plays it through the browser, compares rendered pixels including a frozen frame, checks keyboard adjustment and a narrow viewport, and checks for external requests. No artist recording or preset is included.

## Sources

- [Study of musical interaction at different one-way delays](https://pmc.ncbi.nlm.nih.gov/articles/PMC9791973/)
- [Measured fiber routes and propagation model](https://balakrishnanc.github.io/papers/bozkurt-corr2018.pdf)
- [NINJAM and musical intervals](https://www.cockos.com/ninjam/)
- [ISF audio input specification](https://docs.isf.video/ref_json.html)
- [RTP/RTCP and synchronizing different media](https://www.rfc-editor.org/rfc/rfc3550)
