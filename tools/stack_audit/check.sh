#!/bin/sh
# Check the release probe matrix from run.sh. These thresholds apply to
# these fixtures and the GNAT 15 Linux build, not arbitrary codec calls.
set -eu
awk -F, '
    NR == 1 { next }
    {
        key = $1 FS $2 FS $3 FS $4
        if (NF != 6 || seen[key]++ || $5 <= 0 || $5 >= 131072 || $6 < 0 ||
            ($1 ~ /_(FILTER|CHUNKED|ARENA|ARENA_EXACT)$/ && $6 != 0) ||
            ($1 ~ /_(INTO|CALLBACK|RESUMABLE)$/ && $6 > 1024) ||
            ($1 == "INFLATE_ONE" && $6 > $3 + 32768)) {
            print "Unexpected stack measurement", $0
            failed = 1
        }
    }
    END {
        if (NR != 83) {
            print "Expected 82 measurements, got", NR - 1
            failed = 1
        }
        exit failed
    }
' "$1"
