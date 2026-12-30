# EchoelAI fixed evaluation v1

Run this developer-only suite from a separately reviewed revision of the evaluator. The iOS app and AUv3 do not depend on this package. The runner exports the Core sources from two specific Git commits into temporary directories and compiles the same evaluator against each. The candidate supplies its product prompt and planner. It never supplies the oracle, test inputs or baseline results.

The eight synthetic cases cover fractional tempo, track-specific mute and pan, a conflicting instruction inside a track name, an explicitly requested removal, a missing track, an unsupported service request, a two-edit plan, and a changed document generation. Both tracks already contain a musical phrase. Exact comparison of the complete project also catches unrequested notes, deleted phrases and unrelated parameter changes. The oracle sets the expected document properties directly. The observed path uses the same EchoelAIRequest, CreativeSongTool, AgentTools and ProjectStore as the product. The removal must require explicit destructive approval. Each successful editing preview must leave the original document and history alone until applied. Applying it must add precisely one undo step and undo must restore the complete original project. The unavailable-model fallback exercises a manual Song Tools edit and its undo independently.

## Deterministic replay

Use Python 3.12 or later, Git and a Swift 6 toolchain. Run from the repository root and choose a fresh output directory.

```sh
python3 EchoelStudio/Core/Evaluation/compare.py \
  --reference 9d0e02f95e15a306c2eef6aea031277685022467 \
  --candidate HEAD --mode replay --output ./local-replay-results
```

Replay injects the fixed wire responses into the production proposal path. The result measures the planner, exact edit, preview, approval and undo. It supplies no model score or inference time. Review the task set, evaluator and hash in comparison.json before using that hash as an independently held pin. To protect a blind holdout from future prompt tuning, keep the independent curator's synthetic paraphrases outside the product checkout and pass their v1 JSON file with --cases at both stages. Only the song summary and musician's request are sent to the model. The oracle and replay responses are excluded.

## On-device model comparison

Run on the same supported Apple Silicon Mac with Foundation Models available. Supply the independently recorded model asset/version and pin for this trial. The public API reports availability, and the runner records the OS build, hardware model, Swift version and source commits. An unknown asset version remains missing evidence. These are Mac measurements. Actual iPhone latency, VoiceOver reachability and user approval in the product UI require an iPhone run.

```sh
python3 EchoelStudio/Core/Evaluation/compare.py \
  --reference 9d0e02f95e15a306c2eef6aea031277685022467 \
  --candidate HEAD --mode model --rounds 3 \
  --model-version "$MODEL_ASSET_VERSION" --suite-sha256 "$REVIEWED_EVALUATOR_SHA256" \
  --output ./local-model-results
```

Each request receives a fresh tool-free local session, the product instructions and the same synthetic song. The comparison alternates revision order. Local private-permission JSON files hold the exact synthetic prompts, responses, changed-state checks and inference durations. No provider call, remote fallback or release action is included. An unavailable backend produces unavailable rows and no inference samples. A malformed response or failed inference never earns credit for an appropriate refusal.

The v1 benchmark passes when every candidate trial passes, the synthetic prompts agree, and both manual fallbacks work. Model mode additionally requires three paired rounds, independently identified model and evaluator versions, a usable model on both revisions, a valid inference time for every trial of both revisions and a p95 no more than 25 percent plus 100 ms over the reference. These thresholds belong to this benchmark and do not publish a build. The CLI exits with status 2 for an incomplete or failed comparison. A protected approval of the evaluator and any eventual product decision stay with its independent reviewer.

Eight cases in three rounds make 24 expected times for each revision. `latencySamples` in comparison.json counts the valid and the invalid ones. A valid time is a finite number above zero. If a single one is missing, that revision's p95 stays null and the comparison fails, because the missing time can be the slowest. Two rounds with exactly the same times count as one copied round. Both revisions run the bytes that were hashed, so a case or evaluator file edited meanwhile has no part in the result. A system or toolchain that changed during the run leaves the comparison open. The public API does not name the model asset. An asset replaced between two rounds of one run stays invisible here.

compare.py is part of the hashed evaluator. Every change to it needs a new review and a new pin, and a pin approved for an earlier evaluator stops the comparison. Which times count is tested without Swift, a model or a network:

```sh
python3 scripts/tests/test_studio_evaluation.py -v
```
