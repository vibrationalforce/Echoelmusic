#!/bin/bash
# A Swift process can exit without printing a source-level "error:" line.
set -u
log=$1
bundle=$2
if [[ -f "$log" ]]; then
  awk 'tolower($0) ~ /error:|stack dump|segmentation fault|signal [0-9]+|killed|out of memory|nonzero exit|command .* failed/ {
    if (++matches <= 80) print NR ": " substr($0, 1, 1400)
  }' "$log"
fi
if [[ -d "$bundle" ]]; then
  xcrun xcresulttool get build-results --path "$bundle" | python3 -c '
import json, sys
result = json.load(sys.stdin)
print("Xcode build result:", result.get("status"), "errors:", result.get("errorCount"))
for issue in result.get("errors", [])[:40]:
    print(json.dumps(issue, ensure_ascii=False)[:2000])
' || true
fi
