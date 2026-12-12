(() => {
    Object.assign(words, {
        guideTitle: ['Ask EchoelAI offline', 'EchoelAI offline fragen'],
        guideLabel: ['Your question about Echoelmusic or its principles', 'Deine Frage zu Echoelmusic oder seinen Grundsätzen'],
        guideSubmit: ['Find a source', 'Quelle suchen'],
        guideMissing: ['I couldn’t match this question to a source with enough confidence. Which topic did you mean?',
            'Ich kann diese Frage keiner Quelle sicher zuordnen. Welches Thema meinst du?']
    });
    const data = JSON.parse(q('guide-model').textContent);
    const selectCard = makeEchoelGuide(data.model);
    const topics = new Map(data.cards.map(card => [card.id, card]));
    const out = q('guide-result');
    const field = q('guide-question');
    let questionAsked = false;
    let selected = null;
    function display() {
        out.replaceChildren();
        if (!questionAsked) return;
        const lang = language === 'de' ? 1 : 0;
        const card = topics.get(selected);
        if (card) {
            out.append(element('h3', card.title[lang]), element('p', card.summary[lang]), link(t('readSource'), card.source));
            return;
        }
        out.append(element('p', t('guideMissing')));
        for (const topic of topics.values()) {
            const choice = button(topic.title[lang], () => {
                selected = topic.id;
                display();
                const heading = out.querySelector('h3');
                heading.tabIndex = -1;
                heading.focus();
            });
            out.append(choice, document.createTextNode(' '));
        }
    }
    q('guide-form').addEventListener('submit', event => {
        event.preventDefault();
        if (!field.value.trim()) return;
        selected = selectCard(field.value);
        questionAsked = true;
        display();
    });
    field.addEventListener('input', () => { questionAsked = false; display(); });
    q('lang').addEventListener('change', display);
    q('home').insertBefore(q('echoel-guide'), q('request').labels[0]);
    applyLanguage();
})();
