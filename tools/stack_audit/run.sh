#!/bin/sh
# Run from the repository root. The binder also prints its report on stderr.
set -eu
probe=obj/audit/stack_audit/measure_stack
echo operation,pattern,plain_bytes,zstd_level,task_stack_bytes,secondary_stack_bytes
for size in 65536 1048576; do
    for op in idle alone_encode alone_decode deflate_one deflate_store inflate_one gzip_one gunzip_one raw_one \
              deflate_filter inflate_filter deflate_chunked inflate_chunked \
              zstd_one unzstd_one zstd_callback unzstd_callback zstd_resumable unzstd_resumable \
              zstd_into unzstd_into zstd_arena unzstd_arena; do
        "$probe" "$op" "$size"
    done
done
for level in 1 10 19 22; do
    for op in zstd_one zstd_into zstd_resumable unzstd_resumable; do
        "$probe" "$op" 1048576 "$level"
    done
done
for op in deflate_filter deflate_chunked inflate_chunked; do
    "$probe" "$op" 65536 3 six_bit
done
for op in deflate_one inflate_one deflate_filter inflate_filter deflate_chunked inflate_chunked zstd_one unzstd_one \
          zstd_callback unzstd_callback zstd_resumable unzstd_resumable zstd_into unzstd_into; do
    "$probe" "$op" 1048576 3 six_bit
done
# Use a normal Huffman-coded frame and exactly enough destination space.
for size in 65536 131071 131072; do
    "$probe" unzstd_arena_exact "$size" 3 six_bit
done
