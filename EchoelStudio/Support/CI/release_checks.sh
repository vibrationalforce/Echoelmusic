#!/usr/bin/env bash
# Read-only integration checks. Run from a checkout including the historical release commits.
set -euo pipefail
cd "$(dirname "$0")/../../.."
ci=EchoelStudio/Support/CI
web=EchoelStudio/Web
python3 "$ci/check_feature_matrix.py" --paths
python3 scripts/iphone_features.py
python3 "$ci/test_feature_matrix.py"
python3 "$ci/check_plugin_format_matrix.py"
python3 "$ci/test_plugin_format_matrix.py"
python3 "$ci/test_render_hazards.py"
python3 "$ci/test_render_changes.py"
python3 "$ci/check_render_changes.py"
python3 EchoelStudio/Native/Tests/CI/test_watch_receipt.py
bash -n EchoelStudio/Native/Tests/CI/watch-pair.sh
python3 "$web/Assistant/knowledge.py" --verify-git
python3 "$web/Tests/test_owner_knowledge.py"
python3 scripts/beta_platforms.py --selftest
python3 scripts/beta_platforms.py
python3 scripts/sales_offer.py
python3 scripts/storefront.py
python3 scripts/public_features.py --current
python3 scripts/tests/site_consistency.py
python3 scripts/tests/test_storefront.py
python3 scripts/tests/test_shop_platforms.py
python3 scripts/tests/test_studio_preflight.py
python3 scripts/tests/test_studio_evaluation.py
python3 docs/research/av-jam/jam_simulation.py
# Generated pages must be identical to what the app embeds, including the reviewed sources.
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
python3 "$web/Assistant/build.py" --docs "$work"
for file in echoelai/index.html echoelai/studio.html echoelai/rehearsal.html live/index.html; do
  cmp "$work/$file" "docs/$file"
done
echo "Integration checks passed. Device, host and distribution results are separate."
