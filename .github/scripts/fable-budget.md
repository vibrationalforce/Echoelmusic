# Fable public review budget

All participating repositories submit public Swift reviews through the manual workflow
in vibrationalforce/Echoelmusic on main. Each review competes for the same lifetime
100 USD campaign balance, including prior campaign expenditure. Only the central
runner needs an Anthropic key. Review code and tests always come from the trusted
main checkout. Source excerpts are fetched anonymously at an immutable commit.

## Operation

- **enqueue** validates and stores the public repository, commit, ranges, focus,
  priority and combined input size. The focus is public Git history. Source text
  and API keys stay out of the ledger. Submit a concrete suspected defect, one
  bounded question and the smallest excerpt plus relevant test.
- **review** submits and attempts that exact task. If a higher-ranked task is pending,
  it leaves the new task queued. **next** attempts one task from the shared queue.
  Blockers precede regressions, then improvements. Within a class the smaller
  prepared UTF-8 input wins; the task digest breaks ties. Reordered ranges, a
  duplicate dispatch, or a priority change do not buy a second review.
- **status** shows opening expenditure, settled list-price usage, active holds and
  remaining campaign funds in millionths of a dollar. An outstanding run ID can
  be looked up at https://github.com/vibrationalforce/Echoelmusic/actions/runs/RUN_ID.
  Enqueue and status do not contact Anthropic.
- Example for the outstanding arrangement-loop accessibility review at commit
  `1b69a8b85d6c4f371cc6bca8028cd6aa6c85d28b`: submit the public ranges
  `EchoelStudio/App/Views/ArrangeView.swift:423-510,EchoelStudio/Core/Tests/EchoelCoreTests/ArrangingTests.swift:493-502`
  with priority `regression` and focus “Which loop-boundary edits are reachable
  by VoiceOver? Identify a missing interaction and a regression test.” The
  example is not enqueued by installation.

## Provisioning and scope

The runner only updates the existing `fable-budget.json` on the fixed branch
`budget/uvf-2026-12-10` in vibrationalforce/Echoelmusic. It cannot bootstrap a
zero balance after a missing or deleted ledger. Provision an initially disabled
ledger only once for this campaign:

```json
{
  "campaign": "uvf-2026-12-10",
  "enabled": false,
  "opening": 100000000,
  "repositories": ["vibrationalforce/echoelmusic"],
  "tasks": {}
}
```

Record previously incurred costs in `opening` (micro-USD, rounded up). The sample
holds back the full 100 USD until that amount is known. Add up to 15 approved
public repositories using lower-case full names. Protect the ledger branch against
deletion, force pushes and unreviewed manual edits. Keep the workflow's main
branch protected and allow the central job's built-in token to update the ledger.
Never roll back the file, reuse the opening template, prune settled entries or fork
the ledger for a new runner. Missing access, missing state and invalid state fail
closed. Provider and repository setup are separate from collecting offline tests.

Before enabling paid work, verify the key's dedicated Anthropic workspace, its
actual spend limit and remaining funds, billing terms, global routing suitability,
and that auto-reload is off. Isolate other consumers of its credentials. For
example, the separate `vibrationalforce/unc` Claude workflow is outside this
controller. Any old workflow ref with access to the key or another application
using the same key can spend outside this ledger. A monthly provider limit can
reset during a campaign; this ledger has no time-based reset. This patch neither
queries nor provisions the provider account. Keep the campaign disabled when
these prerequisites or the opening expenditure are unknown.

## Accounting and recovery

1. An update carries the current content SHA and must return the new expected
   blob SHA. Only an explicit GitHub conflict is retried, with fresh validation
   and priority selection. A lost write acknowledgement cannot authorize a send.
2. The runner durably holds **8.552448 USD** before contacting either Anthropic
   endpoint. The 20,000 input estimate and 4,096 output cap normally imply at most
   **0.323840 USD estimated**. Because token counting is approximate, the hold uses
   1,048,576 input tokens and 4,096 output tokens at 8 and 40 micro-USD per token.
   Requests pin standard-only capacity and global routing and omit tools and caching.
   A single outstanding hold pauses further paid work across all repositories.
   The final balance below one full hold stays unspent.
3. Free count failures are marked skipped at zero. After sending Messages, the
   workflow settles actual reported token counts at the pinned list rates, including
   truncated reviews. Any unsupported billing feature, lost response, crash or
   failed settlement keeps the reservation outstanding unless the settlement was
   durably acknowledged in GitHub. There is no automatic expiry or Messages retry.
4. To reconcile a stranded hold, disable new reservations, confirm the runner has
   terminated, inspect the run and its ledger history, and reconcile with provider
   records for the dedicated workspace. If attribution is uncertain, book the full
   hold conservatively. Update that row to settled with the verified or conservative
   amount, keeping its ID and run. If costs exceed the hold or pricing changes, leave
   the campaign disabled and correct the accounting before further sends.
   Only a proven, zero-cost preflight failure may be requeued manually.

Reproduce on Python 3.11+ from the repository root:

```sh
python3 -I -m unittest discover -s .github/scripts -p test_anthropic_code_review.py
python3 -I -m unittest discover -s .github/scripts -p test_fable_budget.py
```

The race test uses a loopback GitHub Contents API double. Other provider responses
are simulated. Live account verification, external callers, tax and invoices are
outside these tests. The standalone smoke workflow also runs offline.

References: [model and prices](https://platform.claude.com/docs/en/models/fable-5-2/whats-new-fable-5-2),
[token counting](https://platform.claude.com/docs/en/build-with-claude/token-counting),
[workspace spend limits](https://platform.claude.com/docs/en/manage-claude/workspaces),
[GitHub conditional file updates](https://docs.github.com/en/rest/repos/contents#create-or-update-file-contents).
