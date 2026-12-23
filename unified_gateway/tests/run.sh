#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
M="${MIZULOG_NODE:-../PlatformIO/Projects/WaterLevel_node}"
C="${COWLOG_RADIO:-../firmware/radio}"
if [ ! -d "$M/test" ] && [ -z "${MIZULOG_NODE:-}" ]; then M="../../Mizulog/PlatformIO/Projects/WaterLevel_node"; fi
if [ ! -d "$C/tests" ] && [ -z "${COWLOG_RADIO:-}" ]; then C="../../Cowlog-Private/firmware/radio"; fi
if [ ! -d "$M/test" ] || [ ! -d "$C/tests" ]; then
  echo 'Clone Cowlog-Private and Mizulog side by side or set MIZULOG_NODE and COWLOG_RADIO.' >&2
  exit 1
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for f in tests/maintenance.cpp tests/unified.cpp tests/switch.cpp "$M"/test/{production,distance_reader,upload_schedule,runtime_config,level_policy,queue_policy,diagnostic_protocol,radio_health}_test.cpp "$C"/tests/{test_debug,test_reading_limits}.cpp; do
 clang++ -std=c++17 -fsanitize=address,undefined -Wall -Wextra -Werror -Iinclude -Iwater -I.pio/libdeps/unified_s3/ArduinoJson/src "$f" -o "$tmp/check"
 UBSAN_OPTIONS=halt_on_error=1 "$tmp/check" >/dev/null
 echo "PASS $(basename "$f")"
done
python3 tests/spool.py
python3 "$C/tests/test_busy_pin.py"
python3 "$C/tests/test_boot_guard.py"
python3 tests/images.py "$@"
python3 tests/replay.py
