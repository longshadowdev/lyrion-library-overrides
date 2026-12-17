#!/usr/bin/env bash
# Run Lyrion Music Server from source with this plugin installed (symlinked, so
# edits to plugin/ apply on the next restart).
#
#   scripts/dev-server.sh            # foreground, Ctrl-C to stop
#   scripts/dev-server.sh start      # background; prints the PID
#   scripts/dev-server.sh stop
#   scripts/dev-server.sh status
#
# Environment:
#   LMS_DIR     slimserver checkout (default: clone into .lms/slimserver)
#   LMS_STATE   cache/prefs/logs dir  (default: .lms/state)
#   LMS_MUSIC   music folder to scan  (default: .lms/music)
#   LMS_HTTP    web/JSON-RPC port     (default: 9000)
#   LMS_CLI     telnet CLI port       (default: 9090)
#   LMS_ARGS    extra slimserver.pl args, e.g. "--debug plugin.myplugin=debug"
#
# Web UI: http://localhost:$LMS_HTTP   JSON-RPC: POST http://localhost:$LMS_HTTP/jsonrpc.js
# Logs:   $LMS_STATE/logs/server.log and scanner.log
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
state="${LMS_STATE:-$root/.lms/state}"
music="${LMS_MUSIC:-$root/.lms/music}"
http="${LMS_HTTP:-9000}"
cli="${LMS_CLI:-9090}"
pidfile="$state/lms.pid"
cmd="${1:-run}"

case "$cmd" in
	stop)
		if [[ -f "$pidfile" ]] && kill "$(cat "$pidfile")" 2>/dev/null; then
			echo "stopped $(cat "$pidfile")"; rm -f "$pidfile"
		else
			echo "not running"
		fi
		exit 0 ;;
	status)
		if [[ -f "$pidfile" ]] && kill -0 "$(cat "$pidfile")" 2>/dev/null; then
			echo "running (pid $(cat "$pidfile"), http://localhost:$http)"
		else
			echo "not running"; exit 1
		fi
		exit 0 ;;
	run|start) ;;
	*) echo "usage: $0 [run|start|stop|status]" >&2; exit 1 ;;
esac

lms="$("$root/scripts/lms-checkout.sh")"
name="$(sed -n 's#.*<module>Plugins::\([A-Za-z0-9]*\)::.*#\1#p' "$root/plugin/install.xml")"

mkdir -p "$state"/{cache/InstalledPlugins/Plugins,prefs,logs} "$music"
ln -sfn "$root/plugin" "$state/cache/InstalledPlugins/Plugins/$name"

# Point the server at the music folder on first run.
if [[ ! -f "$state/prefs/server.prefs" ]]; then
	printf -- "---\nmediadirs:\n  - %s\nlibraryname: dev\nwizardDone: 1\n" "$music" > "$state/prefs/server.prefs"
fi

args=(slimserver.pl --cachedir "$state/cache" --prefsdir "$state/prefs" --logdir "$state/logs"
	--httpport "$http" --cliport "$cli" --noupnp ${LMS_ARGS:-})

# LMS refuses to run as root and would switch to "nobody" after creating
# files it then can't write. Run the whole thing as nobody instead.
runner=()
if [[ "$(id -u)" == 0 ]]; then
	chown -R nobody "$state" "$music" 2>/dev/null || true
	chmod o+rx "$root" "$root/plugin" 2>/dev/null || true
	runner=(runuser -u nobody --)
fi

export LC_ALL="${LC_ALL:-C.UTF-8}"
cd "$lms"

if [[ "$cmd" == start ]]; then
	nohup "${runner[@]}" perl "${args[@]}" > "$state/logs/stdout.log" 2>&1 &
	echo $! > "$pidfile"
	for _ in $(seq 1 90); do
		if curl -sf -m 2 -o /dev/null -X POST -d '{"id":1,"method":"slim.request","params":["",["version","?"]]}' "http://localhost:$http/jsonrpc.js"; then
			echo "LMS running (pid $(cat "$pidfile")) at http://localhost:$http with plugin $name"
			exit 0
		fi
		kill -0 "$(cat "$pidfile")" 2>/dev/null || { echo "LMS exited; see $state/logs/" >&2; tail -20 "$state/logs/stdout.log" >&2; exit 1; }
		sleep 1
	done
	echo "LMS didn't answer on port $http within 90s; see $state/logs/" >&2
	exit 1
fi

exec "${runner[@]}" perl "${args[@]}"
