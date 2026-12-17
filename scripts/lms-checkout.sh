#!/usr/bin/env bash
# Print the path of a Lyrion Music Server source checkout, cloning one if needed.
# Override with LMS_DIR=/path/to/slimserver. Override the branch with LMS_BRANCH.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
dir="${LMS_DIR:-$root/.lms/slimserver}"

if [[ ! -f "$dir/slimserver.pl" ]]; then
	mkdir -p "$(dirname "$dir")"
	echo "Cloning LMS-Community/slimserver into $dir ..." >&2
	git clone -q --depth 1 ${LMS_BRANCH:+--branch "$LMS_BRANCH"} \
		https://github.com/LMS-Community/slimserver.git "$dir" >&2
fi

echo "$dir"
