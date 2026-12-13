"""Join full Linux XCTest logs to Studio action IDs, preserving the six release dimensions.

Pass a folder containing Core.log, DSP.log and Engine.log from unfiltered
`swift test --package-path EchoelStudio/<package>` runs on one source revision.
Supply that revision explicitly. Its matrix is read from local Git history, even if the
tool is checked out on a different branch. The logs do not authenticate their own provenance.
Output is JSON on stdout. No upload or file changes.
"""
import argparse
from collections import defaultdict
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
PACKAGES = ('Core', 'DSP', 'Engine')
# Related unit suites. An optional substring narrows a suite to the relevant cases.
# Hardware and host-only interactions must not acquire a software pass by association.
RELATED = {
    3: 'ClipComposition:Bass IdeaEngine',
    5: 'DrumKitRideMidTom DrumKitRim DrumKitCowbellClave',
    6: 'EffectKernel OwnPlugin:FreeEffects',
    11: 'LiveEQKernel DeepmasterLiveKernel',
    12: 'ChannelVocoder SpectralPeaks StudioVocoder',
    14: 'Arranging ArrangeContacts ClipGrid ArrangeZoom',
    15: 'Recording InputMonitor AudioInputRequests',
    19: 'LoopPoints AudioClipLoopPoints ArrangeContacts:Loop PerformanceControl:Loop',
    24: 'EarlierSongImport LegacySharedTake LegacySong',
    25: 'Subtitles NoteTranscriber BreakSlicing',
    27: 'PhoneMotion TiltFilterControl TiltSound',
    30: 'HeadphoneSpatial:Axes HeadphoneSpatial:Directions ConnectionsPacket:ADMPosition',
    33: 'RRIntervalHygiene HRVNormalization',
    34: 'PulseTrust RPPGConditioning RPPGExposureLock PulsePeriodEstimator CameraBeatHistory',
    35: 'HealthPulse',
    37: 'HeadphoneSpatializer HeadphoneSpatial',
    38: 'Ambisonics',
    40: 'ConnectionsPacket ConnectionsMessages ConnectionsPolicy',
    42: 'IAMFExport',
    59: 'JamClockWindow',
    61: 'ClockDelivery MIDITimecode',
    63: 'GrooveAndCycle:Groove',
    64: 'GrooveAndCycle:LaneCycle',
    65: 'GrooveAndCycle:Retrigger',
    66: 'GrooveAndCycle:Accent',
    67: 'ClipComposition:PhraseVariation',
    68: 'ClipComposition:Reverse',
    69: 'ClipComposition:DoubleTime',
    72: 'IdeaEngine:Kick',
    73: 'MIDIFile:Bends MIDIFileImport:Bends ClipComposition:PitchBend',
    76: 'REAPERStemProject',
    79: 'FilmStoryboard',
    80: 'FilmBriefDraft',
    83: 'OTIOExport:Warp EDLExport:Warp',
    86: 'SphericalVideoMetadata',
    88: 'SpatialObject',
    89: 'PhoneMotionRecording RecordedMotionExport PhoneMotionExport',
    90: 'ShakeTrigger',
    114: 'ClockDelivery:Stop ClockStopOverflow',
    115: 'ConnectionsPacket:ADMPosition',
    116: 'ConnectionsPacket:ArtNet ConnectionsPacket:DMX ConnectionsPacket:ACN',
    117: 'FieldHaptics',
    130: 'RecordedBodySharing ConnectionsPolicy',
    131: 'Plugin PluginStateCapture PluginReloadNotice',
    134: 'Arpeggio ArpeggioPlayback',
    135: 'WavetableSource WavetablePlayback',
    136: 'PlaySurface TouchVelocity',
    137: 'FieldGrid FieldGridTouches FieldGridSounding',
    138: 'ClickSound CountIn',
    139: 'TapTempo TempoCalculator',
    140: 'TempoMap MeterMap TempoRamp',
    141: 'FlowTempo',
    142: 'OutputOffset OutputOffsetClick',
    143: 'RenderLoad RenderLoadChannelCoverage RenderWatchdog',
    144: 'Temperament TuningBeat NoteSpelling',
    145: 'KeyFinder',
    146: 'StyleGuide StyleLibrary',
    147: 'CycleTone SkyScene',
    148: 'NoteEditing NoteSelection',
    149: 'EuclideanRhythm',
    150: 'MIDIMapping',
    151: 'ClockFollower MIDITimecode',
    152: 'NetworkMIDIAccess',
    153: 'MPELiveThru',
    154: 'MIDIFile:Clip',
    155: 'TakeComp ExportComp TakeCompPlayback ArrangeContacts:Take',
    156: 'LoopRecording',
    157: 'RegionWarp RegionWarpPlayback WarpModeStretch',
    158: 'Hits',
    159: 'Marker MarkerSections',
    161: 'ClipAlias ClipEditing:Split',
    162: 'AudioToMIDI NoteTranscriber',
    163: 'MediaBrowser SoundFingerprint',
    164: 'SamplerFileChoice',
    165: 'VideoTakeLifecycle CameraArbitration',
    167: 'ColorGrade',
    168: 'MixAnalysis',
    169: 'MasteringStyle MasteringStyleSelection',
    170: 'VocalChain VocalStrip',
    171: 'HeadphoneSpatial:Export',
    172: 'FieldLook:Meter',
    173: 'FieldLook:Blend FieldLayer:Blend',
    174: 'OTIOExport ExportComp:Export',
    175: 'Subtitles',
    176: 'ProjectLibraryShareableCopy',
    177: 'LightShow ConnectionsPacket:DMX',
    178: 'ShortcutCommands',
    179: 'SelfTest DiagnosticReport',
    180: 'LearnGuide',
}
CASE = re.compile(r"^Test Case '(\w+Tests)\.(\w+)' (passed|skipped|failed) ", re.M)
TOTAL = re.compile(r"^Test Suite 'All tests' passed at [^\n]+\n\s*Executed (\d+) tests?, "
                   r"with (?:(\d+) tests? skipped and )?0 failures? \(0 unexpected\)", re.M)


