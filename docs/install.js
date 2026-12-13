/* The web app is optional. Only show an installation button when the browser offers one. */
(() => {
    const install = document.getElementById('install');
    const offline = document.getElementById('offline');
    let invitation;
    addEventListener('beforeinstallprompt', event => {
        if (typeof event.prompt !== 'function') return;
        event.preventDefault();
        invitation = event;
        install.hidden = false;
    });
    install.addEventListener('click', async () => {
        if (!invitation) return;
        const request = invitation;
        invitation = null;
        install.hidden = true;
        try { await request.prompt(); }
        catch { offline.closest('details').open = true; }
    });
    addEventListener('appinstalled', () => {
        invitation = null;
        install.hidden = true;
    });
    if ('serviceWorker' in navigator && 'caches' in window) {
        navigator.serviceWorker.ready.then(async () => {
            const files = ['/echoelai/', '/echoelai/studio.html', '/echoelai/rehearsal.html'];
            const saved = await Promise.all(files.map(file => caches.match(file)));
            if (saved.every(file => file?.ok)) {
                offline.textContent = 'Song editor and rehearsal saved for offline use in this browser.';
            }
        }).catch(() => {});
    }
})();
