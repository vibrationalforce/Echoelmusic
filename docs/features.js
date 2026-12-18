/* Native details remain available when scripts are disabled. All filtering is local. */
(() => {
    // German spellings with umlauts, plain letters and ae/oe/ue all work offline.
    const normalize = value => value.toLowerCase().normalize('NFD')
        .replace(/[\u0300-\u036f]/g, '').replace(/ß/g, 'ss');
    const groups = Array.from(document.querySelectorAll('.group'), group => ({
        group,
        number: group.querySelector('summary span'),
        entries: Array.from(group.querySelectorAll('.entry'), row => ({
            row,
            words: normalize([row.dataset.de || '', group.querySelector('summary').firstChild.textContent,
                row.querySelector('summary span').textContent, row.querySelector('div').textContent]
                .join(' '))
        }))
    }));
    const search = document.getElementById('find');
    const filter = document.getElementById('state');
    const count = document.getElementById('count');
    function refresh() {
        const words = normalize(search.value).trim().split(/\s+/).filter(Boolean);
        const active = words.length > 0 || filter.value !== '';
        let total = 0;
        for (const {group,number,entries} of groups) {
            let hits = 0;
            for (const {row,words: text} of entries) {
                row.hidden = (filter.value !== '' && filter.value !== row.dataset.status)
                    || !words.every(term => text.includes(term) ||
                        text.includes(term.replace(/([aou])e/g, '$1')));
                if (!row.hidden) hits++;
            }
            group.hidden = hits === 0;
            group.open = active && hits > 0;
            number.textContent = String(hits);
            total += hits;
        }
        count.textContent = !active ? '' : total === 0 ? 'No matches. Try another word or reset.'
            : total === 1 ? '1 match' : total + ' matches';
    }
    function reset() {
        search.value = ''; filter.value = ''; refresh();
        document.querySelectorAll('.entry[open]').forEach(row => { row.open = false; });
    }
    function reveal() {
        if (!/^#ST-[0-9]+$/.test(location.hash)) return;
        const row = document.getElementById(location.hash.slice(1));
        if (!row) return;
        if (row.hidden) reset();
        row.closest('.group').open = true;
        row.open = true;
        row.querySelector('summary').focus({preventScroll:true});
        row.scrollIntoView({block:'start'});
    }
    // A repeat visit to the current hash does not fire hashchange.
    document.querySelectorAll('.shortcuts a').forEach(link => {
        link.addEventListener('click', event => {
            if (link.hash === location.hash && !event.ctrlKey && !event.metaKey && !event.shiftKey && !event.altKey) {
                event.preventDefault();
                reveal();
            }
        });
    });
    search.addEventListener('input',refresh);
    filter.addEventListener('change',refresh);
    document.getElementById('clear').addEventListener('click', () => {
        reset();
        if (location.hash) history.replaceState(null, '', location.pathname + location.search);
        search.focus();
    });
    document.getElementById('filters').hidden = false;
    window.addEventListener('hashchange',reveal);
    if (search.value || filter.value) refresh();
    reveal();
})();
