/* Update silently. A new deployment must not close controls, wipe focus or reset a search.
   The service worker obtains fresh HTML on navigation and keeps a copy for offline use. */
if ('serviceWorker' in navigator) {
    navigator.serviceWorker.register('/sw.js', { updateViaCache: 'none' })
        .catch(error => console.warn('Offline support unavailable', error));
}
