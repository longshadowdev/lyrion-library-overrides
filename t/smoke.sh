#!/usr/bin/env bash
# Plugin-specific smoke checks, run by scripts/smoke-test.sh against a live dev
# server with t/music scanned. See t/smoke.pl.
set -euo pipefail

export LMS_DIR="${LMS_DIR:-$("$(dirname "$0")/../scripts/lms-checkout.sh")}"
exec perl "$(dirname "$0")/smoke.pl"
