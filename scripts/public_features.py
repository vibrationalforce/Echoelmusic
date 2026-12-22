"""Publish only the public fields of a reviewed Studio evidence snapshot.

python3 scripts/public_features.py [--write] [--revision <full reviewed Git SHA>]
The revision lives in the generated report. The marketing branch and the app
can ship separately. --current also checks visible fields against the checkout.
"""
import argparse
from datetime import date
from html import escape
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
PAGE = ROOT / 'docs/features.html'
SOURCE = 'EchoelStudio/FEATURE_MATRIX.json'
START, END = '<!-- feature-list:start -->', '<!-- feature-list:end -->'
GROUPS = {
    'Record & arrange': 'recording arrangement editing transport media project',
    'Play & compose': 'audio instrument drums composition midi sound_design',
    'Mix & export': 'mixing effects mastering plugins export',
    'Motion & biofeedback': 'sensors bio haptics',
    'Space, film & visuals': 'spatial visual video film stage',
    'Live & collaboration': 'clock connectivity jam streaming collaboration',
    'Devices & connections': 'devices platform interop web',
    'Accessibility & tools': 'accessibility onboarding ai',
    'Quality & release': 'quality security release commerce governance',
}
LABELS = {
    'implementation': ('Source', {
        'OWNER_PATH_ON_MAIN':'File in main branch', 'OWNER_PATH_ON_CANDIDATE':'File in a draft',
        'PROPOSED':'Proposed', 'RESEARCH':'Research', 'DEFERRED':'On hold',
        'UNMEASURED':'Unassessed', 'DRAFT_UNMAPPED':'Draft, source unconfirmed'}),
    'integration': ('Controls', {
        'ENTRY_PINNED':'Path traced in code', 'ENTRY_PARTIAL':'Partly traced',
        'DOOR_FOUND':'Entry found in code', 'NO_ENTRY':'No entry found', 'NOT_TRACED':'Not traced'}),
    'automated_tests': ('Test', {
        'LINUX_CI_PASS_ON_CANDIDATE':'Linux packages passed on an earlier revision',
        'CI_PASS_EARLIER_CANDIDATE':'Earlier test passed', 'CI_FAILING':'Earlier failure, recheck needed',
        'TESTS_NOT_RESOLVED':'Test not located', 'NOT_TRACED':'No linked test',
        'BROWSER_ACTION_PASS':'Browser test passed', 'BROWSER_ROUNDTRIP_PASS':'Browser round trip passed',
        'LOCAL_PACKAGE_PASS':'Local package test passed', 'NATIVE_TEST_PENDING':'Apple test pending'}),
    'independent_validation': ('Separate check', {
        'NONE':'None recorded', 'BROWSER_OUTPUT_READ':'Browser result inspected',
        'FILE_REFERENCE_HOST_OPEN':'File read separately, host check open'}),
    'device_host_acceptance': ('Device or host', {
        'NEVER_TESTED_ON_RECORD':'No result recorded', 'FAIL_EARLIER_BUILD':'Earlier failure',
        'PARTIAL_EARLIER_BUILD':'Earlier partial check', 'PASS_EARLIER_BUILD':'Earlier pass'}),
    'distribution': ('iOS build', {
        'OWNER_PATH_IN_UPLOADED_BUILD':'File present in build', 'NOT_IN_UPLOADED_BUILD':'Source or control absent',
        'NOT_DISTRIBUTED':'No distribution recorded', 'TESTFLIGHT_GROUP_OFFER':'Offered to an internal group',
        'FIX_NOT_IN_BUILD':'Change absent from build'}),
}
# No reviewer notes, names of private resources, internal links, diagnostics or test fixtures.
def titles():
    result = {}
    for line in (ROOT / 'scripts/feature_titles.tsv').read_text(encoding='utf-8').splitlines():
        code, name, german = line.split('\t')
        rid = 'ST-' + code
        if rid in result or not name.strip() or not german.strip():
            raise ValueError(f'Check public title and search terms for {rid}')
        result[rid] = (name, german)
    return result

NAMES = titles()
# Optional instructions belong only to the reviewed draft. None imply availability.
NOTES = {
    'ST-014':'In the draft, hold Arrange and choose Arrange Only. Add a track and tap an empty bar. In Session, a playing clip shows its bar and beat. VoiceOver offers Read Loop Position. Changing views keeps the current source. Choose Back to Arrangement to return the tracks.',
    'ST-015':'Monitor a take, then play it back. Check the input and the recorded track separately.',
    'ST-019':'In the draft, open Arrange → Loop. First bar 5 and last bar 8 repeat four full bars. Or hold a clip or region and choose Loop These Bars. Opening a song clears this selection.',
    'ST-021':'Choose WAV for a mix, stems for separate audio tracks or MIDI for editable notes.',
    'ST-026':'In the draft, choose Map Body in Sound or Mixer. Pick a signal and a destination. Open Your mappings in Modulate to adjust it with Type Depth or remove it.',
    'ST-034':'Optional camera input for music. The draft checks for fresh frames after an interruption. Recovery still needs testing on a phone.',
    'ST-133':'Purchases and restores are hidden while the pack is off sale.',
    'ST-141':'An earlier check found tempo drift. Verify timing before relying on this for a performance.',
    'ST-189':'The public site accepts requests for iPhone testing by email. It takes no payment.',
}
STATUS = {'review':'Needs review', 'open':'Needs testing', 'test':'Test recorded',
          'plan':'Proposed or on hold', 'output':'Output checked'}

