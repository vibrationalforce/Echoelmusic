/* Original two-bar phrase. Sound starts only after activation and stops on page exit. */
(() => {
    const button = document.getElementById('play-sketch');
    const note = document.getElementById('preview-note');
    const Context = window.AudioContext || window.webkitAudioContext;
    if (!button || !Context) return;
    const pitches = [52, 57, 60, 59, 52, 55, 60, 64];
    let playing = null;
    function stop() {
        if (!playing) return;
        const old = playing;
        playing = null;
        old.close().catch(() => {});
        button.textContent = 'Play sound preview';
        note.textContent = 'Browser demo · 4 seconds';
    }
    button.hidden = false;
    button.addEventListener('click', async () => {
        if (playing) { stop(); return; }
        let context;
        try {
            context = new Context();
            playing = context;
            button.textContent = 'Stop sound preview';
            note.textContent = 'Opening audio output…';
            const timeout = setTimeout(() => {
                if (playing === context && context.state !== 'running') {
                    stop();
                    note.textContent = 'Audio output unavailable. Check your sound device and try again.';
                }
            }, 2500);
            try { await context.resume(); } finally { clearTimeout(timeout); }
            if (playing !== context) return;
            const start = context.currentTime;
            pitches.forEach((pitch, beat) => {
                const voice = context.createOscillator();
                const gain = context.createGain();
                const onset = start + beat * 0.5;
                voice.type = 'triangle';
                voice.frequency.value = 440 * 2 ** ((pitch - 69) / 12);
                gain.gain.setValueAtTime(0, onset);
                gain.gain.linearRampToValueAtTime(0.13, onset + 0.02);
                gain.gain.exponentialRampToValueAtTime(0.0001, onset + 0.48);
                voice.connect(gain).connect(context.destination);
                if (beat === pitches.length - 1) voice.onended = () => { if (playing === context) stop(); };
                voice.start(onset);
                voice.stop(onset + 0.5);
            });
            note.textContent = 'Playing the two-bar sketch';
        } catch {
            if (!playing || playing === context) { stop(); note.textContent = 'Audio output unavailable. Check your sound device and try again.'; }
        }
    });
    window.addEventListener('pagehide', stop);
    document.addEventListener('visibilitychange', () => { if (document.hidden) stop(); });
})();
