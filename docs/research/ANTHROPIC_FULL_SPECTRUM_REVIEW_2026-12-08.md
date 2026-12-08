# Anthropic Full-Spectrum Review – evidence, limits, and handoff (2026-12-08)

Baseline: public **vibrationalforce/Echoelmusic** main at **071d3f86a43a72d84e810a422e8ec6e172f9e18b**. This report is **not** a certification, complete repo scan, Claude API run, macOS build, or device acceptance.

## Verified live repository findings

**GitHub review policy.** The workflow at .github/workflows/auto-merge-claude.yml is **disabled_manually** according to the GitHub Actions workflow API. A source file that contains auto-merge commands does not establish that it is operational. Ruleset **Rule1** (ID 28388831) is active for the default branch and requires a PR, but currently demands **zero approving reviews**. A human-review requirement and required checks should be configured using repository rulesets by a repository administrator, separately from any code PR.

**Already-existing factory.** The repository already includes .claude/skills/factory/SKILL.md, .claude/workflows/echoel-factory-review.js, scripts/factory-board.py, and scripts/factory-review-selftest.py. They implement a bounded, multi-lens review loop, local tests and explicit device-open states. A parallel VPS/software factory is unnecessary without measured need. .claude/routines/01-pr-auto-review.md contains cloud-review instructions, but the word “Active” in a document is not a verified execution receipt.

**Release-blocking privacy inconsistency in draft PR #565.** At PR-head **4b5c2a986dfdb59df7bfeaeb88b7fccdb6aaf305**, EchoelStudio/App/Body/PhoneMotionSource.swift implements beginMotionTake, finishMotionTake and recording.commit(to:); Core/Project.swift persists bodyTakes in the song. Yet EchoelStudio/project.yml on the same head claims that Phone Motion readings “are never stored in your song.” This contradiction is confirmed for the **draft candidate**, not claimed as already shipped. Main's PhoneMotionSource.swift does not contain beginMotionTake. Before merging that candidate, correct the truthful permission wording and verify docs/privacy.html, the privacy manifests, storage and all configured body-data egress routes. The project.yml edit is founder-gated under CLAUDE.md and is deliberately not hidden inside this review-infrastructure change.

**Anthropic API execution status.** No direct Anthropic API connection or key was available to this ChatGPT session. Thus **zero** Claude API calls, inference findings, costs or Anthropic test results are being claimed.

## Implementation: a bounded external lens, not another orchestrator

The new **scripts/anthropic-review.py** is read-only and opt-in. It inspects only explicitly named, tracked UTF-8 repository files. Its default behavior is a dry-run printing commit SHA, individual file hashes and size. An explicit **--execute** flag and locally provided ANTHROPIC_API_KEY trigger **one** Anthropic Messages API request, never unattended retries, file writes, a merge, or a release. Maximum source data is **48,000 bytes across 32 files**, with **4,096 maximum output tokens**. Default model: **claude-sonnet-5-5** (the model identifier documented by Anthropic in December 2026).

A preflight rejects path traversal, symlinks, credential filenames, unsafe extensions, untracked files, invalid UTF-8 and recognized private-key/token patterns. This is a risk reduction, **not** a guarantee that the selected code contains no confidential information. Always inspect the exact files before external transmission. Do not review private repo contents without separate data classification. The script's structured JSON output lists every coverage domain as reviewed, insufficient-evidence or not-reviewed. Each finding must cite a selected file and an actual substring on its stated line; unsupported findings are rejected locally. A model opinion never counts as an independent test.

The eight review domains are security, privacy, real-time audio, Swift concurrency, song-format persistence, CI/release, platforms and product claims. Additional workstreams for the existing factory are MIDI/Link, timecode/AAF, spatial/film/video, network/Jam, AUv3 hosting, Watch/visionOS/tvOS, lighting/haptics, and EchoelAI proposal/accept/undo. Domains without relevant input must remain **insufficient evidence**; a single batch does not cover the repository.

## Reproduce the local selftest and dry-run

    python3 -I scripts/anthropic-review.py --selftest
    python3 -I scripts/anthropic-review.py --files EchoelStudio/project.yml EchoelStudio/App/Body/PhoneMotionSource.swift

When a verified developer supplies the key in their environment, has checked the exact files, and accepts API charges, execute a single paid review:

    python3 -I scripts/anthropic-review.py --execute --files EchoelStudio/project.yml EchoelStudio/App/Body/PhoneMotionSource.swift

Never paste keys into prompts, issues, reports or commits. The script makes no network call without --execute. Static reviews require follow-up verification with the existing Factory and CI on the exact head SHA. For real-time audio that includes RT-1 paths and RT-2 p99/max/budget comparisons; for musicians that includes reopened song data, decoded exports, MIDI event timestamps and real device/host observations where required.

## Acceptance matrix

| Risk | Independent release criterion | Status on this review |
| --- | --- | --- |
| GitHub policy | At least one real independent approval and verified CI requirements; no unreviewed bypass | OPEN: zero required approvals |
| Motion/privacy | Saved takes match permission strings, privacy manifests, website and explicit egress settings | BLOCKER before PR #565 merge |
| Anthropic | Real API receipt with model, source SHA, token usage and locally validated report | NOT EXECUTED |
| Render thread | RT-1 concrete call paths, RT-2 baseline/delta p99 and max, hardware where necessary | NOT MEASURED |
| Media/timecode | Independently decode audio, MIDI, AAF and rational timebases | NOT MEASURED |
| Apple ecosystem | Build/test each target and perform device-dependent acceptance | NOT MEASURED |
| Release | Studio CI on same SHA, explicit signing and TestFlight action | UNTOUCHED |

Never mark an AI review green as proof of absence of security vulnerabilities.

## Sources

- Main GitHub branch API: https://api.github.com/repos/vibrationalforce/Echoelmusic/branches/main
- Auto-merge workflow API: https://api.github.com/repos/vibrationalforce/Echoelmusic/actions/workflows/auto-merge-claude.yml
- Ruleset: https://api.github.com/repos/vibrationalforce/Echoelmusic/rulesets/28388831
- Open candidate: https://github.com/vibrationalforce/Echoelmusic/pull/565
- Existing factory: .claude/skills/factory/SKILL.md and .claude/workflows/echoel-factory-review.js
- Original video, thumbnail-only evidence: https://youtu.be/R5FVhtTwIQc
- Anthropic Messages API: https://platform.claude.com/docs/en/api/messages/create
- Structured output: https://platform.claude.com/docs/en/build-with-claude/structured-outputs
