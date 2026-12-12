/* One modal for the public site, including the two self-contained legacy layouts. */
(() => {
    const trigger = document.getElementById('navToggle');
    const menu = document.getElementById('menuOverlay');
    if (!trigger || !menu) return;
    if (typeof menu.showModal !== 'function') return;
    const closeButton = menu.querySelector('.menu-close');
    const desktop = matchMedia('(min-width: 900px)');
    document.documentElement.classList.add('has-mobile-menu');
    trigger.addEventListener('click', () => {
        menu.showModal();
        document.documentElement.classList.add('menu-open');
        trigger.setAttribute('aria-expanded', 'true');
        closeButton.focus();
    });
    closeButton.addEventListener('click', () => menu.close());
    menu.addEventListener('click', event => {
        if (event.target.closest('a[href]')) menu.close();
    });
    menu.addEventListener('close', () => {
        document.documentElement.classList.remove('menu-open');
        trigger.setAttribute('aria-expanded', 'false');
        const target = desktop.matches
            ? document.querySelector('.nav-links [aria-current="page"], .nav-links a') : trigger;
        if (target) target.focus({preventScroll: true});
    });
    desktop.addEventListener('change', () => {
        if (desktop.matches && menu.open) menu.close();
    });
    window.addEventListener('pagehide', () => { if (menu.open) menu.close(); });
})();