def parse_log(content):
    """Reject filters, retried or truncated output, failures and empty suites."""
    text = content.decode('utf-8')
    summaries = TOTAL.findall(text)
    cases = CASE.findall(text)
    if re.search(r"^.*Test run with .*\bfailed\b|^(?:error:|Fatal error:|.* exited with unexpected signal)", text, re.M):
        raise ValueError('the invocation reports a failure outside the XCTest summary')
    if (len(summaries) != 1 or text.count("Test Suite 'All tests' started") != 1
            or "Test Suite 'Selected tests'" in text or re.search(r"^Test (?:Suite|Case) .* failed ", text, re.M)):
        raise ValueError('need one complete, unfiltered, passing XCTest invocation')
    total, skipped = (int(value or 0) for value in summaries[0])
    if (total <= skipped or total != len(cases) or len({c[:2] for c in cases}) != total
            or sum(outcome == 'passed' for _, _, outcome in cases) != total - skipped):
        raise ValueError('missing, duplicate, skipped-only or inconsistent case results')
    return cases


def collect(matrix, folder, revision):
    if not re.fullmatch('[0-9a-f]{40}', revision):
        raise ValueError('supply the full source commit for the test logs')
    suites = defaultdict(list)
    packages = {}
    seen = set()
    for package in PACKAGES:
        content = (folder / (package + '.log')).read_bytes()
        cases = parse_log(content)
        if any(suite in seen for suite, _, _ in cases):
            raise ValueError('duplicate test suite across packages')
        seen.update(suite for suite, _, _ in cases)
        skipped = []
        for suite, method, result in cases:
            if result == 'passed':
                suites[suite].append(method)
            else:
                skipped.append(suite + '.' + method)
        packages[package] = dict(passed=len(cases) - len(skipped), skipped=skipped,
                                 sha256=hashlib.sha256(content).hexdigest())
    actions = {}
    for row in matrix['rows']:
        key = row['id']
        if key in actions or not re.fullmatch('ST-[0-9]{3}', key):
            raise ValueError('duplicate or invalid action ID')
        prior = row['dimensions']['automated_tests']
        filters = [(name, '') for name in prior.get('classes', [])]
        for rule in RELATED.get(int(key[3:]), '').split():
            name, _, fragment = rule.partition(':')
            filters.append((name + 'Tests', fragment))
        matched = defaultdict(set)
        for suite, fragment in filters:
            for method in suites.get(suite, []):
                if fragment.lower() in method.lower():
                    matched[suite].add(method)
        actions[key] = dict(previous=prior['state'], related_cases={k: sorted(v) for k, v in sorted(matched.items())})
    return dict(source=revision, snapshot=matrix['snapshot_date'], packages=packages, actions=actions,
                scope='Named test cases only. UI, hardware, independent validation and distribution remain separate.')


def read_matrix(revision, root=ROOT):
    """Bind the plan to the supplied source revision, never silently to the tool branch."""
    if not re.fullmatch('[0-9a-f]{40}', revision):
        raise ValueError('supply the full source commit for the test logs')
    return subprocess.check_output(
        ['git', 'cat-file', 'blob', revision + ':EchoelStudio/FEATURE_MATRIX.json'], cwd=root)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('logs', type=Path)
    parser.add_argument('--revision', required=True)
    args = parser.parse_args()
    try:
        matrix = read_matrix(args.revision)
        report = collect(json.loads(matrix), args.logs, args.revision)
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.error(str(error))
    report['matrix_sha256'] = hashlib.sha256(matrix).hexdigest()
    print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main()
