#!/bin/sh
# Compare every Linux GNAT 15 scenario, allowing for task scheduling.
set -eu
awk -F, '
    FNR == 1 { next }
    {
        gsub(/ /, "")
        key = $1 FS $2 FS $3 FS $4 FS $5
        if (NR == FNR) {
            expected[key] = $6
            count++
            next
        }
        if (NF != 16 || !(key in expected) || seen[key]++ || expected[key] != $6 ||
            $16 != 0 || $10 <= 0 || $10 > 131072 || $11 > 1048576 ||
            $13 > 65536 || $14 > 262144 || ($1 == "XZ_STREAM" && $14 > 196608) || $15 > 67108864 ||
            ($5 == "audit" && $3 > 1 && ($12 == 0 || $13 == 0 || $15 == 0))) {
            print "Worker regression", $0
            failed = 1
        }
        actual++
    }
    END {
        if (actual != count || count != 52) {
            print "Incomplete worker matrix", actual, count
            failed = 1
        }
        exit failed
    }
' docs/worker_usage.csv "$1"
