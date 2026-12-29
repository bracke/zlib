#!/bin/sh
# Usage: sh tools/heap_audit/matrix.sh workers|bench [absolute probe path]
# Optional BASE_PROBE and BASE_CSV use absolute paths. The old release
# lacks standalone LZMA. Alternate the first probe to reduce timing bias.
set -eu
probe=${2:-"$PWD/obj/heap_audit/stack_audit/measure_workers"}
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cd "$dir"
header=method,corpus,workers,bytes,action,status,encoded,encode_s,decode_s,caller,caller_secondary
header=$header,tasks,worker,worker_secondary,peak,live
echo "$header"
case "$1" in
workers)
    for codec in raw lz4_frame bzip2_stream xz_stream zstd pk seven; do
        for width in 1 2 16; do
            size=$((65536 * width + 13))
            case "$codec" in pk|seven) size=4096 ;; esac
            "$probe" "$codec" binary_v1 "$width" "$size" audit
        done
        case "$codec" in
            pk) target=output.zip ;;
            seven) target=output.7z ;;
            *) target="" ;;
        esac
        if [ -n "$target" ]; then
            cp "$target" previous
            : > list
            find . -print | sort > list
        fi
        "$probe" "$codec" text 2 131085 setup
        "$probe" "$codec" text 2 131085 worker
        case "$codec" in
            pk|seven)
                cmp previous "$target"
                find . -print | sort | cmp list - ;;
            zstd) ;;
            *)
                for action in slow cancel delivery; do
                    "$probe" "$codec" text 2 131085 "$action"
                done ;;
        esac
    done
    # Give the first worker a full random block and the second just 13 bytes.
    # The decode comparison catches publication in completion order.
    "$probe" raw random 2 32781 audit
    for codec in lz4_frame bzip2_stream xz_stream zstd; do
        "$probe" "$codec" random 2 65549 audit
    done ;;
bench)
    if [ -n "${BASE_PROBE:-}" ]; then
        echo "$header" > "${BASE_CSV:?set BASE_CSV for baseline measurements}"
    fi
    turn=0
    for codec in wrapped gz raw lz4_frame brotli_stream bzip2_stream xz_stream zstd alone; do
        widths=1
        case "$codec" in raw|lz4_frame|bzip2_stream|xz_stream|zstd) widths="1 2" ;; esac
        for width in $widths; do
            for corpus in text repeated random binary_v1; do
                for action in audit time time time; do
                    set -- "$codec" "$corpus" "$width" 131085 "$action"
                    if [ -z "${BASE_PROBE:-}" ] || [ "$codec" = alone ]; then
                        "$probe" "$@"
                    elif [ "$turn" = 0 ]; then
                        "$BASE_PROBE" "$@" >> "$BASE_CSV"
                        "$probe" "$@"
                        turn=1
                    else
                        "$probe" "$@"
                        "$BASE_PROBE" "$@" >> "$BASE_CSV"
                        turn=0
                    fi
                done
            done
        done
    done ;;
*) exit 2 ;;
esac
