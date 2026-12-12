// Pure read-only inference. The returned value can only name a source card.
function makeEchoelGuide(model) {
    const vocabulary = new Map(model.vocabulary.map((feature, i) => [feature, i]));
    const bytes = s => Uint8Array.from(atob(s), c => c.charCodeAt(0));
    const weights = new Int8Array(bytes(model.weights).buffer);
    const idf = new DataView(bytes(model.idf).buffer);
    const count = model.labels.length;
    return function selectCard(query) {
        const folded = query.slice(0, 400).toLowerCase().replace(/ß/g, 'ss')
            .normalize('NFD').replace(/[\u0300-\u036f]/g, '');
        const present = new Set();
        for (const word of folded.match(/[a-z0-9]+/g) || []) {
            present.add('=' + word);
            const padded = '^' + word + '$';
            for (let i = 0; i + 4 <= padded.length; i++) present.add(padded.slice(i, i + 4));
        }
        let norm = 0;
        const sums = new Float64Array(count);
        for (const feature of present) {
            const index = vocabulary.get(feature);
            if (index === undefined) continue;
            const value = idf.getUint16(index * 2, true) / 1000;
            norm += value * value;
            for (let j = 0; j < count; j++) sums[j] += value * weights[index * count + j];
        }
        if (!norm) return null;
        const scores = Array.from(sums, (sum, i) => model.bias[i] + sum * model.gain / Math.sqrt(norm));
        const best = scores.indexOf(Math.max(...scores));
        const probability = 1 / scores.reduce((s, score) => s + Math.exp(score - scores[best]), 0);
        // Return a related source only with a strong, unambiguous lead.
        if (model.labels[best] === 'clarify' || probability < 0.53) return null;
        return model.labels[best];
    };
}
