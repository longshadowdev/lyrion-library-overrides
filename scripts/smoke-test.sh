#!/usr/bin/env bash
# Boot LMS with the plugin, check it loaded cleanly, run a scan, stop.
# Exit code is non-zero on failure. Used by CI; safe to run locally.
#
# Put extra checks for your plugin in t/smoke.sh. It runs against the live
# server with LMS_HTTP set and scripts/lms.sh available; exit non-zero to fail.
# Small tagged audio files in t/music/ are copied into the test library.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
export LMS_STATE="${LMS_STATE:-$(mktemp -d)}"
export LMS_MUSIC="${LMS_MUSIC:-$LMS_STATE/music}"
export LMS_HTTP="${LMS_HTTP:-9123}"
export LMS_CLI="${LMS_CLI:-9124}"
name="$(sed -n 's#.*<module>Plugins::\([A-Za-z0-9]*\)::.*#\1#p' "$root/plugin/install.xml")"
uc="$(echo "$name" | tr '[:lower:]' '[:upper:]')"
# Plugin log category at info level, in the server and the scanner it launches.
export LMS_ARGS="${LMS_ARGS:-} --debug plugin.$(echo "$name" | tr '[:upper:]' '[:lower:]')=info"
lms() { "$root/scripts/lms.sh" "$@"; }

cleanup() { "$root/scripts/dev-server.sh" stop >/dev/null || true; }
trap cleanup EXIT

mkdir -p "$LMS_MUSIC"
# Test library: copy t/music (small tagged audio files) if the plugin has one.
[[ -d "$root/t/music" ]] && cp -R "$root/t/music/." "$LMS_MUSIC/"
"$root/scripts/dev-server.sh" start

fail=0
log="$LMS_STATE/logs/server.log"

echo "== plugin loaded"
if grep -E "Plugins::$name|plugin\.$(echo "$name" | tr '[:upper:]' '[:lower:]')" "$log" | grep -iE "error|couldn't|failed|can't locate"; then
	echo "FAIL errors in server.log (above)"; fail=1
fi
if lms getstring "PLUGIN_$uc" | grep -q "\"PLUGIN_$uc\""; then
	echo "ok   strings.txt registered"
else
	echo "FAIL PLUGIN_$uc string not registered: plugin didn't load. Check $log"; fail=1
fi

echo "== scan"
lms rescan >/dev/null
for _ in $(seq 1 120); do
	sleep 1
	[[ "$(lms rescan '?' | perl -MJSON::PP -e 'local $/; print JSON::PP->new->decode(<STDIN>)->{_rescan} // 0')" == 0 ]] && break
done
if [[ -f "$LMS_STATE/logs/scanner.log" ]] && grep -E "Plugins::$name" "$LMS_STATE/logs/scanner.log" | grep -iE "error|couldn't|failed|can't locate"; then
	echo "FAIL errors in scanner.log (above)"; fail=1
else
	echo "ok   scan finished without plugin errors"
fi

if [[ -x "$root/t/smoke.sh" ]]; then
	echo "== t/smoke.sh"
	PATH="$root/scripts:$PATH" "$root/t/smoke.sh" || fail=1
fi

[[ $fail == 0 ]] && echo "SMOKE TEST PASSED" || { echo "SMOKE TEST FAILED (state kept in $LMS_STATE)"; trap - EXIT; cleanup; }
exit $fail
