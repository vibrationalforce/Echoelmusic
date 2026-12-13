"""Cross-check the production Swift clock diagnostic against a linear program (SciPy)."""
import json
from pathlib import Path
import random
import subprocess
import tempfile

import numpy as np
from scipy.optimize import linprog

ROOT = Path(__file__).resolve().parents[3]
SOURCE = ROOT / "EchoelStudio/Engine/Sources/EchoelEngine/JamClockWindow.swift"
DRIFT = 100 / 1_000_000

DRIVER = """
import Foundation
struct Case: Decodable {
    let now: Double
    let probes: [[Double]]
}
let cases = try JSONDecoder().decode([Case].self, from: FileHandle.standardInput.readDataToEndOfFile())
for sample in cases {
    let observations = sample.probes.map {
        JamClockWindow.Exchange(sent: $0[0], hostReceive: $0[1], hostSend: $0[2], received: $0[3])
    }
    switch JamClockWindow.assess(observations, at: sample.now, minimumSamples: 4) {
    case let .bounded(range): print(range.lowerBound, range.upperBound)
    case .incompatible: print("incompatible")
    case .collecting: print("collecting")
    }
}
"""


def linear_program(probes, now):
    # Independent variables are the offsets at the timestamp knots. Constrain
    # only neighbouring knots, independently of the production envelope method.
    times = sorted({now} | {t for s, _, _, r in probes for t in (s, r)})
    n = len(times)
    eye = np.eye(n)
    rows, ceilings = [], []
    for i, (start, end) in enumerate(zip(times, times[1:])):
        step = eye[i + 1] - eye[i]
        rows.extend([step, -step])
        ceilings.extend([DRIFT * (end - start)] * 2)
    for s, a, b, r in probes:
        rows.extend([eye[times.index(s)], -eye[times.index(r)]])
        ceilings.extend([a - s, r - b])

    ends = []
    for sign in (1, -1):
        solution = linprog(sign * eye[times.index(now)], A_ub=rows, b_ub=ceilings,
                           bounds=(None, None), method="highs",
                           options={"primal_feasibility_tolerance": 1e-10,
                                    "dual_feasibility_tolerance": 1e-10})
        if solution.status == 2:
            return None
        if not solution.success:
            raise RuntimeError(solution.message)
        ends.append(sign * solution.fun)
    return ends


def examples():
    yield {"now": 3.1, "probes": [[s, s + .01, s + .01, s + .1] for s in range(4)]}
    yield {"now": 5, "probes": [[s, s, s, s] for s in range(4)]}
    rng = random.Random(631)
    for idx in range(240):
        probes = []
        time = rng.uniform(0, 1000)
        offset = rng.uniform(-20, 20)
        for j in range(rng.randint(4, 16)):
            spacing = rng.uniform(.2, 1)
            time += spacing
            offset += spacing * rng.uniform(-DRIFT, DRIFT)
            outward, inward = rng.uniform(0, .07), rng.uniform(0, .13)
            pause = rng.uniform(.001, .05)
            duration = outward + inward + pause
            end_offset = offset + duration * rng.uniform(-DRIFT, DRIFT)
            shift = 1.0 if idx % 3 == 0 and j == 2 else 0
            probes.append([time, time + offset + outward + shift,
                           time + duration + end_offset - inward + shift, time + duration])
            time += duration
            offset = end_offset
        rng.shuffle(probes)
        yield {"now": time + rng.choice([0, .5, 600, 10000]), "probes": probes}


def main():
    cases = list(examples())
    with tempfile.TemporaryDirectory() as temp_dir:
        folder = Path(temp_dir)
        driver, binary = folder / "main.swift", folder / "check"
        driver.write_text(DRIVER, encoding="utf-8")
        subprocess.run(["swiftc", str(SOURCE), str(driver), "-o", str(binary)], check=True)
        run = subprocess.run([str(binary)], input=json.dumps(cases), check=True,
                             text=True, capture_output=True)
    bounded = conflicting = 0
    for index, (case, line) in enumerate(zip(cases, run.stdout.splitlines(), strict=True)):
        expected = linear_program(**case)
        if expected is None:
            if line != "incompatible":
                raise AssertionError((index, line, expected))
            conflicting += 1
        else:
            actual = [float(x) for x in line.split()]
            np.testing.assert_allclose(actual, expected, rtol=0, atol=1e-8, err_msg=f"case {index}")
            bounded += 1
    print(f"{bounded} bounded and {conflicting} incompatible histories matched HiGHS.")


if __name__ == "__main__":
    main()
