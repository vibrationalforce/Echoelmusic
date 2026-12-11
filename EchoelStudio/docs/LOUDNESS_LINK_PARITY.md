# Linked LUFS control: cross-platform parity reference

Desktop draft: https://github.com/vibrationalforce/Desktop-Plug-Ins/pull/8 ; requirement: https://github.com/vibrationalforce/Desktop-Plug-Ins/issues/7 .

The SDK-free C++ and Swift reference controllers were compiled locally on Linux and gave identical printed results for fractional target changes, up/down response, gain bounds, invalidation and invalid input at 44.1/48/96/192 kHz. This is a controller test only, not a rendered LUFS/true-peak or host acceptance result.

Proposed source optimizations: Whirltool invariant cutoff glide; Squish skip identical coefficient updates. Full Swift package tests and app builds have not been run for this draft. No claimed CPU improvement without a benchmark.

Remaining: connect calibrated signed gain before the existing true-peak limiter; retain the old parameter IDs and normalized ranges, add an opt-in continuous −30…−5 LUFS target and preserve host/project state. Invalidate or require reverification when material/settings change; use independent BS.1770 output and true-peak measurement of the complete replayable program. Distinguish instant target/limiter response from verified integrated loudness. Wire the same contract through EffectKernel, standard effect registry, Studio UI, AUv3, automation and offline mastering. Align Whirltool transport/modulation/sidechain/bypass and Squish transient/sidechain/tail/automation behavior across C++ and Swift using rendered golden fixtures and block partition tests. No release or package claim.
