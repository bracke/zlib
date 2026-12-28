#!/bin/sh
# Optional differential test. Run at the repository root after building tools.
set -eu
work=$(mktemp -d)
echo "Zstandard test files in $work"
tool=tools/bin/zstd_file
cat src/*.adb > "$work/plain"
head -c 8192 src/zlib.ads > "$work/raw"
"$tool" train "$work/plain" "$work/trained"
zstd --train -q --maxdict=16384 src/zlib-*.ads -o "$work/reference"
for name in raw trained reference
do
    for mode in seekable single
    do
        file="$work/$name-$mode.zst"
        "$tool" "$mode" "$work/plain" "$file" "$work/$name"
        zstd -qd -D "$work/$name" "$file" -o "$file.out"
        cmp "$work/plain" "$file.out"
    done
    zstd -q -D "$work/$name" "$work/plain" -o "$work/$name.ref"
    "$tool" decode "$work/$name.ref" "$work/$name.copy" "$work/$name"
    cmp "$work/plain" "$work/$name.copy"
done
for level in -131072 -256 -3 0 1 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22
do
    file="$work/native-$level.zst"
    "$tool" level "$work/plain" "$file" "$level"
    zstd -qd "$file" -o "$file.out"
    cmp "$work/plain" "$file.out"
done
for flag in --fast=3 -1 -6 -12 -19 --no-check
do
    file="$work/ref-$flag.zst"
    zstd -q "$flag" "$work/plain" -o "$file"
    "$tool" decode "$file" "$file.out"
    cmp "$work/plain" "$file.out"
done
: > "$work/empty"
head -c 131072 /dev/zero > "$work/zeros"
head -c 131072 "$work/plain" > "$work/boundary"
# Exercise the streaming benchmark when it was built alongside zstd_file.
bench=tools/bin/zlib_bench_zstd
if test -x "$bench"; then
    zstd -qc --single-thread "$work/boundary" > "$work/boundary.zst"
    cat "$work/boundary.zst" "$work/boundary.zst" > "$work/pair.zst"
    cat "$work/boundary" "$work/boundary" > "$work/pair"
    for chunk in 1 7 4096 131072; do
        ZSTD_WINDOW_LOG=22 "$bench" decode 2 "$chunk" "$work/pair" "$work/pair.zst" > "$work/rates"
        awk -F, -v chunk="$chunk" '
            NR == 1 { next }
            NF != 7 || $2 != 262144 || $4 != chunk || $5 != 2 || $6 <= 0 || $7 != 22 { exit 1 }
            { seen[$1]++ }
            END { if (NR != 4 || !seen["CALLBACKS"] || !seen["WORKSPACE"] || !seen["FILTER"]) exit 1 }
        ' "$work/rates"
    done
    if "$bench" decode 1 4096 "$work/zeros" "$work/boundary.zst" > /dev/null 2>&1; then
        echo "stream benchmark accepted mismatched output" >&2
        exit 1
    fi
fi
# A narrow alphabet should still benefit from literal coding at maximum stride.
perl -e 'binmode STDOUT; srand 35; print chr(65 + int rand 16) for 1..131072' > "$work/narrow"
perl -e 'binmode STDOUT; srand 42; print chr(int rand 256) for 1..65536' > "$work/noise"
head -c 65535 "$work/narrow" > "$work/letters"
for first in noise letters
do
    second=letters
    if test "$first" = letters; then second=noise; fi
    cat "$work/$first" "$work/$second" > "$work/mixed-$first"
    "$tool" level "$work/mixed-$first" "$work/mixed-$first.zst" -131072
    test "$(wc -c < "$work/mixed-$first.zst")" -lt 100000
    zstd -qd "$work/mixed-$first.zst" -o "$work/mixed-$first.out"
    cmp "$work/mixed-$first" "$work/mixed-$first.out"
done
"$tool" level "$work/narrow" "$work/narrow.zst" -131072
test "$(wc -c < "$work/narrow.zst")" -lt 98304
zstd -qd "$work/narrow.zst" -o "$work/narrow.out"
cmp "$work/narrow" "$work/narrow.out"
# Switch from custom FSE tables to a single sequence and back within one frame.
cat "$work/boundary" > "$work/tables"
perl -e 'print "abcd" x 32768' >> "$work/tables"
tail -c 131072 "$work/plain" >> "$work/tables"
"$tool" level "$work/tables" "$work/tables.zst" 12
zstd -qd "$work/tables.zst" -o "$work/tables.out"
cmp "$work/tables" "$work/tables.out"
for input in empty zeros boundary plain
do
    file="$work/arena-$input.zst"
    "$tool" arena "$work/$input" "$file"
    zstd -qd "$file" -o "$file.out"
    cmp "$work/$input" "$file.out"
    file="$work/ws-$input.zst"
    "$tool" workspace "$work/$input" "$file"
    zstd -qd "$file" -o "$file.out"
    cmp "$work/$input" "$file.out"
done
cat "$work/ref--1.zst" "$work/ws-boundary.zst" > "$work/mixed.zst"
cat "$work/plain" "$work/boundary" > "$work/expected"
"$tool" decode "$work/mixed.zst" "$work/mixed.out"
cmp "$work/expected" "$work/mixed.out"
# Exercise every byte value across two full output blocks and a short tail.
perl -e 'binmode STDOUT; print pack("C*", 0..255) x 1024, pack("C*", 255, 0, 128)' > "$work/binary"
# Check the last file read on either side of the 32 KiB chunk boundary.
for size in 32767 32768 32769
do
    head -c "$size" "$work/binary" > "$work/chunk-$size"
    "$tool" level "$work/chunk-$size" "$work/chunk-$size.zst" 3
    zstd -qd "$work/chunk-$size.zst" -o "$work/chunk-$size.out"
    cmp "$work/chunk-$size" "$work/chunk-$size.out"
done
zstd -q "$work/binary" -o "$work/binary.zst"
for mode in decode parallel
do
    "$tool" "$mode" "$work/binary.zst" "$work/binary.$mode"
    cmp "$work/binary" "$work/binary.$mode"
done
# Repeat a large prefix across the wrap point with a non-block-aligned
# period. Both decoders must handle references straddling a previous run.
head -c 1000003 "$work/plain" > "$work/period"
for i in 1 2 3 4 5 6 7 8 9 10
do
    cat "$work/period" >> "$work/wrap"
done
for log in 17 20 21 22 23
do
    zstd -q --single-thread -6 --zstd=wlog=$log "$work/wrap" -o "$work/wrap-$log.zst"
    "$tool" decode "$work/wrap-$log.zst" "$work/wrap-$log.out"
    cmp "$work/wrap" "$work/wrap-$log.out"
    "$tool" level "$work/wrap" "$work/local-$log.zst" 10 "$log"
    zstd -qd "$work/local-$log.zst" -o "$work/local-$log.out"
    cmp "$work/wrap" "$work/local-$log.out"
    if test "$log" = 22
    then
        "$tool" level "$work/wrap" "$work/deep.zst" 12 "$log"
        zstd -qd "$work/deep.zst" -o "$work/deep.out"
        cmp "$work/wrap" "$work/deep.out"
    fi
done
# Four distinct 6 MiB frames fit in one expanded batch. The fifth
# exercises a partial batch with buffered input from the preceding read.
for part in 1 2 3 4 5
do
    perl -e 'binmode STDOUT; print chr($ARGV[0]) x (6 * 1048576)' "$part" > "$work/part"
    zstd -q -c "$work/part" >> "$work/batches.zst"
    cat "$work/part" >> "$work/batches.raw"
done
"$tool" workers "$work/batches.zst" "$work/batches.out" 4
cmp "$work/batches.raw" "$work/batches.out"
# A large window and changing field values produce many short matches
# against older history. Exercise queued copies and the final drain.
perl -e 'srand 32; for (1..360000) {printf "%08x field_%05d value_%06d\n", $_, rand 30000, rand 100000}' > "$work/log"
zstd -q --single-thread -19 --zstd=wlog=23 "$work/log" -o "$work/log.zst"
"$tool" decode "$work/log.zst" "$work/log.out"
cmp "$work/log" "$work/log.out"
for level in 10 12
do
    "$tool" level "$work/log" "$work/distant-$level.zst" "$level" 22
    zstd -qd "$work/distant-$level.zst" -o "$work/distant-$level.out"
    cmp "$work/log" "$work/distant-$level.out"
done
# Damage the end of the final compressed block, leaving the checksum
# intact. Stock may choose different block boundaries across releases.
for distance in 16 8207 16398 24589
do
    perl -0777 -e '
        binmode STDOUT;
        my $distance = shift;
        my $frame = <>;
        substr($frame, -$distance, 1) ^= chr(8);
        print $frame;
    ' "$distance" "$work/log.zst" > "$work/damaged"
    if zstd -qt "$work/damaged" 2>/dev/null
    then
        "$tool" decode "$work/damaged" "$work/recovered-$distance"
        cmp "$work/log" "$work/recovered-$distance"
    else
        if "$tool" decode "$work/damaged" "$work/recovered-$distance" >/dev/null
        then
            echo "accepted corrupt log at distance $distance" >&2
            exit 1
        fi
        test ! -e "$work/recovered-$distance"
    fi
done
# Exercise the speculative copy cutoffs with a frame larger than
# the circular history and a mixture of short and long references.
perl -e '
 binmode STDOUT;
 srand 19;
 my $first = join "", map {chr(int rand 256)} 1..3145728;
 print $first;
 my @lengths=(15,16,17,31,32,33,63,64,65);
 for my $i (1..180000) {
   print substr($first, int(rand(length($first)-80)), $lengths[$i%9]), pack("V",$i);
 }
' > "$work/records"
zstd -q --single-thread -6 --zstd=wlog=23 "$work/records" -o "$work/records.zst"
for mode in decode parallel
do
    "$tool" "$mode" "$work/records.zst" "$work/records-$mode"
    cmp "$work/records" "$work/records-$mode"
done
# The random prefix is followed by copies at both odd and even offsets.
# A fixed two-byte stride in both searches misses many of these copies.
for level in 10 11 12
do
    "$tool" level "$work/records" "$work/pairs-$level.zst" "$level" 22
    test "$(wc -c < "$work/pairs-$level.zst")" -lt 6500000
    zstd -qd "$work/pairs-$level.zst" -o "$work/pairs-$level.out"
    cmp "$work/records" "$work/pairs-$level.out"
done
# Grow beyond the compact binary index, then permute records from the
# first block. Rebuilding must retain those older matching positions.
perl -e '
    binmode STDOUT;
    my $state = 97;
    my $data = "";
    for (1..15 * 131072) {
        $state = ($state * 1664525 + 1013904223) % 4294967296;
        $data .= chr($state >> 26);
    }
    print $data;
    for (0..1023) { print substr($data, 128 * (($_ * 307) % 1024), 128) }
' > "$work/rebuild"
head -c 1966080 "$work/rebuild" > "$work/prefix"
for level in 10 11 12
do
    "$tool" level "$work/prefix" "$work/prefix-$level.zst" "$level" 22
    "$tool" level "$work/rebuild" "$work/rebuild-$level.zst" "$level" 22
    prefix_size=$(wc -c < "$work/prefix-$level.zst")
    test "$(wc -c < "$work/rebuild-$level.zst")" -lt "$((prefix_size + 5000))"
    zstd -qd "$work/rebuild-$level.zst" -o "$work/rebuild-$level.out"
    cmp "$work/rebuild" "$work/rebuild-$level.out"
done
# Vary the shared prefix around the first overlapping probe, the
# twelve-byte distant key and the 32-byte lazy lookahead cutoff.
# Reorder the original records to prevent whole-block matches.
perl -e '
    binmode STDOUT;
    srand 91;
    sub letters { join "", map { chr(64 + int rand 64) } 1..$_[0] }
    my @records = map { letters(128) } 1..1024;
    print @records;
    my @lengths = (8, 9, 10, 11, 12, 13, 31, 32, 33);
    for my $i (0..$#records) {
        my $n = $lengths[$i % @lengths];
        print substr($records[$i], 0, $n), "!", letters(127 - $n);
    }
    for (0..1023) { print $records[($_ * 307) % 1024] }
' > "$work/shared"
for level in 10 11 12
do
    "$tool" level "$work/shared" "$work/shared-$level.zst" "$level" 22
    zstd -qd "$work/shared-$level.zst" -o "$work/shared-$level.out"
    cmp "$work/shared" "$work/shared-$level.out"
done
# Keep both copies inside one block. The repeated field name creates
# a dense local chain. Vary the gap to avoid a single repeat offset.
perl -e '
    binmode STDOUT;
    srand 97;
    my @rows = map { "prefix-field" . join("", map { chr(64 + int rand 64) } 1..52) } 1..960;
    print @rows;
    for (0..959) { print chr(1 + $_ % 59) x (1 + $_ % 5), $rows[($_ * 307) % 960] }
    print "prefix-field", "xyz";
' > "$work/local"
for level in 10 11 12
do
    "$tool" level "$work/local" "$work/local-$level.zst" "$level" 22
    zstd -qd "$work/local-$level.zst" -o "$work/local-$level.out"
    cmp "$work/local" "$work/local-$level.out"
done
# Begin with a small frame to force a mixed-size dispatch. Verify ordering.
for part in narrow boundary noise plain mixed-noise letters
do
    zstd -q -c "$work/$part" >> "$work/mixed-batch.zst"
    cat "$work/$part" >> "$work/mixed-batch.raw"
done
"$tool" workers "$work/mixed-batch.zst" "$work/mixed-batch.out" 8
cmp "$work/mixed-batch.raw" "$work/mixed-batch.out"
perl tools/check_zstd_seekable.pl "$work" "$tool"
# Structural errors, truncated bodies and an invalid content checksum.
printf '\050\265\057\375\000\000\013\040\000\101' > "$work/over-window"
printf '\050\265\057\375\000\000\007\000\000' > "$work/reserved"
printf '\050\265\057\375\000\000\011\000\000' > "$work/short"
printf '\050\265\057\375\004\000\011\000\000\101\000\000\000\000' > "$work/checksum"
printf '\050\265\057\375\000\000\155\000\000\050VWXYZ\001\124\005\003\000\000\010' > "$work/extra"
for name in over-window reserved short checksum extra
do
    if zstd -qt "$work/$name" 2>/dev/null || "$tool" decode "$work/$name" "$work/$name.out" >/dev/null
    then
        echo "accepted corrupt $name" >&2
        exit 1
    fi
    test ! -e "$work/$name.out"
done
echo "Zstandard interoperability checks passed"
