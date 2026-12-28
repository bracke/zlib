#!/bin/sh
# Rank individual compiler-reported frames. Dynamic sizes may be incomplete.
set -eu
set -- obj/release/stack_audit/*.su
test -f "$1" || { echo "Build the release stack audit first" >&2; exit 1; }
awk -F '\t' '{ sub(/^.*\//, "", $1); print $2 "\t" $3 "\t" $1 }' "$@" | LC_ALL=C sort -k1,1nr
