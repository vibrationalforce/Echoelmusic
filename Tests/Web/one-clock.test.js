const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const page = fs.readFileSync(path.join(__dirname, '../../docs/one-clock.html'), 'utf8');
const script = page.match(/<script>\s*([\s\S]*?)\s*<\/script>/)[1];

function setup() {
    const timers = new Map();
    const elements = {};
    let nextTimer = 1;
    let audio;
    for (const id of ['fill', 'word', 'word-de', 'count', 'clock', 'sound']) {
        elements[id] = {
            attributes: id === 'sound' ? { 'aria-pressed': 'false' } : {},
            setAttribute(name, value) { this.attributes[name] = value; },
            getAttribute(name) { return this.attributes[name]; },
            addEventListener(name, callback) { this[name] = callback; },
        };
    }

    class AudioContext {
        constructor() {
            audio = this;
            this.currentTime = 0;
            this.destination = {};
            this.levels = [];
            this.suspends = 0;
        }
        createOscillator() {
            return { frequency: {}, connect() {}, start() {} };
        }
        createGain() {
            return {
                gain: { value: 0, setTargetAtTime: value => this.levels.push(value) },
                connect() {},
            };
        }
        resume() { return Promise.resolve(); }
        suspend() { this.suspends++; return Promise.resolve(); }
    }

    const window = {
        AudioContext,
        matchMedia: () => ({ matches: false }),
        setTimeout(callback, delay) {
            const id = nextTimer++;
            timers.set(id, { callback, delay });
            return id;
        },
        clearTimeout(id) { timers.delete(id); },
    };
    vm.runInNewContext(script, {
        window,
        document: { getElementById: id => elements[id] },
        Date, Math,
    });
    return {
        elements,
        get audio() { return audio; },
        runTimers(delay) {
            for (const [id, timer] of [...timers]) {
                if (timer.delay === delay) {
                    timers.delete(id);
                    timer.callback();
                }
            }
        },
    };
}

test('turning sound off keeps ticks from restoring the volume', () => {
    const app = setup();
    app.elements.sound.click();
    app.runTimers(50);
    app.elements.sound.click();
    assert.equal(app.audio.levels.at(-1), 0);
    app.runTimers(50);
    assert.equal(app.audio.levels.at(-1), 0);
    app.runTimers(300);
    assert.equal(app.audio.suspends, 1);
});

test('turning sound back on cancels the pending suspension', () => {
    const app = setup();
    app.elements.sound.click();
    app.elements.sound.click();
    app.elements.sound.click();
    app.runTimers(300);
    assert.equal(app.elements.sound.getAttribute('aria-pressed'), 'true');
    assert.equal(app.audio.suspends, 0);
});

test('a failed audio resume reports the failure and allows retry', async () => {
    const app = setup();
    app.elements.sound.click();
    app.audio.resume = () => Promise.reject(new Error('blocked'));
    app.elements.sound.click();
    app.elements.sound.click();
    app.runTimers(50);
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(app.elements.sound.getAttribute('aria-pressed'), 'false');
    assert.match(app.elements.sound.textContent, /unavailable/);
    assert.equal(app.audio.levels.at(-1), 0);
});
