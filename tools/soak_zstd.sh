#!/bin/sh
# Use one seed per pair so failures reproduce with the individual target.
set -eu
runs=${1:-12500}
for seed in 74 917 31415 98765
do
    tools/bin/fuzz_zstd_roundtrip "$runs" "$seed"
    tools/bin/fuzz_zstd_mutation "$runs" "$seed"
done
