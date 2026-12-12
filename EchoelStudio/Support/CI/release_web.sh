#!/usr/bin/env bash
# Isolated website routes and local media. No real streaming, purchase or broadcast.
set -euo pipefail
cd "$(dirname "$0")/../../.."
browser=${1:?expected chromium, firefox or webkit}
shift
args=(--browser "$browser" "$@")
failed=0
for test in EchoelStudio/Web/Tests/{mixer_roundtrip,assistant,live_tools,immersive_assistant}.py \
            scripts/tests/{beta_visitor_journey,site_navigation,digital_shop,direct_sale}.py; do
  echo "Testing $test on $browser"
  options=()
  if [[ $test == scripts/tests/site_navigation.py && $browser == firefox ]]; then
    # In a headless Firefox session the audio device may be absent. Exercise recovery there.
    options+=(--allow-missing-audio-output)
  fi
  python3 "$test" "${args[@]}" "${options[@]}" || failed=1
done
exit "$failed"
