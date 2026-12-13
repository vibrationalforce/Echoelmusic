"""Run the Studio preflight locally. No upload, workflow dispatch or RELEASE edit.

python3 scripts/studio_preflight.py                # full Core, DSP, Engine
python3 scripts/studio_preflight.py --workers 1    # low-memory host
python3 scripts/studio_preflight.py --quick        # feedback on Learn & performance controls only

Starts with the cheap consistency gates. Each Swift package has a separate build
directory. Tests within a package retain their ordinary order. An empty XCTest run
is an error even if Swift exits successfully. Skips are reported separately.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass
import os
from pathlib import Path
import re
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
COUNTS = re.compile(r'Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures?\b')

@dataclass(frozen=True)
class Result:
    name: str
    seconds: float
    passed: bool
    summary: str
    detail: str = ''

def run(name, command, package=False):
    started = time.monotonic()
    try:
        proc = subprocess.run(command, cwd=ROOT, stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, text=True, errors='replace')
    except OSError as error:
        return Result(name, time.monotonic() - started, False, str(error))
    elapsed = time.monotonic() - started
    passed = proc.returncode == 0
    lines = proc.stdout.strip().splitlines()
    summary = lines[-1] if lines else f'exit {proc.returncode}'
    if package:
        matches = COUNTS.findall(proc.stdout)
        if matches:
            total, skipped, failures = (int(value or '0') for value in matches[-1])
            passed = passed and failures == 0 and total > skipped
            summary = f'{total} total, {skipped} skipped, {failures} failures'
        else:
            passed = False
            summary = 'No XCTest summary'
    errors = [line for line in lines if 'error:' in line.lower() or ' failed ' in line or line.startswith('BLOCK ')]
    detail = '' if passed else '\n'.join((errors or lines)[-20:])
    return Result(name, elapsed, passed, summary, detail)

def batch(tasks, workers):
    results = []
    with ThreadPoolExecutor(max_workers=workers) as pool:
        futures = [pool.submit(run, *task) for task in tasks]
        for future in as_completed(futures):
            result = future.result()
            results.append(result)
            mark = 'PASS' if result.passed else 'FAIL'
            print(f'{mark}  {result.name}  {result.seconds:.1f}s  {result.summary}', flush=True)
            if result.detail:
                print(result.detail, file=sys.stderr, flush=True)
    return all(r.passed for r in results)

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--quick', action='store_true')
    parser.add_argument('--workers', type=int, choices=(1, 2, 3), default=min(3, os.cpu_count() or 1))
    args = parser.parse_args()
    start = time.monotonic()
    print('Local checks only. Apple build, signing and device acceptance are separate.', flush=True)
    if not batch([
        ('Integration', ['bash', 'EchoelStudio/Support/CI/release_checks.sh']),
        ('Swift rules', [sys.executable, '.claude/hooks/verify-after-edit.py', '--tree'])
    ], args.workers):
        return 1
    packages = ['Core'] if args.quick else ['Core', 'DSP', 'Engine']
    workers = min(args.workers, len(packages))
    jobs = max(1, min(4, (os.cpu_count() or 1) // workers))
    tasks = []
    for package in packages:
        command = ['swift', 'test', '--package-path', f'EchoelStudio/{package}', '-j', str(jobs)]
        if args.quick:
            command += ['--filter', 'StudioFeatureIndexTests|PerformanceControlTests|LearnGuideTests']
        tasks.append((package, command, True))
    ok = batch(tasks, workers)
    mode = 'Focused tests only' if args.quick else 'Three packages'
    print(f'{mode} · {time.monotonic()-start:.1f}s wall time', flush=True)
    return 0 if ok else 1

if __name__ == '__main__':
    sys.exit(main())
