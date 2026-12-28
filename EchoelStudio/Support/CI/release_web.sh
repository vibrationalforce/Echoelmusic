#!/usr/bin/env bash
# Isolated website routes and local media. No real streaming, purchase or broadcast.
set -euo pipefail
cd "$(dirname "$0")/../../.."
browser=${1:?expected chromium, firefox or webkit}
shift
args=(--browser "$browser" "$@")
failed=0
for test in EchoelStudio/Web/Tests/{director_worlds,mixer_roundtrip,assistant,live_tools,immersive_assistant}.py \
            scripts/tests/{beta_visitor_journey,site_navigation,digital_shop,direct_sale,web_install}.py; do
  echo "Testing $test on $browser"
  python3 "$test" "${args[@]}" || failed=1
done
exit "$failed"
