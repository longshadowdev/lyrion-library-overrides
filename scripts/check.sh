#!/usr/bin/env bash
# Static checks, no running server needed:
#  - perl -c on every .pm in plugin/, with LMS's own libraries on @INC
#  - install.xml / repo.xml are well-formed
#  - strings.txt uses tabs and every PLUGIN_ token used in code/templates exists
# Exit code is non-zero on any failure. Used by CI.
set -euo pipefail
export LC_ALL="${LC_ALL:-C.UTF-8}"

root="$(cd "$(dirname "$0")/.." && pwd)"
lms="$("$root/scripts/lms-checkout.sh")"
name="$(sed -n 's#.*<module>Plugins::\([A-Za-z0-9]*\)::.*#\1#p' "$root/plugin/install.xml")"
fail=0

# Plugins::<Name>::* must resolve to plugin/*, so expose plugin/ as Plugins/<Name>.
inc="$(mktemp -d)"
trap 'rm -rf "$inc"' EXIT
mkdir -p "$inc/Plugins"
ln -s "$root/plugin" "$inc/Plugins/$name"

echo "== perl -c (LMS: $lms)"
for f in $(cd "$root/plugin" && find . -name '*.pm' | sort); do
	if out=$(cd "$lms" && perl -I"$root/scripts/lib" -I"$inc" -MLMSCheckEnv -c "$inc/Plugins/$name/${f#./}" 2>&1); then
		echo "ok   $f"
	else
		echo "FAIL $f"; echo "$out" | sed 's/^/     /'; fail=1
	fi
done

echo "== XML"
for x in "$root/plugin/install.xml" "$root/repo.xml"; do
	if xmllint --noout "$x" 2>/dev/null || perl -MXML::Simple -e 'XMLin(shift)' "$x" 2>/dev/null \
		|| (cd "$lms" && perl -I"$root/scripts/lib" -MLMSCheckEnv -MXML::Simple -e 'XMLin(shift)' "$x"); then
		echo "ok   ${x#$root/}"
	else
		echo "FAIL ${x#$root/}"; fail=1
	fi
done

echo "== strings.txt"
strings="$root/plugin/strings.txt"
if grep -nE '^ +[A-Z][A-Z_-]*[[:space:]]' "$strings"; then
	echo "FAIL strings.txt: language lines above must be indented with a TAB, not spaces"; fail=1
fi
defined="$(grep -E '^[A-Z0-9_]+$' "$strings" | sort -u)"
used="$(grep -rhoE "PLUGIN_[A-Z0-9_]+" "$root/plugin" --include='*.pm' --include='*.html' --include='*.xml' | sort -u)"
missing="$(comm -13 <(echo "$defined") <(echo "$used") || true)"
if [[ -n "$missing" ]]; then
	echo "FAIL tokens used but not defined in strings.txt:"; echo "$missing" | sed 's/^/     /'; fail=1
else
	echo "ok   all PLUGIN_* tokens defined"
fi

exit $fail
