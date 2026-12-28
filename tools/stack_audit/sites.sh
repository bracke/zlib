#!/bin/sh
# Recover inlined dynamic allocations that GCC omits from .ci object lists.
# Run from the repository root after the release build in docs/STACK_USAGE.md.
set -eu
dir=${1:-obj/release/stack_sites}
set -- "$dir"/*.ci "$dir"/*.optimized
test -f "$1" || { echo "Missing call graphs in $dir" >&2; exit 1; }
LC_ALL=C awk '
    /bytes \(dynamic\)/ && /0 dynamic objects/ {
        split($0, parts, "\"")
        symbol = parts[2]
        sub(/^.*:/, "", symbol)
        split(parts[4], label, /\\n/)
        title[symbol] = label[1]
        next
    }
    /^;; Function / {
        symbol = $4
        gsub(/[(),]/, "", symbol)
        next
    }
    /builtin_alloca/ && (symbol in title) {
        location = $1
        sub(/^.*\//, "", location)
        sub(/\]$/, "", location)
        name = $0
        sub(/^.*\] /, "", name)
        sub(/[. ].*/, "", name)
        if (name ~ /^_[0-9]+$/) name = "(generated)"
        print title[symbol] "\t" location "\t" name
        found[symbol]++
    }
    END {
        if (length(title) == 0) exit 1
        for (symbol in title)
            if (!found[symbol]) {
                print "Missing optimized allocation for " symbol > "/dev/stderr"
                exit 1
            }
    }
' "$@"
