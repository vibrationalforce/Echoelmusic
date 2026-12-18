# Echoelmusic Browser Studio

Open `index.html` directly from this checkout. The editor and its fonts load locally. Choose a native `.echoel` folder or a ZIP with the song package inside. Rename the song or its tracks, adjust audio gain and stereo pan, mute or solo tracks, and edit the starting tempo. Later tempo-map points and curves keep their values. The supported inputs correspond to the Studio commands for project/track names, track level and pan, mute, solo and initial tempo. Pan ranges from −1 (left) through 0 (centre) to +1 (right). Mixer controls edit the saved song. Reopen the exported copy in a playing Studio host to hear them.

**Export copy** downloads a ZIP containing a new `.echoel` folder. Extract it and open that package in Studio. The original is opened read-only. Where the browser provides a directory handle, the editor rereads the folder automatically before export. With ZIPs or the directory-upload fallback, select the same source again. A changed project, changed media or added or deleted file stops the export and leaves the edits on screen.

The editor supports native format versions 1–7 with an explicit name, tempo and track list. Format-6 files keep their complete spatial-object data and automation, including when only a song or track name is edited. Format-7 files also preserve each note’s pitch-bend offsets and 32-bit values. Future versions and files labelled with a version too old for their spatial or pitch data are refused. All local media the project references must be present. It edits the original UTF-8 JSON at the specific scalar tokens selected in the UI, preserving the remaining text, including unknown fields and large numbers. Files in the song package pass through byte for byte. The ZIP workflow requires a package that fits browser memory. The directory-upload fallback exposes files and their paths; a browser may omit empty directories.

ZIP handling uses [JSZip 3.10.1](https://github.com/Stuk/jszip/tree/v3.10.1). Its bundled license is in `vendor/JSZip-LICENSE.md`. The typeface is the repository's Atkinson Hyperlegible.


To create the standalone offline download from this checkout, run
`python3 EchoelStudio/Web/standalone.py Echoelmusic-Browser-Studio.html`.
The Chromium integration check for native song copies is
`python3 EchoelStudio/Web/Tests/format6_roundtrip.py Song.echoel copy.echoel.zip`.
It accepts a native format-5 package, a spatial format-6 package or a format-7 package with note pitch bends, uses Playwright's installed Chromium
(or `--chromium /path/to/chromium`), verifies the source and downloads an edited copy.

The offline mixer regression opens a narrow browser window, edits pan, mute and solo, checks a source conflict, then saves and reopens the mix. Run it with Playwright in Chromium, Firefox or WebKit:

    python3 EchoelStudio/Web/Tests/mixer_roundtrip.py --browser firefox

Pass `--song Song.echoel --output edited.zip` to check an existing package and keep the edited copy.

## World Jam

Open [World Jam](WorldJam/WorldJamClient/index.html) in both browsers, or open **Song → Jam → World Jam** in an iOS build containing this feature. For the portable browser file, run `python3 EchoelStudio/Web/WorldJam/standalone.py Echoelmusic-World-Jam.html`. The client also works from an HTTPS static host. Microphone support depends on browser permissions and secure-context support.

The host selects the tempo and creates an invitation. The guest pastes it, chooses **Use partner’s code**, and sends the reply back. The host pastes the reply and chooses **Use partner’s code**. Exchange codes with the intended partner through a private channel. For restrictive NATs or firewalls select **Private TURN relay** on both ends and enter the operator’s short-lived credentials. The app supplies no relay or account. The selected discovery/relay service is first contacted when creating or answering a code.

Both players hear local pads immediately through their own audio hardware. In **One bar later**, remote pad events preserve the strike’s beat position one 4/4 bar later. **Live** plays them as soon as the peer receives them. The host owns the fixed tempo. The optional metronome shares its phase. Clock offset uses the midpoint of the freshest low-RTT probes, so directional network asymmetry can shift playback. The display reports the sample’s RTT and offset uncertainty. Events missing their scheduling deadline are skipped. **Share microphone** adds live WebRTC audio with the delay of that device and network. Headphones prevent the partner’s audio feeding back. End the connection on either device to stop sharing.

Run the two-browser check with `python3 EchoelStudio/Web/Tests/world_jam.py --chromium /path/to/chromium`. It uses local connections and a synthetic microphone. A two-country headphone/loopback recording remains a separate acceptance test.