def evidence(row):
    """The same six reviewed fields for Learn and the website."""
    d = row['dimensions']
    if set(d) != set(LABELS) or d['device_host_acceptance']['current_candidate'] != 'NOT_TESTED':
        raise ValueError(f"{row['id']}: review device coverage and update public wording")
    states = {k:v['state'] for k,v in d.items()}
    build_only = (states['automated_tests'] == 'CI_PASS_EARLIER_CANDIDATE'
                  and not d['automated_tests'].get('classes'))
    items = []
    for key,(title,names) in LABELS.items():
        value = names[states[key]]
        if key == 'automated_tests' and build_only:
            value = 'Earlier unsigned build compiled'
        if key == 'integration' and row['id'] == 'ST-133' and states[key] == 'NO_ENTRY':
            value = 'Catalog visible, checkout unavailable'
        if key == 'distribution' and d[key].get('build'):
            value += ' · ' + str(d[key]['build'])
        items.append((title, value))
    if not states['implementation'].startswith('OWNER_PATH_'):
        status = 'plan'
    elif states['device_host_acceptance']=='FAIL_EARLIER_BUILD' or states['automated_tests']=='CI_FAILING' or states['integration']=='NO_ENTRY':
        status = 'review'
    elif states['independent_validation']!='NONE':
        status = 'output'
    elif build_only or states['automated_tests'] in ('TESTS_NOT_RESOLVED','NOT_TRACED','NATIVE_TEST_PENDING'):
        status = 'open'
    else:
        status = 'test'
    return status, items

def describe(row):
    status, pairs = evidence(row)
    items = [f'<dt>{title}</dt><dd>{escape(value)}</dd>' for title, value in pairs]
    rid = row['id']
    title, german = NAMES[rid]
    name = escape(title)
    note = f'<p class="note">{escape(NOTES[rid])}</p>' if rid in NOTES else ''
    domain = escape(row['domain'])
    return (f'<details class="entry" id="{rid}" data-status="{status}" data-de="{escape(german)}">'
            f'<summary><span>{name}</span><small>{STATUS[status]}</small></summary>'
            f'{note}<div><a href="#{rid}" aria-label="{rid} · Link to {name}">{rid}</a> · {domain}</div><dl>{"".join(items)}</dl></details>')

def grouped_rows(data):
    if data['schema'] != 'echoelmusic-studio-feature-evidence-v2':
        raise ValueError('Unsupported matrix format')
    rows = data['rows']
    ids = {row['id'] for row in rows}
    if not rows or len(ids)!=len(rows) or not all(re.fullmatch('ST-[0-9]{3,}',n) for n in ids):
        raise ValueError('Missing, duplicate or invalid matrix ID')
    if ids != NAMES.keys() or not set(NOTES).issubset(ids):
        raise ValueError('Public titles must match every reviewed matrix ID')
    buckets = {k:[] for k in GROUPS}
    for r in rows:
        key, = [k for k,v in GROUPS.items() if r['domain'].replace(' ','_') in v.split()]
        buckets[key].append(r)
    return buckets

def listing(data, rev):
    buckets = grouped_rows(data)
    rows = data["rows"]
    sections = []
    for name,entries in buckets.items():
        if entries:
            sections.append(f'<details class="group"><summary>{escape(name)}<span>{len(entries)}</span></summary>\n'
                            + '\n'.join(map(describe, entries)) + '\n</details>')
    stamp = date.fromisoformat(data['snapshot_date']).strftime('%d %b %Y')
    link = f'https://github.com/vibrationalforce/Echoelmusic/blob/{rev}/EchoelStudio/FEATURE_MATRIX.md'
    return ('\n'+f'<p class="stamp">{len(rows)} entries · {stamp}</p>\n'
            '<p class="scope">Includes plans and earlier tests. Device and host checks are pending.</p>\n'
            + '\n'.join(sections)
            + f'\n<p class="source"><a href="{link}">Full evidence on GitHub</a></p>\n        ')

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--revision')
    parser.add_argument('--current',action='store_true')
    parser.add_argument('--write',action='store_true')
    args=parser.parse_args()
    html=PAGE.read_text()
    before, middle = html.split(START)
    old, after = middle.split(END)
    rev=args.revision or re.search(r'/blob/([0-9a-f]{40})/EchoelStudio/FEATURE_MATRIX.md',old)[1]
    if not re.fullmatch('[a-f0-9]{40}', rev):
        raise ValueError('Expected full revision')
    # A shallow release checkout need not contain the separate website snapshot commit.
    if args.current and not args.write:
        data=json.loads((ROOT / SOURCE).read_bytes())
    else:
        data=json.loads(subprocess.check_output(['git','show',rev+':'+SOURCE],cwd=ROOT))
    expected = listing(data,rev)
    if args.write:
        PAGE.write_text(before+START+expected+END+after)
    elif expected != old:
        raise SystemExit('Website matrix differs from the evidence snapshot')
    print(f"{len(data['rows'])} rows, {len(set(r['domain'] for r in data['rows']))} domains, pinned to {rev[:9]}")

if __name__ == '__main__':
    main()
