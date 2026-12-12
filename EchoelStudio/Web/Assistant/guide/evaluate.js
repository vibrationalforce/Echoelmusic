// Test the shipped quantized selector, including English, German and unsupported questions.
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const read = file => fs.readFileSync(path.join(__dirname, file), 'utf8');
const model = JSON.parse(read('weights.json'));
const select = vm.runInNewContext(read('predict.js') + '\nmakeEchoelGuide', {atob})(model);
const normalize = s => s.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
const seen = new Set(read('train.tsv').trim().split('\n').map(s => normalize(s.split('\t')[2])));
const split = process.argv[2] || 'test';
if (!['test', 'development'].includes(split)) throw Error('Unknown evaluation split');
if (split === 'test') {
    for (const row of read('development.tsv').trim().split('\n')) seen.add(normalize(row.split('\t')[2]));
}
const counts = {};
const byLanguage = {};
for (const row of read(split + '.tsv').trim().split('\n')) {
    const [expected, language, text] = row.split('\t');
    if (!text || seen.has(normalize(text))) throw Error('Duplicate or missing test question: ' + text);
    seen.add(normalize(text));
    const actual = select(text) ?? 'clarify';
    const stats = counts[expected] ??= {correct:0, total:0};
    const lang = byLanguage[language] ??= {correct:0, total:0};
    stats.total++;
    lang.total++;
    if (expected === actual) { stats.correct++; lang.correct++; }
    else console.log(expected, '->', actual, text);
}
console.table(counts);
console.table(byLanguage);
if (select('') !== null || select('🌀') !== null) throw Error('Missing unknown input fallback');
if (Object.values(counts).some(x => x.correct < x.total / 2)) process.exitCode = 1;
