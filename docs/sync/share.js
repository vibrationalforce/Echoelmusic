/* The permanent link also works with a long press, context menu or no script. */
(() => {
    const link = document.querySelector('a[data-share]');
    if (!link || !navigator.clipboard || typeof navigator.clipboard.writeText !== 'function') return;
    const label = 'Copy link';
    link.textContent = label;
    link.setAttribute('aria-live', 'polite');
    let reset;
    link.addEventListener('click', async event => {
        if (event.ctrlKey || event.metaKey || event.altKey || event.shiftKey) return;
        event.preventDefault();
        clearTimeout(reset);
        try {
            await navigator.clipboard.writeText(link.href);
            link.textContent = 'Link copied';
            reset = setTimeout(() => { link.textContent = label; }, 2500);
        } catch {
            // Expose the clean URL for manual copying when clipboard access is denied.
            link.textContent = link.href;
        }
    });
})();
