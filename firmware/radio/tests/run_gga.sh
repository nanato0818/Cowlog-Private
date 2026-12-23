#!/usr/bin/env bash
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
lib="${1:-$here/../child/.pio/libdeps/cowlog_collar/TinyGPSPlus/src}"
if [ ! -f "$lib/TinyGPS++.cpp" ]; then
  echo "Pass the TinyGPSPlus src directory as the first argument." >&2
  exit 1
fi
out="$(mktemp -d)"
trap 'rm -rf "$out"' EXIT
"${CXX:-c++}" -DARDUINO=10819 -std=c++17 -I"$here/gps_host" -I"$lib" \
  -fsanitize=address,undefined "$here/test_gga.cpp" "$lib/TinyGPS++.cpp" -o "$out/gga"
"$out/gga"
