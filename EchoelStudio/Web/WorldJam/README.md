# World Jam

Open **Song → Jam → World Jam** in the iPhone or iPad app, or build the same page for a browser.

```sh
python3 EchoelStudio/Web/WorldJam/standalone.py WorldJam.html
```

Open the file in a browser with Web Audio. Some browsers require an HTTPS origin for microphone access, the clipboard or file verification. Use headphones. Save before leaving the view.

## Play with one partner

1. Set the host tempo. **Live** plays remote pads on arrival and skips strikes that are more than half a second late. **One bar later** schedules them on the next bar and skips late events. **One beat later** does the same within a beat, for short links; both players need this version. All play your own pads locally. No mode shifts incoming microphone audio.
2. On both devices choose the connection method in **Network settings**. The default is the local network. Internet discovery contacts Google STUN. Restrictive networks may require your own TURN service with short-lived credentials. The app supplies no relay. A code reveals connection details and can include addresses. Exchange codes privately with the intended partner.
3. Choose **Create invitation**. The guest pastes the invitation, chooses **Use partner’s code** and returns the reply. The host pastes the reply and chooses **Use partner’s code**.
4. Sharing a microphone is optional. The browser sends live audio using its negotiated codec, including when both peers are on Wi-Fi. Stopping the mic, losing capture or closing the link stops automatic sampling. In Studio, recording, monitoring, streaming or screen capture blocks the view and ends sharing. No automatic microphone restart.
5. For a common sketch, both players agree to share notes. Each gets two tracks of four bars. Review conflicts and keep a note, chord or rest. Save both revisions before disconnecting. A revision has no audio. Loading and offering a WAV is a separate choice, as is accepting it. Editing that lane or changing tempo invalidates the render.

## When the link drops

A browser needs a few seconds to notice a lost line. The page then shows **Link interrupted**.

- Your pads sound here only. What you play meanwhile is not sent later. What you played before the page noticed the loss can reach your partner late. Their page skips it.
- A partner’s strike that had already arrived still sounds in its place one bar later. One that was played before the link came back and arrives only afterwards stays silent.
- Your own loop plays on from the last shared beat, and you can start it. It follows the shared clock again when the link is back. It also plays on while the page is hidden, until you stop it.
- Shared notes and sounds differ from pads. They wait here and go out once the link is back, unless you change or withdraw them first. What was handed over before cannot be taken back.
- A microphone that is on stays on, and your partner hears it again after the return. The page says so both times. Tap **Share microphone** again to turn it off.
- A microphone request that is still open is void. A late permission opens nothing.

After the return the page measures the shared clock afresh. It does the same when a phone moves to another network and the browser reports the new path. Three answers are enough, most often within a few tenths of a second. Your pads go out meanwhile. Your partner’s wait for the clock and then sound in their place.

When the browser gives up on the line, the connection and the microphone end and the loop plays on. A new link needs fresh codes. Creating or answering an invitation stops the loop. Start it again once the shared clock is there. **End connection**, a shielded view and hiding the page with an open microphone stop the loop as well.

## Audio and timing

The controller runs outside the audio callback, once a second during microphone sharing. It reads outgoing stream feedback, recent changes in path RTT, available capacity and queue pressure. It never uses incoming microphone jitter to infer outgoing loss. Local audio and the project have no dependency on the bitrate controller. A busy link slows reliable file chunks without delaying pad events on purpose. Notes and audio use separate channels.

Only an identified Opus stream with a supported single encoding receives a maximum bitrate. The initial limit is 128 kb/s. The five ceilings are 48, 80, 128, 192 and 256 kb/s. A lower existing limit wins. Recovery needs at least three fresh healthy reports spanning nine seconds after a six-second cooldown. Some receivers send feedback only every several seconds. A gap above 15 seconds clears recovery evidence. A new path, clock reset or local sampling gap above five seconds resets the baseline. Unsupported senders keep browser control. Readback confirms the configured ceiling, never the payload rate.

**Check connection quality** separates pad round trip, Web Audio output estimates, incoming RTP jitter and recent measured buffer delay. The 16 ms receive target is a hint. Actual buffer delay can be higher. These readings cannot measure physical instrument-to-headphone delay. The page never uploads diagnostics.

**Export .echoel ZIP** keeps the original PCM samples of each active render and wraps them in a new WAV without private metadata. The receiver verifies transferred WAV bytes and the matching lane before replacement. **Save float WAV** renders the local loop at 48 kHz stereo float32, retaining headroom. **16-bit WAV** is a listening copy. Neither mix records live pads or the microphone. Local source preservation cannot guarantee a lossless hardware or Bluetooth path.

## Reproduce

Run from the repository root with Node and Playwright installed. The WebRTC check uses two Chromium processes and a synthetic 330 Hz input. Editor checks use a test bus. The long policy test represents 86,400 simulated seconds.

```sh
node --test EchoelStudio/Web/Tests/jam_*_test.cjs EchoelStudio/Web/Tests/score_test.cjs
python3 EchoelStudio/Web/Tests/world_jam.py
python3 EchoelStudio/Web/Tests/together.py --browser chromium
python3 EchoelStudio/Web/Tests/together.py --browser webkit
python3 EchoelStudio/Web/Tests/together.py --browser firefox --offline-render-only
```

On hardware, compare matching sample rates, buffer sizes and sessions before and during a jam. Capture local and remote impulses on a common recording clock. Log median, p99 and maximum physical delay separately from render load, overruns and missed callbacks. Repeat on a wired link, Wi-Fi and cellular with brief congestion and a route change. Verify the original PCM again after closing the link.
