#!/usr/bin/env bash
# Send one CLI command to the dev server over JSON-RPC and print the result JSON.
#
#   scripts/lms.sh serverstatus 0 10
#   scripts/lms.sh albums 0 5 tags:la
#   scripts/lms.sh albuminfo items 0 20 album_id:3
#   PLAYER=aa:bb:cc:dd:ee:ff scripts/lms.sh status - 1
#
# Every word is one CLI parameter. Reference: http://localhost:9000/html/docs/cli-api.html
set -euo pipefail

http="${LMS_HTTP:-9000}"
player="${PLAYER:-}"

params="$(printf '%s\n' "$@" | perl -MJSON::PP -e 'my @a = map { chomp; $_ } <STDIN>; print JSON::PP->new->encode(\@a)')"
body="{\"id\":1,\"method\":\"slim.request\",\"params\":[\"$player\",$params]}"

curl -sf -X POST -H 'Content-Type: application/json' -d "$body" "http://localhost:$http/jsonrpc.js" \
	| perl -MJSON::PP -e 'local $/; my $r = JSON::PP->new->decode(<STDIN>); print JSON::PP->new->pretty->canonical->encode($r->{result} // {})'
