#!/bin/sh
# From the repository root, run.sh [plain bytes] [sweep|sample]
set -eu
probe=obj/heap_audit/stack_audit/measure_heap
size=${1:-4096}
failed=0
echo codec,direction,plain_bytes,refuse_at,calls,peak_bytes,prepared_bytes,live_bytes,outcome,status
for codec in zlib_stream stored gzip_stream deflate_stream zstd zstd_filtered zstd_prepared zstd_arena \
             zip_file bzip2 lzma lzma2 alone ppmd; do
    for direction in encode decode; do
        row=$("$probe" "$codec" "$direction" "$size" 0) || failed=1
        echo "$row"
        if [ "${2:-}" = sweep ] || [ "${2:-}" = sample ]; then
            calls=$(echo "$row" | cut -d, -f5)
            if [ "$2" = sample ] && [ "$calls" -gt 100 ]; then
                for i in 1 "$(((calls + 1) / 2))" "$calls"; do
                    "$probe" "$codec" "$direction" "$size" "$i" || failed=1
                done
                continue
            fi
            i=1
            while [ "$i" -le "$calls" ]; do
                "$probe" "$codec" "$direction" "$size" "$i" || failed=1
                i=$((i + 1))
            done
        fi
    done
done
exit "$failed"
