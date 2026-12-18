# Keep the last phrase: render-safe staging

`RecentInstrumentPhrase` is an internal stereo PCM staging component. It does not record anything
in the app on its own. It has no microphone tap, file writer, network path or default-on pre-roll.
Keep returns an in-memory value once; it is not a request to persist audio.

## Before exposing the controls

- Use the selected built-in instrument lane's own stereo bus before its inserts, sends, fader and
  output mixing; source entry is in `EngineCore.mixLanes`. Exclude hosted units, previews, backing
  tracks, click, returns and external input. The AVAudioEngine master/stream tap and legacy
  RetroCapture are both wrong sources. The candidate bus includes notes arranged on the same
  track while the transport plays; for a first live-only mode, allow arming only while stopped
  and discard on start, session/song/track change or when the instrument is no longer eligible.
- Bind the object to the exact song session, track and graph/rate at the control point. Use the
  existing snapshot lifetime or an equivalent render acknowledgement. If the graph stops, dispose
  of the producer only after teardown; never let a render callback free the buffers.
- No collection before **Enable phrase buffer**; show a persistent armed indicator. **Keep last
  phrase** requests freeze at the next render boundary. **Discard** and backgrounding cancel,
  clear queued results, and cannot persist anything. After a successful freeze accept another
  explicit **Add to Arrangement** before any file/placement transaction; cancel retains no copy.
  Never expose a silent/missing snapshot as a successful take.
- Default 4 s; staging refuses windows beyond 8 s, rates outside 8–192 kHz and render blocks above
  4,096 frames. At 48 kHz the default stereo buffer is 1.536 MB. No render allocation, waits or
  channel-format conversion. Main-actor sample extraction must be measured when wired to UI.
- Before enabling on iPhone, compare armed/disarmed render p99/max over identical live playing;
  test background, interruption, route/sample-rate and document changes, remote transport start,
  VoiceOver, independent stereo/route isolation, first/last frame and a real commit/undo.
