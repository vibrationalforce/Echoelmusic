"""Model timed events across a link. No sockets, measured routes or assumed clock symmetry."""
import json
import math
import random

RATE = 48000
BPM = 150
STEP = 60000 / BPM / 4                              # sixteenth note, ms
N = 10000
CITIES = {"Hamburg": (53.55, 9.99), "Berlin": (52.52, 13.40),
          "New York": (40.71, -74.01), "Tokio": (35.68, 139.69)}

def distance(a, b):
    lat1, lon1 = map(math.radians, a)
    lat2, lon2 = map(math.radians, b)
    h = math.sin((lat2-lat1)/2)**2 + math.cos(lat1)*math.cos(lat2)*math.sin((lon2-lon1)/2)**2
    return 6371.0 * 2 * math.asin(min(1, math.sqrt(h)))

def percentile(values, p):
    s = sorted(values)
    return s[math.ceil(p*len(s))-1]

def profile_draw(rng, baseline, jitter):
    # Synthetic directional delay per delivered packet; occasional shared-route queue bursts.
    return baseline + rng.uniform(0, jitter) + (rng.uniform(20, 85) if rng.random() < 0.02 else 0)

def simulate(name, baseline, jitter, loss, seed):
    rng = random.Random(seed)
    calibration = [profile_draw(rng,baseline,jitter) for _ in range(1200)]
    guard = 4.0  # assumed bound on receiver clock mapping error, milliseconds
    setup = 8.0  # synth scheduling / receiver playout reservation, milliseconds
    lead = max(1, math.ceil((percentile(calibration,0.99)+guard+setup)/STEP))*STEP
    due, packets, direct, errors = {}, [], [], []
    drops = duplicates = late = played = 0
    for i in range(N):
        # The player's microtiming is retained, including in the delayed room.
        source = i*STEP+rng.uniform(-12,12)
        due[i] = source+lead
        if rng.random() < loss:
            drops += 1
            continue
        delay = profile_draw(rng,baseline,jitter)
        direct.append(delay+setup)
        packets.append((source+delay,i))
        if rng.random() < 0.015:
            packets.append((source+delay+rng.uniform(1,30),i))
    seen = set()
    for arrival, i in sorted(packets):
        if i in seen:
            duplicates += 1
            continue
        seen.add(i)
        target = due[i]+rng.uniform(-guard,guard)
        if arrival+setup > target:
            late += 1
            continue
        observed = round(target*RATE/1000)*1000/RATE
        assert observed+0.5*1000/RATE >= arrival+setup
        errors.append(abs(observed-due[i]))
        played += 1
    assert played+late+drops == N and len(seen) == N-drops
    assert max(errors) <= guard+500/RATE and lead % STEP == 0
    return dict(profile=name,events=N,calibration_p99_ms=round(percentile(calibration,.99),2),
                scheduled_offset_ms=lead,played_once=played,late=late,lost=drops,
                repeats_discarded=duplicates,delivered_direct_p95_ms=round(percentile(direct,.95),2),
                scheduled_error_p95_ms=round(percentile(errors,.95),3))
def results():
    routes=[]
    for city, point in CITIES.items():
        if city=="Hamburg":
            continue
        km=distance(CITIES["Hamburg"],point)
        routes.append(dict(to=city,km=round(km),ideal_air_ms=round(km/299792.458*1000,2),
                           ideal_fiber_ms=round(km/204000*1000,2)))
    return dict(bpm=BPM,subdivision_ms=STEP,sample_rate=RATE,routes=routes,scenarios=[
        simulate("regional",7,4,0.002,341),
        simulate("long_haul",61,22,0.01,342),
        simulate("congested",93,92,0.035,343)])
if __name__=="__main__":
    print(json.dumps(results(),indent=2))
