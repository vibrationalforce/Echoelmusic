#!/usr/bin/env bash
# Compile the production remote with an isolated local session double; no Apple device is contacted.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
studio=$(cd "$here/../../.." && pwd)
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
cd "$build"
case "$(uname -s)" in
  Darwin) library=libTestWatchConnectivity.dylib; export DYLD_LIBRARY_PATH="$build:${DYLD_LIBRARY_PATH:-}" ;;
  Linux) library=libTestWatchConnectivity.so; export LD_LIBRARY_PATH="$build:${LD_LIBRARY_PATH:-}" ;;
  *) exit 2 ;;
esac
swiftc -swift-version 6 -emit-module -emit-library -module-name TestWatchConnectivity "$here/ConnectivityStub.swift" -o "$library"
swiftc -swift-version 6 -parse-as-library -D WATCH_TRANSPORT_ACCEPTANCE -module-alias WatchConnectivity=TestWatchConnectivity -I "$build" -L "$build" -lTestWatchConnectivity \
  "$studio/App/Connections/WatchTransportMessage.swift" "$studio/Native/Watch/WatchTransportRemote.swift" \
  "$studio/Native/Watch/WatchTransportProbe.swift" "$here/PollDelivery.swift" -o check
./check registration --register-watch-transport
for budget in 180 360; do
  ./check warm --warm-watch-transport 692F08E8-8B60-4CA2-A71A-492233FE643E "$budget"
done
pids=()
for scenario in late-reply error reconnect lost waiting command-error command-timeout command-missing \
                command-disconnect command-lease command-state command-ok \
                command-stalled command-stalled-revoked; do
  ./check "$scenario" &
  pids+=("$!")
done
result=0
for pid in "${pids[@]}"; do wait "$pid" || result=$?; done
exit "$result"
