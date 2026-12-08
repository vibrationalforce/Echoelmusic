#!/bin/bash
# A Swift process can exit without printing a source-level "error:" line.
set -u
log=$1
bundle=$2
if [[ -f "$log" ]]; then
  awk '
    function context(line) {
      if (++details <= 32) print NR ": " substr(line, 1, 480)
    }
    # The frontend also dumps its full command line. Only report its diagnostic frames.
    /^[[:space:]]*([0-9]+\.[[:space:]]*)?(Program arguments:|Environment variables:|export[[:space:]]|[[:alpha:]_][[:alnum:]_]*=)/ { contextEnd = 0; next }
    /^[[:space:]]*[0-9]+\.[[:space:]]+While / ||
    /^[[:space:]]*([0-9]+\.[[:space:]]*)?(Apple Swift version|Swift version|Compiling with effective version|While (evaluating request|running |emitting SIL|silgen ))/ {
      context($0)
      contextEnd = NR + 2
      next
    }
    NR <= contextEnd && /^[[:space:]]*((for |on )?(SIL [Ff]unction |SILFunction )|for .*\(at .*\.swift:[0-9]+)/ { context($0); next }
    NR <= contextEnd && tolower($0) !~ /error:/ &&
      match($0, /^[[:space:]]*(at |\(at )?[^[:space:]]+\.swift:[0-9]+(:[0-9]+)?/) {
      context(substr($0, RSTART, RLENGTH))
      next
    }
    { contextEnd = 0 }
    tolower($0) ~ /error:|stack dump|segmentation fault|signal [0-9]+|killed|out of memory|nonzero exit|command .* failed/ {
      if (++matches <= 80) print NR ": " substr($0, 1, 1400)
    }
  ' "$log"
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
