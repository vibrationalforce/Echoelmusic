#!/usr/bin/env python3
"""Read only actual Lab CSV files. Never synthesizes measurements."""
from pathlib import Path
import argparse, csv, random, wave, collections, math
def review(root, rates=(48000, 44100)):
    messages=[]
    for rate in rates:
        output=root/f'renders-{rate}'
        if not (output/'COMPLETE.txt').is_file():
            raise SystemExit(f'Missing COMPLETE for {rate}; results are incomplete')
        with (output/'metrics.csv').open(newline='') as f: rows=list(csv.DictReader(f))
        originals=[r for r in rows if r['variant']=='original']
        factory=[r for r in originals if r['group'].startswith('factory-')]
        factory_by_group=collections.Counter(r['group'] for r in factory)
        vocal=[r for r in originals if r['group']=='vocal-chains']
        assert len(factory)==114 and len(factory_by_group)==38 and set(factory_by_group.values())=={3}, 'Expected initial + 2 new for each of 38 effects'
        assert len(vocal)==7, 'Expected Clean baseline + 6 new chains'
        groups=collections.defaultdict(list)
        for r in rows:
            groups[r['group']].append(r)
            if r['actual_matched_active_lufs']:
                assert abs(float(r['actual_matched_active_lufs'])-float(r['target_active_lufs']))<=.2, f'Loudness match failed: {r["group"]}/{r["preset"]}'
                assert float(r['estimated_matched_dbtp'])<=-1.19
            if r['wav']:
                path=output/r['wav']
                assert path.is_file(), f'Missing {path}'
                with wave.open(str(path)) as w:
                    assert (w.getframerate(),w.getnchannels(),w.getsampwidth())==(rate,2,3)
                    assert w.getnframes()==int(rate*12.4)
        for items in groups.values():
            targets={r['target_active_lufs'] for r in items if r['target_active_lufs']}
            assert len(targets)<=1, 'Mismatched A/B target'
        relevant=[r for r in rows if r['variant'] in ('original','stress','candidate','candidate_stress')]
        flags=collections.Counter(flag for r in relevant for flag in r['flags'].split(';') if flag)
        messages.append(f'{rate} Hz: {len(factory)-38} new factory sounds + {len(vocal)-1} new chains, {len(rows)} rows; WAVs={sum(bool(r["wav"]) for r in rows)}; issues={dict(flags)}')
        with (output/'candidates.csv').open(newline='') as f:
            candidates=list(csv.DictReader(f))
        messages.append(f'{rate} Hz headroom candidates: {len(candidates)}, eligible={sum(r["decision"]=="eligible_for_human_AB" for r in candidates)}')
        for r in candidates:
            messages.append(f'{r["group"]}/{r["preset"]} -> {r.get("candidate_preset",r["preset"])}: true peak {r["original_stress_dbtp"]} -> {r["candidate_stress_dbtp"]} dBTP; stage peak {r["original_stage_peak"]} -> {r["candidate_stage_peak"]} dBFS; {r["decision"]}')
        if rate==48000:
            rng=random.Random(736)
            # Map randomized IDs to original files (key kept separate). This allows the
            # listener to use aliases in the DAW without claiming a completed listening test.
            with (output/'blind-key.csv').open('w',newline='') as f:
                w=csv.writer(f);w.writerow(['group','anonymous_id','wav'])
                for group,items in groups.items():
                    candidates=[r['wav'] for r in items if r['wav']]
                    rng.shuffle(candidates)
                    for i,name in enumerate(candidates,1):w.writerow([group,f'{group}-{i:02}',name])
    report='\n'.join(messages)+'\nHuman auditory evaluation: NOT PERFORMED\n'
    (root/'validated-summary.txt').write_text(report)
    print(report)
if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('root',type=Path);p.add_argument('--rates', nargs='+',type=int,choices=[48000,44100],default=[48000,44100]);args=p.parse_args();review(args.root,args.rates)
