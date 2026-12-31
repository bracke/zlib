# Benchmarks

The benchmark tools are intended to compare deterministic zlib/gzip/raw Deflate
output across stored, fixed, dynamic, and Auto policies. They are smoke and
regression aids, not a promise of zlib-equivalent output or ratio.
Compression and inflate tools report the last run, aggregate throughput, and
repeat-aware minimum, maximum, and average byte counts so local before/after
comparisons can separate deterministic output size from timing variance.

## XZ encoder and indexed decoder

`XZ_Optimize` times trial encodes on up to 64 KiB. Record the sample,
throughput target, workspace budget and selected chain when comparing runs.
Include Exhaustive, Trial_Interval and Trial_Budget when timing a push
session with Target_Rate. Report wall time including trial encodes. The
feedback loop measures worker time separately. For single-block scaling
vary Workers and distinguish the first call from workspace reuse. Linux ARM64
uses NEON match comparison and checks hardware CRC32 availability at runtime.
Set `ZLIB_ZSTD_PORTABLE=true` when building a scalar comparison.

The XZ encoder tracks four repeat distances and carries dictionary history
across LZMA2 chunks. Levels 7–9 use a bounded price-based parser. The default
keeps 64 KiB of history and uses level 3. The 7z writer retains its own parser.

### XZ range decoding, match comparison and checksums

On Linux x86-64 the build selects a match comparison at runtime from the
baseline, AVX2 and AVX-512 variants. CRC32 and CRC64 use carryless
multiplication on processors with PCLMULQDQ for inputs of at least 128 bytes.
Other builds use the portable code. The comparison below also includes the
specialized LZMA2 range decoder. It measures the combined effect.

The baseline was the local release build immediately before these changes.
Both builds used GNAT 15.2 on Linux x86-64. The paired file benchmark on CPU 2
used level 3, a 64 KiB dictionary, one worker and five alternating runs per
build. Values are median MiB/s including process startup and I/O. Both decoders
read identical streams. All three encoded files were byte-identical.
The inputs match the Ada, guides and tool files in the paired copying
benchmark below. Use its commands with the saved baseline and these same files.

| Input | Plain bytes | XZ bytes | Earlier encode | Current encode | Earlier decode | Current decode |
|---|---:|---:|---:|---:|---:|---:|
| Ada | 2,345,936 | 450,136 | 10.721 | 12.397 | 17.602 | 19.968 |
| Guides | 643,188 | 223,652 | 6.210 | 7.346 | 9.512 | 10.489 |
| Tool | 10,292,608 | 3,687,508 | 5.822 | 6.736 | 10.909 | 12.737 |

Encoding was faster in 3 of 3 cases and decoding in 3 of 3. The host was
busy. An earlier five-run pass also favored the new code in 3 of 3 cases
in each direction, but executable decoding measured 9.478 and 9.615 MiB/s.
Treat the size of the speedup as noisy.

For a separate size comparison, the binary-tree mode on the first 256 KiB
of the Ada input changed level 7 from 46,712 to 46,700 bytes. Levels 8 and
9 stayed at 46,092 and 45,768 bytes. Stock XZ decoded all three outputs.
These are single encodes for size only.

### XZ levels against XZ Utils

GNAT 15.2 release on Linux x86-64, CPU 2. Each row compares the same
numeric level on the first 256 KiB of the concatenated Ada bodies. The
native encoder uses a 64 KiB dictionary, hash chains and CRC32. XZ Utils
5.4.5 uses its stock single-thread preset. The two encoders have different
search settings and dictionary sizes. Ratios are encoded bytes divided by
input bytes. Throughput is plain MiB/s, the median of five processes per
direction with alternating order, startup and file I/O included. Each
decoder reads its own encoder's file. The first run also cross-decodes
each file and checks the result.

| Level | Ada bytes | xz bytes | Ada ratio | xz ratio | Ada encode | xz encode | Ada decode | xz decode |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 73,048 | 49,824 | 27.87% | 19.01% | 21.543 | 15.443 | 24.547 | 44.646 |
| 2 | 61,372 | 47,828 | 23.41% | 18.24% | 20.856 | 12.116 | 25.671 | 50.554 |
| 3 | 57,508 | 46,976 | 21.94% | 17.92% | 18.637 | 4.537 | 20.845 | 20.945 |
| 4 | 53,028 | 46,084 | 20.23% | 17.58% | 5.852 | 1.733 | 10.237 | 15.106 |
| 5 | 51,396 | 43,072 | 19.61% | 16.43% | 5.277 | 1.105 | 10.036 | 14.988 |
| 6 | 50,220 | 42,204 | 19.16% | 16.10% | 4.701 | 0.960 | 10.904 | 19.225 |
| 7 | 50,132 | 42,204 | 19.12% | 16.10% | 0.502 | 0.836 | 10.038 | 19.056 |
| 8 | 48,732 | 42,204 | 18.59% | 16.10% | 0.443 | 0.853 | 10.894 | 15.311 |
| 9 | 47,968 | 42,204 | 18.30% | 16.10% | 0.334 | 0.858 | 10.507 | 17.462 |

Ada encoded faster in 6 of 9 cases, decoded faster in 0 of 9 and produced
a smaller file in 0 of 9. These short runs were noisy on a busy host.
Use larger representative files to choose a level for an application.
The x86-64 release binary used 128-bit vector XOR for long match comparisons
and for mixing CRC32 and CRC64 before slicing by 16.

```sh
(cd tools && alr build --profiles='*=release' -- codec_interop_check.adb)
export LC_ALL=C
unset XZ_BASELINE
cat src/*.adb | head -c 262144 > /tmp/xz-ada-sample
for level in 1 2 3 4 5 6 7 8 9; do
    XZ_BENCH_LEVEL=$level XZ_BENCH_RUNS=5 taskset -c 2 ./tools/bin/benchmark_driver xz /tmp/xz-ada-sample
done
```

### Full-chunk parsing

One size-only run of the GNAT 15.2 release tool on the same 256 KiB Ada
sample produced 47,968 bytes with `--xz-encode`, 45,768 with `--xz-tree`
and 45,712 with `--xz-extreme`. Each command used level 9 and one worker.
The first two used a 64 KiB dictionary and CRC32. Extreme used a 96 KiB
dictionary, adaptive properties, CRC64 and both optional header sizes.
These results compare the combined settings. XZ Utils 5.4.5 decoded all
three to the original bytes. No timings were recorded.

### Pricing shorter matches

After retaining multiple match candidates, binary-tree output shrank in
3 of 3 cases compared with the earlier tree sizes below. Against the default
chain it produced smaller files in 3 of 3 and encoded faster in 1 of 3.
The same 256 KiB Ada sample, 64 KiB dictionary, CRC32 and GNAT 15.2 release
build were used throughout. Each row gives the median and range from five
alternating single-worker file runs on CPU 2. Timings on this busy host
overlapped. Stock XZ decoded each file and its output matched the input.
Decoding was untimed.

| Level | Tree bytes | Chain encode MiB/s | Tree encode MiB/s |
|---|---:|---:|---:|
| 7 | 46,712 | 0.458 (0.351–0.532) | 0.336 (0.282–0.338) |
| 8 | 46,092 | 0.382 (0.311–0.405) | 0.323 (0.236–0.347) |
| 9 | 45,768 | 0.302 (0.293–0.524) | 0.336 (0.315–0.516) |

### Binary-tree search and extended lookahead

On the first 256 KiB of the Ada input described below, tree search reduced
size in 3 of 3 cases. Encoding was faster in 1 of 3. Use the same release
`codec_interop_check` executable with `--xz-encode` for hash chains and
`--xz-tree` for binary trees, followed by input path, fresh output path
and level. Both used a 64 KiB dictionary, default contexts and CRC32.
XZ Utils verified each output. No decode timings were taken for this pair.

| Level | Chain bytes | Tree bytes | Chain encode MiB/s | Tree encode MiB/s |
|---|---:|---:|---:|---:|
| 7 | 50,132 | 47,280 | 0.501 | 0.352 |
| 8 | 48,732 | 46,704 | 0.398 | 0.371 |
| 9 | 47,968 | 46,432 | 0.328 | 0.364 |

These are medians of five alternating single-worker processes on CPU 2,
GNAT 15.2 release, Linux x86-64, including file I/O. Host performance
varied considerably. Level 9 tree rates ranged from 0.249 to 0.393 MiB/s,
overlapping the 0.295 to 0.334 MiB/s range for hash chains.

After adding tuning and the fixed coding buffer, a second level 3 check
against `7c5679f` using the same inputs and five-run method below preserved
all three compressed images. Encoding was faster in 3 of 3 cases and
indexed decoding in 3 of 3. The host was noisy, especially for executable
decoding, where the new build ranged from 12.38 to 31.76 MiB/s.

| Input | Old encode | New encode | Old decode | New decode |
|---|---:|---:|---:|---:|
| Ada | 10.33 | 12.96 | 15.67 | 19.71 |
| Guides | 6.45 | 7.28 | 9.37 | 11.50 |
| Tool | 6.01 | 6.79 | 22.07 | 27.89 |

### Paired throughput after reducing XZ copying and repeated work

The encoder appends compressed chunks directly to the output, inlines the
hash and reuses match prices within each level 7–9 lookahead. The decoder
reads chunk payloads in slices and masks position bits. Both paths use
byte tables for the CRC32 and CRC64 block checks.

The baseline used the codec sources in `7c5679f`. Both Linux x86-64 GNAT
15.2 release builds ran on CPU 2 in alternating order. Each rate is the
median of five single-worker processes in MiB/s, including startup and file
I/O. Level 3 used a 64 KiB dictionary. Both indexed decoders read the same
baseline streams. Every timed encode matched the baseline byte for byte
and XZ Utils decoded each stream. Inputs were concatenated Ada bodies,
Markdown guides and the baseline release executable.

| Input | Plain bytes | XZ bytes | Old encode | New encode | Old decode | New decode |
|---|---:|---:|---:|---:|---:|---:|
| Ada | 2,345,936 | 450,136 | 23.82 | 34.30 | 33.91 | 46.47 |
| Guides | 643,188 | 223,652 | 16.79 | 22.13 | 21.32 | 25.91 |
| Tool | 10,292,608 | 3,687,508 | 16.51 | 21.25 | 23.78 | 29.68 |

Encoding was faster in 3 of 3 cases and decoding in 3 of 3. Short file
runs vary with system load. For example, the new guide encoding rate
ranged from 20.06 to 23.79 MiB/s. Compare rates within this run.

On the first 256 KiB of the same Ada input, encoding was faster in 3 of 3
high-effort cases under the same conditions. The encoded sizes again matched.

| Level | XZ bytes | Old encode | New encode |
|---|---:|---:|---:|
| 7 | 50,132 | 0.96 | 1.53 |
| 8 | 48,732 | 0.74 | 1.22 |
| 9 | 47,968 | 0.56 | 0.95 |

To repeat, save the baseline release `codec_interop_check` outside the build
tree before building the new version. Paired mode uses the saved executable
as the binary input and fails on any change to the compressed bytes.
Pass file paths to select a custom corpus. The driver concatenates them in
argument order.

```sh
(cd tools && alr build --profiles='*=release' -- codec_interop_check.adb)
export XZ_BASELINE=/path/to/saved/codec_interop_check XZ_BENCH_RUNS=5
taskset -c 2 ./tools/bin/benchmark_driver xz
cat src/*.adb | head -c 262144 > /tmp/xz-ada-sample
for level in 7 8 9; do
    XZ_BENCH_LEVEL=$level taskset -c 2 ./tools/bin/benchmark_driver xz /tmp/xz-ada-sample
done
unset XZ_BASELINE XZ_BENCH_RUNS
```

### Dictionary continuity and decoder changes

Compared with `88946c4`, the level 3 writer reduced all three test files.
The Linux x86-64 GNAT 15 release executables ran on CPU 2 in alternating
order. Each figure is the median of three single-worker processes including
file I/O. Both decoders read identical baseline streams. Stock XZ verified
each new stream. The inputs were concatenated Ada bodies (2,344,969 bytes),
Markdown guides (632,959 bytes) and the old release tool (10,311,512 bytes).

| Input | Old bytes | New bytes | Old encode MiB/s | New encode MiB/s | Old decode MiB/s | New decode MiB/s |
|---|---:|---:|---:|---:|---:|---:|
| Ada | 478,124 | 449,808 | 7.44 | 7.20 | 10.35 | 9.68 |
| Guides | 229,760 | 218,980 | 4.72 | 4.08 | 4.97 | 4.87 |
| Tool | 3,919,348 | 3,682,320 | 4.97 | 4.47 | 6.78 | 7.33 |

Encoding was faster in 0 of 3 cases and decoding in 1 of 3. Concurrent
builds made timings noisy. An earlier pass had faster decoding in 2 of 3.
On the same Ada input levels 7 and 9 produced 385,076 and 367,124 bytes.

### Earlier paired XZ measurements through 88946c4

Linux x86-64, Ryzen 7 7840U, GNAT 15.2 release builds, CPU 2, three timed
processes per input and revision. The first revision alternated by run.
Each `measure_workers` invocation used one worker, `Process_Stream` with
64 KiB blocks, 131,085 plain bytes and a byte-for-byte round trip.
The baseline is the encoder in `9df120d`. Values are medians in MiB/s.
The host also ran validation jobs. Small decode differences can be noise.

| Input | Old bytes | New bytes | Old encode | New encode | Old decode | New decode |
|---|---:|---:|---:|---:|---:|---:|
| Binary counters | 21,780 | 11,496 | 0.217 | 28.614 | 20.495 | 21.625 |
| Pseudorandom bytes | 131,288 | 131,192 | 0.798 | 11.061 | 83.418 | 86.864 |
| Repeated byte | 1,172 | 272 | 0.078 | 66.815 | 90.054 | 101.895 |
| Repeated sentence | 2,896 | 396 | 0.089 | 67.362 | 84.551 | 109.445 |

Encoding was faster in 4 of 4 cases. Decoding the new streams was faster
in 4 of 4 cases in this run. The sequential decoder is unchanged.
To repeat an individual observation after [building the probes](HEAP_USAGE.md),
run `taskset -c 2 obj/heap_audit/stack_audit/measure_workers xz_stream text 1 131085 time`.
The other corpus names are `binary_v1`, `random` and `repeated`.

### File comparison

The [file results](xz_comparison.csv) cover the concatenated Ada bodies
in `src`, the Markdown files in `docs` at measurement time and the release
`codec_interop_check` executable. These inputs change with the checkout
and build. The Linux release run used CPU 2, three repetitions, one worker
and level 3 for each encoder. Levels are specific to each implementation.
Ada XZ used a 64 KiB dictionary and a single indexed block. XZ Utils 5.4.5
used its preset 3 dictionary. Both Ada Zstandard and the Zstandard 1.5.5 CLI
used level 3. Timings include startup and file I/O. Every output was checked
against the original bytes and cross-decoded by the other implementation.

| Ada source, 2,344,988 bytes | Encoded bytes | Encode MiB/s | Decode MiB/s |
|---|---:|---:|---:|
| Ada XZ | 449,804 | 7.492 | 12.785 |
| XZ Utils | 345,944 | 3.181 | 42.223 |
| Ada Zstandard | 431,219 | 27.425 | 118.115 |
| Zstandard CLI | 428,118 | 37.130 | 88.943 |

Ada XZ encoded faster than stock XZ in 3 of 3 cases and decoded faster in
0 of 3. Stock XZ produced smaller files in all three. Ada Zstandard was
faster than Ada XZ in 3 of 3 cases for encoding and 3 of 3 for decoding.
Ada XZ produced a smaller file than Ada Zstandard only for the executable.
The measurements include background load and the codecs use different APIs.
They do not measure scaling with worker count.

```sh
(cd tools && alr build --profiles='*=release' -- codec_interop_check.adb zstd_file.adb)
taskset -c 2 ./tools/bin/benchmark_driver xz
```

Pass file paths to concatenate a custom corpus of up to 256 MiB.
Set `XZ_BENCH_RUNS` to a positive odd number to change the repetition count.

## Cross-codec matrix

Build the standalone audit and release tools from the repository root with
`alr exec -- gprbuild -P tools/drivers/drivers.gpr`.

This earlier comparison predates the XZ encoder changes above.

The [56 measurements](codec_benchmarks.csv) cover 131,085 bytes per case,
three timed processes and a separate instrumented encode per case.
Throughput is plain MiB/s. The CSV gives minimum, median and maximum by
direction, encoded bytes, encoded/input ratio and peak live GNAT heap
bytes during encoding. It also gives baseline medians for the 52 cases
available before the standalone writer. All runs decode and compare every
byte. Timers include the API call, transfer into preallocated output and
task creation by the codec. They exclude fixture generation, the comparison
and the probe's outer task creation. GNAT allocation hooks remain linked
during timing with tracking disabled.

Linux x86-64, Ryzen 7 7840U, GNAT 15.2, release dependencies and tools
with the probe compiled at `-O3`. Both versions used CPUs 2 and 3.
The runner alternated the first version for each pair. The candidate had
higher median encode throughput in 26 of 52 cases and higher median decode
throughput in 27 of 52. This host was busy with builds and proofs. Timing
spread was substantial, especially for short calls. These counts establish
a baseline and do not support a speedup claim.

The four inputs are a repeated English sentence, a repeated byte, the high
byte of a deterministic 32-bit linear congruential generator seeded with 1,
and `BINARY_V1`, little-endian 32-bit counters starting at zero truncated
to the requested size. See [the generator](../tools/heap_audit/measure_workers.adb).
Wrapped zlib and gzip use one-shot Auto. Raw Deflate uses Auto with
32 KiB jobs. Independent LZ4, Brotli (window log 16), BZip2 and XZ use
`Process_Stream` with 64 KiB encoder blocks. Zstandard uses level 3 and
a 64 KiB parallel frame size. LZMA-alone uses the known-size array writer.
Two-worker rows apply to independent compression jobs. Only Zstandard
also requests parallel decoding.

| BINARY_V1, one worker | Encoded bytes | Encode MiB/s | Decode MiB/s | Peak encode heap |
| --- | ---: | ---: | ---: | ---: |
| zlib | 45,371 | 2.810 | 51.127 | 2,135,504 |
| gzip | 45,383 | 4.072 | 19.425 | 2,135,504 |
| Raw Deflate | 45,463 | 3.626 | 15.287 | 2,316,304 |
| Zstandard | 80,569 | 83.773 | 163.644 | 2,888,224 |
| LZ4 | 131,120 | 50.394 | 72.579 | 327,696 |
| Brotli | 131,095 | 22.089 | 135.412 | 740,416 |
| XZ | 21,780 | 0.103 | 13.623 | 2,083,196 |
| BZip2 | 10,047 | 3.644 | 12.392 | 1,683,176 |
| LZMA-alone | 10,442 | 20.051 | 12.714 | 258,388 |

Run from the root on Linux. Adjust CPU affinity for the host. The audit
project builds separately from the command-line tools.

```sh
set -e
(cd tools && alr build --profiles='*=release' && alr exec -- gprbuild -P heap_audit/heap.gpr -p)
taskset -c 2,3 ./tools/bin/audit_driver matrix bench "$PWD/obj/heap_audit/measure_workers" \
  > /tmp/codec-runs.csv 2> /tmp/codec-tasks.log
./tools/bin/audit_driver summarize /tmp/codec-runs.csv > /tmp/codec-summary.csv
```

For paired runs, set `BASE_PROBE` to an absolute path to the previous
probe and `BASE_CSV` to an absolute output path. Supply that CSV as the
second argument to the summarizer. This mode omits LZMA-alone on the
older build. The separate [worker matrix](HEAP_USAGE.md#worker-batches)
also covers ZIP and 7z file jobs.

## Match-search baseline

Levels 4 through 7 use conservative lazy LZ77 matching, and levels 8 and 9 use
bounded block-local optimal parsing over the configured match candidates. Levels
2 and 3 remain greedy, level 1 remains fixed-Huffman, and level 0 remains
stored. Benchmark comparisons should therefore record the compression level and
mode alongside the input fixture.

Match search is bounded and block-local. It may improve compression ratio on
common repeated data, but it is not a whole-stream optimizer and it is not
expected to match external zlib byte output. Equal-length matches prefer lower
Deflate distance-extra-bit cost, then shorter absolute distance, so distance
distribution can affect high-level ratio. Lazy levels may also defer one byte
for an equal-length next match when the lower distance cost pays for the extra
literal. Flush-heavy streaming benchmarks should be interpreted separately
because `Sync_Flush`, `Full_Flush`, and `Finish` finalize the current block and
stop lazy lookahead at the boundary.

The `ratio` field describes the last measured run. The `avg ratio` field is
computed from aggregate bytes across all repeats; for deterministic compression
runs these should normally match, while inflate runs use the compressed input
bytes over decoded output bytes.

`tools/bin/zlib_bench_matrix` provides a compact CSV benchmark sweep over the
three deterministic synthetic payload families, zlib/gzip/raw wrappers, and
levels 0, 1, 6, and 9. Use it for quick local before/after comparisons before
choosing more focused single-case benchmark commands. Matrix rows include
last-run ratio, aggregate ratio, minimum/maximum/average compressed bytes, and
percentage saved relative to the input size.

Levels 8 and 9 also build the lazy parse with the same probe limit for each
dynamic block and keep whichever scores smaller, so they are never larger than
that lazy parse. Each block is tokenized once: the scorer and the emitter share
the tokens.

### Reference run (2026-12-22)

`tools/bin/zlib_bench_matrix`, zlib wrapper, 1 MiB per pattern, elapsed time
for three repeats, Linux x86-64, `alr build` development profile. Other work
was running on the machine, so treat the times as relative; the byte counts
are deterministic. "Before" is the build that tokenized each block three times
(once to score it, twice to emit it); output bytes are identical.

| Pattern | Level | Bytes | Before | After |
|---|---|---|---|---|
| random-ish | 6 | 9,595 | 1.11 s | 0.64 s |
| random-ish | 9 | 9,595 | 16.5 s | 5.4 s |
| repeated | 6 | 1,831 | 0.78 s | 0.53 s |
| repeated | 9 | 1,831 | 18.4 s | 5.2 s |
| text-like | 6 | 5,287 | 0.99 s | 0.58 s |
| text-like | 9 | 5,287 | 18.5 s | 6.9 s |

On these synthetic payloads level 9 gives the same size as level 6. On real
files it is smaller (500 KB of Ada source: 67,965 bytes against 69,752) and
costs more time (about 1.0 s against 0.04 s), because levels 8 and 9 search
the match chain at every position.

## Release benchmark smoke

Before publishing benchmark numbers, run the normal release commands first:

```sh
alr build
alr exec -- gprbuild -P zlib.gpr
cd tests && alr exec -- gprbuild -P tests.gpr
cd tests && ./bin/tests
(cd tools && alr build)
./tools/bin/smoke_test
tools/bin/check_all
```

## Zstandard

The optimized matcher checks up to two eight-byte words and uses the
first differing bit to locate the first unequal byte. Longer matches
can use wide loads. On Linux x86-64 GNAT builds the long match
comparison selects default, AVX2 or AVX-512 code at runtime. Other targets use
compiler vectorization, including the 128-bit path on AArch64. Compare
with `Use_SIMD => False` when measuring match performance.

Fast search probes two adjacent eight-byte keys at a time. Pairs
start three bytes apart at levels 1 and 2. Negative levels set a minimum
gap of two plus the absolute level. Negative levels also skip the extra hash update two
bytes into a match. For long literal runs the gap grows
by one every 32 bytes up to 64, subject to that minimum. Double-fast
search uses separate short and long keys. Its stride starts at one and
increases every 64 unmatched bytes up to 32. Both searches can extend
matches backwards to recover skipped literals. The automatic strategies
use these table sizes with 32-bit positions.

| Level | Five-byte table | Eight-byte table |
| --- | ---: | ---: |
| Negative | — | 32 KiB |
| 1 | — | 128 KiB |
| 2 | — | 256 KiB |
| 0, 3 | 128 KiB | 256 KiB |
| 4 | 512 KiB | 512 KiB |

Greedy and lazy searches store one link per indexed position. Binary-tree
and optimal searches use two links. At 262,144 positions with 32-bit links,
these arrays occupy 1 or 2 MiB respectively. A prepared workspace reserves
the largest layout so it can switch strategies without reallocating.
The encoder selects a specialized search loop for each layout once per
block. Fast search uses fixed table sizes for each level group. The
matcher checks the backing slice once and keeps hash keys within that
slice. A short match can use the first differing byte of the word
already loaded by the lookup.

With no cancellation callback, greedy and lazy
search normally build the block's hash chains in input order before
parsing. The row matcher described below inserts positions as it scans.
Each link points to the previous head for that position, so a search
can only visit earlier bytes. Lazy search reuses a winning lookahead
when it moves forward one byte. With a cancellation callback the encoder
inserts positions as it goes to preserve the polling interval.
At levels 5 through 15 the first indexed block determines the local
hash width. A zero byte in the first 4 KiB selects four-byte prefixes.
Other inputs use five-byte prefixes where a full word is available.
With prebuilt chains, level 5 examines up to four links for four-byte
keys and eight for five-byte keys. It commits the current match without
lazy lookahead. A cancellation callback retains the incremental
eight-link search. The final seven bytes use the general search loop.
With prebuilt chains, lazy search at levels 6 through 10 examines up to
4, 8, 10, 20 and 64 links for four-byte keys and 10, 16, 24, 32 and 64
for five-byte keys, subject to the large-window limits below.
Search stops after two misses, or one miss at levels
5 through 8 with four-byte keys. During long literal runs
it probes alternate positions and extends successful matches backwards.
This trades some compression ratio for lower search time.
A one-byte extension can lose to a nearby match if the larger offset
costs about five more bits. Levels 11 and 12 normally probe every
position in a literal run and check up to 64 and 96 links respectively. Explicit
tree searches at 11 and 12 visit up to 10 and 14 nodes. Tree searches
at levels 12 through 15 also probe one
byte ahead in the tree. The next position is inserted once during
lookahead. It either starts the next match or lies inside the current
match, so both paths can reuse the insertion.

At levels 10–12 with prebuilt chains and a window of at least
2 MiB, lazy search checks up to 32, 48 and 64 links respectively.
With five-byte keys, the encoder can switch chains when the first
candidate improves the match and the next link is within 16 KiB.
It looks up the five
bytes ending at the first mismatch. Every longer match must contain
that key at the same offset. The switch requires a match of 5–63 bytes,
enough input for an eight-byte hash load and a new head more than
1 KiB behind the next link. The encoder subtracts the offset from
each candidate and compares from the start before accepting a match.

After a full block, the matcher retains its chain or tree links for the
next block. It adjusts positions as the window advances. Raw shortcuts,
run-length blocks and full flushes invalidate this cache. Matches can
span an entire 128 KiB block.

For larger windows, greedy, lazy, binary-tree and optimal search
retain a separate table for positions older than the local 128 KiB.
For windows from 256 KiB to 1 MiB the table holds 131,072 slots at levels
up to 10 and 524,288 at higher levels, using 512 KiB and 2 MiB respectively.
A 2 MiB window uses up to 4 MiB of slots. Windows of 4 MiB and above
use up to 8 MiB. General-purpose workspaces reserve the largest table needed
for the configured window. A reset marks all slots inactive. The first
block that needs distant history clears only the range its hash can
address. This also applies when a workspace switches to a smaller window.
The distant index uses eight-byte prefixes. At levels 5–9 with prebuilt
chains and windows of at least 2 MiB, the first 1.5 MiB of distant
history normally uses 1 MiB of slots. With five-byte local keys and
a 4 MiB window, level 5 keeps the 1 MiB table throughout the frame
and normally indexes every fourth position. For a full block after
a full block with fewer than 2,048 sequences and fewer than 16 KiB
of literals, it indexes every eighth position in distant history.
The main greedy loop examines up to six local candidates per probe.
With four-byte local keys and
a 4 MiB window, levels 5–8 instead use 512 KiB initially and 4 MiB
after expansion. Both phases index two adjacent positions per eight
bytes. Level 5 probes every fifth byte after 128 literals. It
also uses that stride with paired indexing at 8 MiB. In the remaining
level 5 searches with prebuilt chains and windows of at least 2 MiB,
the stride increases to three after 18 literals. These odd strides
cover all alignments of the power-of-two sampling intervals.

At levels 10–12 with windows of at least 2 MiB it normally uses twelve
bytes where available, so short common prefixes displace fewer long matches.
Lazy search with prebuilt four-byte local keys keeps eight-byte distant
keys to capture shorter binary matches. It starts with 524,288 slots
in the reserved table while distant history fits in 1.5 MiB. On crossing
that threshold it clears the full index and rebuilds it from retained bytes.
This keeps early lookups within 2 MiB without changing the workspace
reservation. With prebuilt chains, the twelve-byte index processes
eight sampled positions at a time in insertion order. Dense binary
indexing likewise processes eight consecutive positions per batch.
Both handle the remaining positions individually.

With a 4 MiB window, lazy compression at levels 10–12 can switch to
row-based matching after a full first block with fewer than 8 KiB of
literals. This requires five-byte local keys, no dictionary prefix and
no cancellation callback. If a later full block has more than 16 KiB
of literals, the next search rebuilds the chain from retained history.

The row matcher hashes eight input bytes into 16,384 rows of 16
positions. The positions and their one-byte tags occupy 1.25 MiB
of the existing distant table. On Linux x86-64, vector matching
compares all 16 tags together. Scalar matching produces the same
mask. Each insertion writes one tag byte. The encoder walks the set
bits and compares candidate bytes directly. When a confirmed match leaves more than
384 positions to index, it keeps the first 96 and last 32 and skips
the interior. A match with a long common prefix can trigger a second
row lookup across the first mismatch.

After a full block with fewer than 4,096 sequences, the row matcher
also remembers the most recent probe for each of 8,192 five-byte
hash slots. If the row search found fewer than eight matching bytes,
the encoder checks this earlier position for a longer match. The
slots use spare space in the existing chain head table. They are
cleared at each block and disabled for blocks shorter than 8 KiB.

When the preceding full block needed at least 4,096 sequences, the
row matcher also checks for a repeat after one literal. If the
immediate repeat misses, the encoder compares the next eight bytes
at the most recent distance. A hit can use repeat code one and avoids
a row search at the current position. This helps fixed-width records
where one byte changes and the remaining fields repeat. The usual
lookahead still checks whether a longer match is available.

In the non-row distant table, four tag bits reject most collisions before
reading history. The encoder checks the distance
and compares actual bytes before emitting a match. Window slides
advance an origin counter. The encoder rebases the distant slots
after 128 MiB of displacement. At levels 10–12 the matcher normally
indexes every position for 2 and 4 MiB windows. Other searches in windows
from 2 through 8 MiB normally sample every second byte. Larger windows
increase the stride to limit churn.

At levels 10–12 with prebuilt four-byte local keys, a full-width
distant index and a 4 or 8 MiB window, the encoder indexes two adjacent
positions out of every four. Sampling both parities lets a search that
skips alternate bytes find copies at odd and even offsets. In this mode
levels 11 and 12 start skipping alternate positions after 16 literal
bytes. Level 10 retains its six-byte threshold. The indexing loop
processes four pairs at a time in input order, so collisions still
select the most recent sampled position.

The encoder selects a specialized lazy search once per block. This
keeps the lookahead cutoff and choice of prefetch position fixed in
the inner loop. Both compact and full-width binary searches at levels 10–12 with
windows of at least 2 MiB prefetch the distant table slot two bytes
ahead. The five-byte search with overlapping distant keys
prefetches one byte ahead. Both require eight available input bytes
at the proposed position to compute the hash. Prefetching leaves
candidate selection and the compressed frame unchanged.

With windows of at least 2 MiB, lazy search at
levels 10–12 checks distant matches during lookahead up to a 32-byte
cutoff. Levels 11 and 12 can also look two bytes ahead if the first
probe fails to find a better match.

A common prefix can cause a newer record to hide a longer match in
the distant index. At levels 10–12 with prebuilt five-byte local keys
and a window of at least 2 MiB, the encoder probes up to two additional
keys starting eight and four bytes before the proposed match end.
It moves each candidate back by the same amount, checks the window
and compares from the original position. Level 10 does this only at
the current position. Levels 11 and 12 also do it during lookahead.
The extra lookups reuse the existing table. With either local key width,
prebuilt lazy search skips lookahead if the next chain head repeats the current
offset. That candidate ends at the same mismatch. Skipping the rest
of the chain saves time but can miss a longer match at another offset.

For blocks of at least 32 KiB with at most 1 MiB of history, levels −16
and below, 0 and 3 through 22 can skip match search when sampled bytes have a nearly
uniform histogram and sampled four-byte strings show no repetition.
At levels 10–12 with automatic or lazy search and windows of at least
2 MiB, this check can scan up to 4 MiB of retained history.
This heuristic can miss some compressible data. The matcher also checks
for exact short periods and copies at block and window boundaries.
Supplying a cancellation callback disables both shortcuts to preserve
polling during the search.

At levels −128 and below the fast search samples both halves of a
literal-only block of at least 16 KiB before storing a broad alphabet
as raw bytes. More than 48 distinct bytes in a sample of 512
qualify as a broad alphabet. If only one half has at most 48 distinct sampled bytes,
the encoder tries coding that half separately. It keeps the split only
when both blocks together, including their headers, beat one raw block.
Independent blocks keep their original boundaries.

The optimized tree search computes the previous position for each hash
in a single pass. It stores that position in the slot that will hold the
smaller child when the node is inserted. Match searches reuse the first
eight bytes of the input across candidates when a full word is available.

Levels 16 and 17 consider truncations through 32 and 48 bytes and
skip interior searches beyond 48 and 64 bytes. Level 18 retains the
64-byte truncation and 128-byte search cutoffs. Levels 19–22 skip
interior searches beyond 128, 144, 160 and 256 bytes respectively.
Levels 19–22 retain
the longest match and the previous hash head for another pricing pass.
The nearer candidate competes on shorter lengths when its distance is
at most half the distance of the longest match.
The second pass prices sequences in eighths of a bit using the chosen
path's histograms. It evaluates all three repeat codes, including the
shift for zero literals. Once a match is settled, the parser reuses its
candidate storage for the second and third offsets on that path.
At levels 21 and 22 a competing path can keep the earlier repeat offsets
by emitting the preceding byte as a literal. The parser records this
choice in the match length field and expands it during backtracking.
A full block requires about 1.5 MiB of candidate
storage, also reserved by a general-purpose workspace.

Blocks with at most eight sequences use the predefined FSE tables if
all offset codes fit. This avoids sending table descriptions with
short messages. The next block starts with the updated table state.

A workspace can reuse the bytes and hash chains of an unchanged prepared
dictionary for messages up to 4 KiB. It removes message-dependent
entries in reverse order, including keys that cross the boundary.
Switching dictionaries or key widths invalidates that prefix.

The matcher records the three sequence codes, their frequencies and
the packed extra bits as it finds matches. The encoder reserves space
for 43,690 sequences, the maximum number of disjoint three-byte matches
in a 128 KiB block. Reusing the buffer avoids growing a vector or building
three temporary arrays of codes on the stack. The reverse pass combines
three FSE transitions into at most 27 bits and includes the extra bits in
the same write when the complete group fits in 56 bits. On Linux
x86-64, GNAT selects a BMI2 version of the sequence writer on supported
CPUs. Other CPUs use the portable writer.

The Huffman encoder compares table costs using the literal histogram
and packs five codes per write. Each lookup returns a code and its width.
Literal sections of at least 8 KiB use four independent histograms.
On Linux x86-64 the literal writer can also select BMI2 at runtime.
The sequence and Huffman encoders store
a full word while committing only complete bytes. At most seven bits
remain after a grouped write. The ordinary field writer handles the
tail, including the end mark and padding.

Callback, workspace and filter encoders stage input directly in the
history buffer. They reserve up to one extra window, capped at 1 MiB,
to avoid moving history after every block. A decode filter can read
a complete field directly from the input slice. Parallel encoders reuse
each worker's scratch space between batches and pass the previous
block's history buffer to the next job.

The FSE builder stores the baseline, extra-bit width, successor state
and transition width in each eight-byte entry. The three predefined
tables are built once. Repeat blocks reuse the previous tables.

Starting at eight sequences, the ordinary fast loop consumes offset,
match and literal extras in that order. It reloads the backward bit reader
before the literal field when a wide sequence might exhaust the word.
The three transitions then consume bits in literal, match, offset order.

The ordinary loop executes each sequence immediately. For matches
within the output at distances of at least 16 bytes it copies 16 bytes
first, then two ordered 16-byte moves per iteration. Shorter distances
use an eight-byte period expansion. The checked reader handles split
history, short bit tails, the final sequence, cancellation and CPU budgets.

When the sequence count exceeds both 256 and the combined number of
states in the three tables, the decoder repacks the entries once per
block. This loop calculates all three transition positions together
and copies the first 32 bytes of short matches at distances of at least
16 bytes. The checked reader takes over for fields that cannot fit in a
single load or a packed entry.

In the packed loop with more than 16 MiB of retained history, the decoder
stages copies if at least 7/256 of the offset states use code 23 or higher. It
prefetches up to 64 match sources and commits copies in sequence order
before returning to the checked reader. Short literal tails always use
immediate copies.

The serial callback decoder writes whole blocks into a circular buffer
with 256 KiB beyond the retained window. Before a block would straddle
the end, it starts again at the beginning and records the previous end.
References crossing that point use two slices. This avoids moving the
window and leaves room for speculative copies. This path handles windows
up to 4 MiB, or 8 MiB when the declared size covers the retained window.
Other windows and prepared buffers use a separate block buffer.
Parallel callback decoding reuses its
worker pool and each worker's output buffer across batches. Each worker
uses the decoded prefix as history. The caller checks all results before
delivering blocks from a batch in frame order. Among frames still waiting
for dispatch, the largest compressed frames start first. Output buffers
share a retention budget equal to the batch output limit plus one block
of scratch per worker.

The encoder and decoder count symbols by weight in one pass to assign
Huffman codes. The decoder stores each literal and code length in two
bytes. The 2,048 lookup slots occupy 4 KiB per table. Decoder state holds
one table for the current frame and one for the dictionary. Blocks that
reuse a tree read the frame table directly.

The decoder interleaves four independent Huffman streams when their
jump table and remaining lengths permit it. On Linux x86-64, GNAT
dispatches the Huffman and sequence loops to BMI2 versions on supported
CPUs. Other targets use the portable loops. Each stream decodes five
Huffman literals from a single 64-bit load when
at least 57 bits and five output slots remain. Five maximum-length codes
consume 55 bits, so they fit even at the least favorable bit alignment.
The final symbols use individual lookups with zero padding and a strict
check on the number of bits consumed.

Run `./tools/bin/zlib_bench_zstd 1048576 3` for three iterations at 1 MiB
per pattern. The CSV reports compressed size, ratio as a percentage, and
encoding and decoding MiB/s for levels -3, 1, 3, 6, 10 and 22. Patterns cover
deterministic pseudorandom bytes, repeated bytes and text. Every iteration
checks decoded bytes against the original outside the timed interval.

To compare streaming APIs, pass a third argument for the input chunk
size. The filter also uses that output chunk size up to 131,079 bytes.
The fourth argument selects a nonempty file in place of generated input.
Use `-` for the generated patterns. The optional fifth argument selects
one level or `all` for −131072, −3, −1 and 0 through 22.

```sh
(cd tools && alr build --profiles='*=release' -- -j8 zlib_bench_zstd.adb)
./tools/bin/zlib_bench_zstd 1048576 3 4096 - all
./tools/bin/zlib_bench_zstd 1048576 3 131072 src/zlib.adb 6
```

Set `ZSTD_WINDOW_LOG` to an integer from 17 through 23 to benchmark
128 KiB through 8 MiB windows. This applies to one-shot and streaming
measurements. The workspace reserves the selected window before timing.
Setting the variable appends a `window_log` column to the CSV. Leaving it
unset keeps the 128 KiB default and the original column layout.

```sh
cat src/*.adb > /tmp/ada-corpus
ZSTD_WINDOW_LOG=22 ./tools/bin/zlib_bench_zstd 1048576 3 4096 /tmp/ada-corpus 12
```

The streaming CSV adds `model` and `chunk_bytes`. Each row includes
the cost of copying to caller buffers. Workspace preparation and input
generation are outside the timed interval. Filter initialization and
close are timed. For tiny chunks, calls and buffer management can
dominate throughput even when the frame size stays constant.

To time decoding independently of encoding, pass `decode`, the run count,
the chunk size, a nonempty original file and its compressed counterpart.
The same frame bytes go to all three streaming APIs. The example uses
the release benchmark built above and a stock level 10 frame.

```sh
zstd -q --single-thread --zstd=wlog=22 -10 -c /tmp/ada-corpus > /tmp/ada-corpus.zst
ZSTD_WINDOW_LOG=22 ./tools/bin/zlib_bench_zstd decode 8 4096 /tmp/ada-corpus /tmp/ada-corpus.zst
```

Each model first verifies one untimed decode. Subsequent runs time the
transfer, including output copies, and verify every result outside the
timer. The CSV reports throughput from total decoded bytes and total
elapsed time. File reads and workspace preparation are excluded.
Decode-only mode defaults to an 8 MiB workspace window so externally
encoded frames can use the normal decoder limit. Set `ZSTD_WINDOW_LOG`
to select a smaller workspace and include its window log in the CSV.

To compare two builds, save a copy of the previous release benchmark
before rebuilding. Both executables must support the window column.
The comparison takes the old and new executables, a nonempty file,
one level, the chunk size and optionally the iterations per process.

```sh
cp tools/bin/zlib_bench_zstd /tmp/previous-zstd-bench
# After changing the encoder, rebuild with the same profile.
(cd tools && alr build --profiles='*=release' -- -j8 zlib_bench_zstd.adb)
ZSTD_WINDOW_LOG=22 ZSTD_BENCH_RUNS=5 ./tools/bin/benchmark_driver streams \
  /tmp/previous-zstd-bench tools/bin/zlib_bench_zstd /tmp/ada-corpus 10 4096 2
```

The driver alternates which build runs first. It defaults to five
pairs, one verified round trip per model per process and a 128 KiB
window. Use a positive odd number of pairs. Rates are medians across
processes. The encode and decode ratios are medians of the new rate
divided by the old rate **within each pair**. A ratio above 1 means
the new build was faster. These ratios can differ from dividing the
two reported medians. Frame sizes must stay stable within each build
and model. The driver reports both sizes so a change between builds
is visible.

When both executables support decode-only mode, use `--decode` and
replace the level with a compressed file. Both builds must reproduce
the same original from that file. This mode reports one compressed
size, two decode rates and their paired ratio. Its default workspace
window is 8 MiB.

```sh
ZSTD_WINDOW_LOG=22 ZSTD_BENCH_RUNS=5 ./tools/bin/benchmark_driver streams --decode \
  /tmp/previous-zstd-bench tools/bin/zlib_bench_zstd /tmp/ada-corpus /tmp/ada-corpus.zst 4096 8
```

For short messages, pass a separate training file as the sixth argument.
The benchmark trains and prepares one dictionary before timing and uses
it for all three models. Use `-` to skip training. An optional seventh
argument, `sync` or `full`, flushes the filter at each nonfinal input
chunk. Callback and workspace rows retain normal buffering. Supplying
the sixth argument adds `dictionary` and `flush` columns to the CSV.

```sh
head -c 1024 src/zlib.adb > /tmp/ada-message
./tools/bin/zlib_bench_zstd 1024 100 7 /tmp/ada-message 6 src/zlib.ads sync
./tools/bin/zlib_bench_zstd 4096 3 31 - 10 - full
```

For input ending on an exact 128 KiB boundary the benchmark passes
`Finish` with the last input slice to the filter. The callback encoders
discover EOF on the following read and emit an empty final block.
This accounts for a three-byte difference in compressed size.

For an end-to-end comparison install Perl and the stock `zstd` CLI.
The tools crate defaults to development builds for its dependencies.
To measure release performance, build both the CLI and its dependencies
in release mode and run the comparison from the repository root.

```sh
(cd tools && alr build --profiles='*=release' -- -j8 zstd_file.adb)
./tools/bin/benchmark_driver zstd
```

The driver builds a corpus
from the Ada implementation files and checks restored bytes from both tools.
Results include process startup, file I/O and shutdown. On success
`zstd_file` exits after its file and worker scopes have completed. This
avoids the fixed 10 ms tasking shutdown delay observed with GNAT 15
on Linux. The library never exits the process. Each row uses the median
of three runs by default. The driver alternates which encoder runs first.
The native CLI defaults to a 1 MiB window. The library default is 128 KiB.
Stock selects its own window by default. Set `ZSTD_WINDOW_LOG` to an integer
from 17 through 23 to pass the same window log to both encoders. This
range fits the file decoder’s 8 MiB history limit. Stock can reduce the
effective window on short inputs.
The reference encoder runs single-threaded. This is a workload comparison,
and matching numeric levels need not imply matching effort.

Set `ZSTD_BENCH_RUNS` to an odd positive count for longer measurements.
Use `ZSTD_FAST_LEVELS=1` for levels -1, 1, 2, 3, 4 and 5, with stock
`--fast=1` for level -1. To override the level list, set `ZSTD_LEVELS`
to distinct comma-separated levels from -131072 through 22. Negative
levels use the corresponding stock `--fast=N`. Zero selects level 3.
Levels 20 through 22 enable stock `--ultra`.
Pass one or more files to use a fixed corpus
instead of the current source tree. For example, on Linux with CPU 3
available, run both encoders on that core using the same snapshot.

```sh
cat src/*.adb > /tmp/ada-corpus
ZSTD_LEVELS=6,7,8,9,10 ZSTD_CROSS_DECODE=1 ZSTD_BENCH_RUNS=7 taskset -c 3 ./tools/bin/benchmark_driver zstd /tmp/ada-corpus
ZSTD_WINDOW_LOG=22 ZSTD_LEVELS=10,12 ZSTD_CROSS_DECODE=1 ./tools/bin/benchmark_driver zstd /tmp/ada-corpus
ZSTD_FAST_LEVELS=1 ZSTD_BENCH_RUNS=31 taskset -c 3 ./tools/bin/benchmark_driver zstd /tmp/ada-corpus
```

Run `ZSTD_DECODE_FRAMES=16 ./tools/bin/benchmark_driver zstd` to spread process
startup time across 16 concatenated copies of each compressed frame.
The default is one frame. The driver checks the entire decoded output
and limits it to 256 MiB. Encoding throughput and compressed sizes always
refer to a single copy of the corpus.

Set `ZSTD_CROSS_DECODE=1` to add a `cross_decode_MiB_s` column. Each row
then reports how fast that decoder reads the other encoder's frames at the
same level. The driver alternates decoder order on each compressed input.
For a comparison on identical stock input, compare the reference
row's `decode_MiB_s` with the Ada row's `cross_decode_MiB_s`. The driver
verifies both restored files against the original bytes outside the timed
interval. The minimum decoding threshold applies to the Ada decoder's own
frames.

Use `ZSTD_PARALLEL_DECODE=1` for the Ada CLI's three-worker file decoder.
Set `ZSTD_DECODE_WORKERS=1` through `16` to override that setting.
The default uses one worker. This option leaves the reference command
unchanged. Report the worker count and CPU affinity with results. For
example, to measure concurrent decoding of 16 frames, run

```sh
ZSTD_LEVELS=6,7,8,9,10 ZSTD_DECODE_FRAMES=16 ZSTD_PARALLEL_DECODE=1 ZSTD_CROSS_DECODE=1 \
  ./tools/bin/benchmark_driver zstd /tmp/ada-corpus
```

The parallel file decoder can buffer 2 MiB of compressed data and
8 MiB of decoded data per worker up to sixteen workers. The resulting
limits are 32 MiB of input and 128 MiB of output. Under tighter memory
budgets it can use a smaller batch or switch to serial decoding. It
compacts unread bytes when half the buffer has been consumed or a read
needs space. With at least four workers and no cancellation callback,
the decoder can start independent frames of at least 256 KiB while the
reader collects later frames. It holds the input in place until all
started workers have finished and delivers results in order. To test
distinct frames, concatenate independent stock frames and check
the decoded bytes against the original files in the same order.

```sh
zstd -q --single-thread -6 -c src/zlib.ads src/zlib.adb > /tmp/parts.zst
./tools/bin/zstd_file workers /tmp/parts.zst /tmp/parts.out 2
cat src/zlib.ads src/zlib.adb | cmp - /tmp/parts.out
```

On Linux, `ZSTD_BENCH_RSS=1` uses GNU `/usr/bin/time` in additional,
untimed runs. The `encode_KiB` and `decode_KiB` columns report peak
resident memory of each CLI process when encoding and decoding its own
frames. This includes runtime, buffers and file handling. Compare worker
counts on the same host with identical frame counts and CPU affinity.

Linux CI applies broad regression thresholds to each tested level.
Set these environment variables to adjust them for a particular runner.

| Variable | Default | Meaning |
| --- | ---: | --- |
| `ZSTD_MAX_SIZE_RATIO` | 1.8 | Maximum Ada output size divided by reference output size |
| `ZSTD_MIN_ENCODE_MIB` | 0.5 | Minimum end-to-end encoding MiB/s |
| `ZSTD_MIN_DECODE_MIB` | 1.0 | Minimum end-to-end decoding MiB/s |
| `ZSTD_MIN_ENCODE_RATIO` | 0 | Minimum Ada encoding speed divided by stock speed |
| `ZSTD_MIN_DECODE_RATIO` | 0 | Minimum Ada/stock speed decoding stock frames, requires `ZSTD_CROSS_DECODE=1` |

### Local Zstandard comparison before the distant index change

A GNAT 15.2 release build on a Linux x86-64 Ryzen 7 7840U produced the
following ranges across levels 6–10 against stock 1.5.5. Both CLIs were
pinned to CPU 3. Throughput ratios divide Ada speed by stock speed.
Both decoders read identical stock frames. These are local observations
with other tests running on the host. Timing varies with system load.

| Input | Encode speed | Decode speed | Extra compressed bytes |
| --- | ---: | ---: | ---: |
| Ada source snapshot, 1,654,223 bytes | 1.14–1.37× | 1.09–1.18× | 3.7–4.8% |
| Bash executable, 1,446,024 bytes | 1.03–1.15× | 0.98–1.24× | 1.1–2.9% |
| First 16 MiB of libLLVM 19 | 1.03–1.26× | 0.93–0.95× | 1.9–8.0% |
| English thesaurus, 18,553,257 bytes | 0.98–1.47× | 1.01–1.08× | 13.6–25.1% |

The first two rows used five runs and eight copies of each frame for
decoding. The larger files used three runs and a single frame. The
largest size gap occurred at level 10 on the thesaurus. The native
encoder produced 3,447,832 bytes and stock produced 2,755,404 bytes.
For the source snapshot at level 22, peak encoder RSS was 10,096 KiB
for Ada and 38,848 KiB for stock. Their output sizes were 207,155 and
186,835 bytes respectively.

### Distant index comparison

With the same 1 MiB window and inputs, the table below compares
compressed bytes before and after the distant index change. Each
output was decoded by stock Zstandard and checked against its input.

| Input | Level 6 before | Level 6 after | Level 10 before | Level 10 after |
| --- | ---: | ---: | ---: | ---: |
| Ada source snapshot | 238,560 | 235,993 | 223,872 | 223,038 |
| Bash executable | 710,861 | 710,253 | 690,936 | 690,283 |
| First 16 MiB of libLLVM 19 | 3,669,213 | 3,639,452 | 3,457,194 | 3,448,447 |
| English thesaurus | 3,546,276 | 3,420,265 | 3,447,832 | 3,377,816 |

On the thesaurus, level 6 throughput was 93.8 MiB/s before and
94.8 MiB/s after the change. Level 10 went from 41.0 to 39.0 MiB/s.
These medians used three runs pinned to CPU 3. A separate five-run
check showed a similar tradeoff. Level 6 rose from 63.2 to 63.4 MiB/s,
and level 10 fell from 44.7 to 43.9 MiB/s. Stock reached 60.1 and
30.1 MiB/s in that check. The distant table uses an additional
256 KiB when allocated. The default 128 KiB
window needs no distant table.

### Parallel batch scaling before the read-ahead reduction

A Linux x86-64 GNAT 15.2 release build decoded 16 independent stock
level-6 frames from libLLVM 19, each covering up to 8 MiB. The table
shows five-run median file throughput in MiB/s on a Ryzen 7 7840U
with unrestricted CPU affinity. Every result was compared byte for
byte with the original file. Throughput peaked at eight workers on
this input. More workers can increase memory usage.

| Workers | Previous batch limits | Adaptive batch limits |
| ---: | ---: | ---: |
| 1 | 705 | 722 |
| 2 | 776 | 862 |
| 4 | 812 | 1,108 |
| 8 | 796 | 1,198 |
| 16 | 810 | 1,088 |

In separate GNU time runs, the eight-worker decoder's peak RSS rose
from 25,448 KiB to 86,900 KiB. At two workers it rose from 25,304 KiB
to 25,724 KiB. The larger input and output buffers allow more frames
to run together. Use fewer workers or a tighter memory budget to limit
the working set.

### Match pricing and accelerated levels before alphabet sampling

The same 1,654,223-byte source snapshot used above produced these file
sizes. The previous build already included the 512 KiB distant table.
Stock Zstandard 1.5.5 restored each new file byte for byte.

| Level | Previous bytes | New bytes | Stock bytes |
| ---: | ---: | ---: | ---: |
| −131072 | 892,755 | 1,654,276 | 1,654,276 |
| −256 | 831,195 | 1,259,145 | 1,460,976 |
| 6 | 235,993 | 234,955 | 229,482 |
| 10 | 223,038 | 221,892 | 214,903 |
| 11 | 227,342 | 230,447 | 212,030 |
| 12 | 224,051 | 224,463 | 212,030 |
| 16 | 208,801 | 210,951 | 191,942 |
| 17 | 207,493 | 208,896 | 190,227 |
| 19 | 206,685 | 201,341 | 186,871 |
| 22 | 206,293 | 201,045 | 186,835 |

In this earlier build, the fast strategy could store literals directly at −128 and below in
blocks with more than seven eighths literal bytes. This favors speed
on sparse searches and can lose substantial compression on text.
Bounding search at 11–12 and 16–17 also has a size cost. The second
pass at 19–22 improved size on this input at the cost of more CPU time.

### Level 6–10 file encoding after match pricing changes

These ranges cover all five levels on the same release build and host.
Each comparison uses three-run median file throughput on CPU 3 divided
by the median for stock 1.5.5 with `--single-thread`. Stock decoded the
Ada output for each input and level. All restored bytes matched.

| Input | Ada / stock throughput | Extra compressed bytes |
| --- | ---: | ---: |
| Ada source snapshot | 1.17–1.38× | 2.4–3.8% |
| Bash executable | 1.06–1.20× | 0.9–2.6% |
| First 16 MiB of libLLVM 19 | 1.17–1.34× | 1.5–7.0% |
| English thesaurus | 1.06–1.40× | 8.9–21.8% |

### Single-worker file decoding

Both Ada builds and stock 1.5.5 decoded identical stock level-8 frames
on CPU 3. These are nine-run medians in MiB/s including file I/O.
Every decoded file matched the original byte for byte.

| Input | Previous Ada | New Ada | Stock |
| --- | ---: | ---: | ---: |
| First 16 MiB of libLLVM 19 | 662 | 666 | 683 |
| English thesaurus | 816 | 801 | 764 |
| Repeated Ada source | 1,594 | 1,547 | 1,709 |

### Release comparison after extending lazy search through level 12

These measurements compare consecutive GNAT 15.2 release builds on the
same Ryzen 7 7840U and stock Zstandard 1.5.5. Both Ada builds used the
default 1 MiB window. File encoding rates are three-run medians in MiB/s
pinned to CPU 3, with stock using `--single-thread`. Stock restored each
encoded file byte for byte. The word list is Debian's `american-english`.
LLVM uses the first 16 MiB of libLLVM 19.

| Input | Level | Prior MiB/s | New MiB/s | Stock MiB/s | Prior bytes | New bytes | Stock bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Ada source | -131072 | 286.32 | 167.53 | 284.42 | 1,654,276 | 892,755 | 1,654,276 |
| Ada source | -256 | 182.99 | 144.35 | 268.06 | 1,259,145 | 831,195 | 1,460,976 |
| Ada source | 6 | 70.40 | 69.61 | 59.02 | 234,955 | 234,871 | 229,482 |
| Ada source | 10 | 62.17 | 58.64 | 42.06 | 221,892 | 221,844 | 214,903 |
| Ada source | 11 | 25.52 | 51.13 | 32.94 | 230,447 | 221,162 | 212,030 |
| Ada source | 12 | 22.25 | 46.72 | 35.24 | 224,463 | 219,679 | 212,030 |
| Ada source | 13 | 21.73 | 21.17 | 18.87 | 223,405 | 222,491 | 211,019 |
| Ada source | 16 | 8.25 | 8.05 | 8.04 | 210,951 | 210,378 | 191,942 |
| Ada source | 19 | 4.20 | 3.84 | 3.92 | 201,341 | 200,557 | 186,871 |
| Ada source | 22 | 3.79 | 3.51 | 3.26 | 201,045 | 200,221 | 186,835 |
| Bash | 11 | 19.92 | 33.84 | 24.84 | 699,907 | 687,282 | 682,187 |
| Bash | 12 | 16.73 | 28.93 | 23.70 | 685,846 | 686,775 | 682,187 |
| Thesaurus | 10 | 73.44 | 69.23 | 47.92 | 3,355,838 | 3,354,134 | 2,755,404 |
| Thesaurus | 11 | 28.29 | 66.00 | 32.56 | 3,450,886 | 3,294,165 | 2,736,523 |
| Thesaurus | 12 | 24.69 | 61.14 | 28.53 | 3,370,443 | 3,293,230 | 2,733,211 |
| Word list | 11 | 31.79 | 37.83 | 29.34 | 281,737 | 266,913 | 253,841 |
| Word list | 12 | 29.95 | 35.00 | 29.05 | 276,678 | 266,934 | 253,841 |
| LLVM | 11 | 22.07 | 54.09 | 30.24 | 3,610,067 | 3,422,056 | 3,389,241 |
| LLVM | 12 | 19.55 | 57.66 | 32.26 | 3,549,312 | 3,419,032 | 3,388,490 |

Levels 11 and 12 were faster than stock on all five inputs. The largest
remaining size difference at these levels was 20.5% on the thesaurus.
Level 12 increased the Bash output by 929 bytes compared with the
previous Ada build. At extreme negative levels, retaining Huffman coding
on small alphabets traded some speed for smaller files. The extra repeat
probes at levels 19 and 22 also took more time on the source sample.

For a 256-byte message with a prepared `src/zlib.ads` dictionary at
level 6, workspace encoding went from 38.46 to 39.88 MiB/s. Both outputs
were 124 bytes. Each of three runs used 2,000 iterations and seven-byte
chunks without intermediate flushes.

On identical stock level-8 frames, single-worker decoding changed by
less than 1% in these nine-run medians on CPU 3.

| Input | Prior MiB/s | New MiB/s | Stock MiB/s |
| --- | ---: | ---: | ---: |
| LLVM | 726.7 | 722.7 | 746.1 |
| Thesaurus | 812.4 | 812.1 | 801.4 |
| Repeated Ada source | 1,667.0 | 1,663.1 | 1,831.1 |

The parallel test repeated the 16 independent LLVM frames above with
five runs per configuration and unrestricted CPU affinity. Separate
GNU time runs measured peak resident memory. Reducing the input limit
from 16 to 12 MiB reduced peak memory at eight and sixteen workers.
Throughput peaked at eight workers in both builds.

| Workers | Prior MiB/s | New MiB/s | Prior KiB | New KiB |
| ---: | ---: | ---: | ---: | ---: |
| 4 | 1,147.1 | 1,129.0 | 45,740 | 45,912 |
| 8 | 1,245.2 | 1,165.7 | 87,072 | 74,496 |
| 16 | 1,125.5 | 1,158.9 | 87,240 | 75,008 |

### Release comparison with circular history and concurrent frame reads

These results compare the previous build above with the updated GNAT 15.2
release build on the same x86-64 host. Every decode was checked byte for
byte. The single-worker measurements used CPU 3 and identical stock
level-8 frames, with eleven runs per decoder.

| Input | Prior MiB/s | New MiB/s | Stock MiB/s |
| --- | ---: | ---: | ---: |
| LLVM | 653.3 | 674.5 | 668.7 |
| Thesaurus | 727.4 | 718.1 | 708.0 |
| Repeated Ada source | 1515.1 | 1680.8 | 1657.1 |

For the 16 independent LLVM frames, seven-run medians with unrestricted
CPU affinity include all file reads and writes.

| Workers | Prior MiB/s | New MiB/s |
| ---: | ---: | ---: |
| 2 | 811.4 | 792.0 |
| 4 | 1085.5 | 1105.1 |
| 8 | 1090.6 | 1086.8 |
| 16 | 1113.2 | 1102.8 |

The source snapshot comparison keeps the Ada CLI at its 1 MiB default
and stock 1.5.5 at its usual settings. File encoding rates are three-run
medians on CPU 3. Stock verified every level.

| Level | Prior MiB/s | New MiB/s | Stock MiB/s | Prior bytes | New bytes | Stock bytes |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| -131072 | 209.34 | 226.83 | 350.54 | 892,755 | 892,755 | 1,654,276 |
| -256 | 199.47 | 223.02 | 326.51 | 831,195 | 831,195 | 1,460,976 |
| 6 | 93.05 | 93.01 | 82.04 | 234,871 | 234,871 | 229,482 |
| 7 | 84.84 | 80.97 | 73.77 | 230,637 | 230,637 | 222,993 |
| 8 | 75.23 | 72.97 | 63.30 | 227,292 | 227,292 | 219,080 |
| 9 | 70.25 | 67.59 | 57.47 | 225,499 | 225,499 | 218,942 |
| 10 | 54.00 | 51.59 | 41.39 | 221,844 | 221,576 | 214,903 |
| 11 | 51.35 | 45.86 | 34.47 | 221,162 | 220,903 | 212,030 |
| 12 | 44.96 | 42.25 | 34.08 | 219,679 | 219,448 | 212,030 |
| 13 | 21.04 | 20.38 | 18.10 | 222,491 | 222,491 | 211,019 |
| 16 | 7.79 | 7.58 | 7.53 | 210,378 | 210,378 | 191,942 |
| 19 | 3.76 | 3.55 | 3.86 | 200,557 | 197,907 | 186,871 |
| 22 | 3.48 | 3.24 | 3.15 | 200,221 | 197,568 | 186,835 |

On the English thesaurus, stock chose 4 MiB for levels 10 and 12 in the
original comparison. These three-run medians use `ZSTD_WINDOW_LOG` to give
both encoders the same window. Peak encoder RSS comes from separate
GNU time runs.

| Window | Level | Ada MiB/s | Stock MiB/s | Ada bytes | Stock bytes | Ada KiB | Stock KiB |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 MiB | 10 | 55.21 | 47.88 | 3,331,064 | 3,136,390 | 8,520 | 15,252 |
| 1 MiB | 12 | 54.70 | 36.94 | 3,270,964 | 3,130,979 | 10,052 | 15,084 |
| 4 MiB | 10 | 45.37 | 38.85 | 2,957,249 | 2,755,404 | 19,280 | 28,512 |
| 4 MiB | 12 | 44.61 | 25.71 | 2,955,901 | 2,733,211 | 19,268 | 48,992 |

With both windows set to 4 MiB, Ada produced 7.3% more bytes at level 10
and 8.1% more at level 12. The previous mixed-window setup still shows
a 20.9% gap at level 10 on the new build. The larger window costs memory
and CPU time. The comparison tool keeps its original default settings.

These results depend on the input. On the Bash executable at level 6,
a separate 15-run check gave 48.73 MiB/s for Ada and 49.20 for stock.
The three single-worker level-8 decode rates are within 1.5% of stock.
For stock level-12 thesaurus frames with a 4 MiB window, Ada decoded
632.77 MiB/s versus 703.96 for stock. Parallel throughput on the cached
LLVM input changed by less than 3% at each tested worker count.

### Release comparison with longer distant keys and queued copies

The following runs used GNAT 15.2 on Linux x86-64 and Zstandard 1.5.5.
The previous column uses the circular-history build above. The full test
suite was running during these timings, so small rate differences are
inconclusive. Each run checked the decoded bytes.

For the English thesaurus, both encoders used a 4 MiB window. The
five-run median encoding rates on CPU 3 include file I/O. Peak resident
memory was measured separately with GNU time.

| Level | Previous bytes | Ada bytes | Stock bytes | Ada MiB/s | Stock MiB/s | Ada KiB | Stock KiB |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 10 | 2,957,249 | 2,927,258 | 2,755,404 | 38.39 | 32.42 | 19,364 | 28,416 |
| 12 | 2,955,901 | 2,924,072 | 2,733,211 | 39.78 | 23.18 | 19,428 | 48,844 |

Longer keys reduced the size gap from 7.3% to 6.2% at level 10 and
from 8.1% to 7.0% at level 12. On the source snapshot the 1 MiB default
kept levels 6–10 byte-for-byte identical in size. At level 22 the new
parser saved 714 bytes on Bash and added 59 bytes on the source snapshot.
At maximum acceleration a 131,071-byte block of random bytes and
16-symbol data used 98,380 or 98,848 bytes depending on which came first.

Single-worker decoding of identical stock thesaurus frames on CPU 3
gave these medians over 13 runs. Level 19 used an 8 MiB window. Only
histories larger than 4 MiB can activate the queue.

| Stock frame level | Previous MiB/s | Ada MiB/s | Stock MiB/s |
| ---: | ---: | ---: | ---: |
| 10 | 485.7 | 471.1 | 490.8 |
| 12 | 460.1 | 456.5 | 470.3 |
| 16 | 445.3 | 433.6 | 468.4 |
| 19 | 375.9 | 377.5 | 406.7 |

For the 16 independent LLVM frames the nine-run medians with unrestricted
CPU affinity showed little benefit from more than eight workers.

| Workers | Previous MiB/s | Ada MiB/s |
| ---: | ---: | ---: |
| 2 | 785.6 | 763.2 |
| 4 | 1,093.4 | 1,060.9 |
| 8 | 1,075.4 | 1,096.8 |
| 16 | 1,100.4 | 1,102.1 |

For levels 19–22, five-run encoding medians varied by workload. Each
row compares the same source snapshot or Bash executable on CPU 3.

| Input | Level | Previous MiB/s | Ada MiB/s | Stock MiB/s | Ada bytes | Stock bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Source | 19 | 2.32 | 2.19 | 2.95 | 198,003 | 186,871 |
| Source | 20 | 1.56 | 1.68 | 1.63 | 197,881 | 186,871 |
| Source | 21 | 2.79 | 2.71 | 2.85 | 197,687 | 186,803 |
| Source | 22 | 1.50 | 1.44 | 1.37 | 197,627 | 186,835 |
| Bash | 19 | 3.45 | 3.93 | 3.78 | 646,226 | 622,519 |
| Bash | 20 | 4.56 | 4.77 | 4.07 | 646,226 | 622,519 |
| Bash | 21 | 4.56 | 4.46 | 4.31 | 645,993 | 622,514 |
| Bash | 22 | 4.64 | 4.51 | 4.25 | 645,992 | 622,375 |

Extreme acceleration still trades throughput for size on source.
At level −131072 the Ada encoder wrote 892,755 bytes at 208.49 MiB/s
and stock wrote 1,654,276 bytes at 320.63 MiB/s. At level −256 the
figures were 831,195 bytes at 113.49 MiB/s and 1,460,976 bytes at
188.39 MiB/s. These timings do not establish parity across workloads.

### Follow-up with validation jobs stopped

These release file benchmarks ran on CPU 3 after the checklist finished.
The table reports median encoding MiB/s over eleven runs for levels 6–10
and three runs for the other levels. Stock decoded every Ada output.

| Level | Ada on source | Stock on source | Ada on Bash | Stock on Bash |
| ---: | ---: | ---: | ---: | ---: |
| −131072 | 257.74 | 411.27 | 300.07 | 375.68 |
| −256 | 254.17 | 395.54 | 284.20 | 393.31 |
| 6 | 98.78 | 91.00 | 61.17 | 58.50 |
| 7 | 86.62 | 74.00 | 53.46 | 52.80 |
| 8 | 79.43 | 69.56 | 49.47 | 47.65 |
| 9 | 72.59 | 58.12 | 44.15 | 43.79 |
| 10 | 56.51 | 42.35 | 33.77 | 32.73 |
| 19 | 3.97 | 3.91 | 5.31 | 4.90 |
| 20 | 3.77 | 3.94 | 5.44 | 5.01 |
| 21 | 3.30 | 3.49 | 5.01 | 4.63 |
| 22 | 3.25 | 3.16 | 4.84 | 4.73 |

Single-worker decoding of the same stock thesaurus frames over fifteen
runs came within 2% of stock at levels 10, 12 and 16. Level 19 remained
5% slower. The queue gave no consistent improvement on that input.

| Stock frame level | Previous MiB/s | Ada MiB/s | Stock MiB/s |
| ---: | ---: | ---: | ---: |
| 10 | 707.8 | 702.0 | 704.8 |
| 12 | 712.2 | 711.0 | 722.6 |
| 16 | 701.9 | 715.0 | 707.1 |
| 19 | 609.9 | 601.1 | 632.4 |

### Release comparison after extending distant search and worker batches

The previous build is the one in the preceding section. Both are GNAT
15.2 release builds on the same x86-64 host. Timings include file I/O
and use medians after the release checklist finished. Serial runs used
CPU 3. Zstandard 1.5.5 restored each new file byte for byte.

Both encoders used a 4 MiB window on the English thesaurus. Rates use
five runs. The previous build produced 2,927,258 bytes at level 10 and
2,924,072 at level 12.

| Level | Ada bytes | Stock bytes | Excess | Ada MiB/s | Stock MiB/s |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 10 | 2,882,193 | 2,755,404 | 4.6% | 53.28 | 50.03 |
| 12 | 2,861,347 | 2,733,211 | 4.7% | 46.14 | 29.74 |

On the generated interoperability log, level 10 grew from 3,235,187 to
3,251,138 bytes at the same window. Level 12 shrank from 3,234,652 to
3,203,674 bytes. The extra lookahead at levels 11 and 12 costs more
search time and can find matches missed by the first probe.

Single-worker decoding of identical stock thesaurus frames took 15 runs
per decoder. The fast path now handles up to 64 bytes when a match
references an earlier segment of the circular buffer.

| Stock frame level | Previous MiB/s | Ada MiB/s | Stock MiB/s |
| ---: | ---: | ---: | ---: |
| 10 | 521.1 | 535.5 | 538.8 |
| 12 | 520.3 | 536.8 | 538.5 |
| 16 | 756.1 | 776.9 | 737.6 |
| 19 | 621.1 | 649.3 | 661.6 |

The LLVM test used 16 independent frames, nine runs and unrestricted
CPU affinity. Peak resident memory comes from separate GNU time runs.
Larger batches can retain more input and output simultaneously.

| Workers | Previous MiB/s | Ada MiB/s | Previous MiB RSS | Ada MiB RSS |
| ---: | ---: | ---: | ---: | ---: |
| 2 | 818.3 | 817.0 | 24.6 | 24.7 |
| 4 | 1109.5 | 1113.8 | 45.0 | 44.6 |
| 8 | 1105.2 | 1179.7 | 73.1 | 85.2 |
| 12 | 1131.4 | 1276.5 | 73.1 | 93.3 |
| 16 | 1093.4 | 1184.8 | 73.1 | 149.6 |

File encoding used three runs with the Ada tool's default 1 MiB window
and the stock CLI's default window for each level. The threshold for
skipping literal coding at extreme acceleration fell from 96 to 48
distinct sampled bytes. This favors speed and can increase output size.

| Input | Level | Previous MiB/s | Ada MiB/s | Stock MiB/s | Previous bytes | Ada bytes | Stock bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Source | -131072 | 257.68 | 335.73 | 394.98 | 892,755 | 1,364,054 | 1,654,276 |
| Source | -256 | 246.52 | 303.94 | 376.23 | 831,195 | 1,203,938 | 1,460,976 |
| Source | 6 | 102.45 | 101.87 | 94.38 | 234,871 | 234,871 | 229,482 |
| Source | 7 | 90.96 | 93.35 | 80.44 | 230,637 | 230,637 | 222,993 |
| Source | 8 | 82.10 | 82.25 | 69.98 | 227,292 | 227,292 | 219,080 |
| Source | 9 | 76.82 | 77.12 | 62.18 | 225,499 | 225,499 | 218,942 |
| Source | 10 | 58.78 | 58.40 | 44.97 | 221,576 | 221,576 | 214,903 |
| Source | 19 | 3.94 | 4.11 | 3.91 | 198,003 | 198,432 | 186,871 |
| Source | 20 | 3.80 | 4.02 | 3.92 | 197,881 | 198,174 | 186,871 |
| Source | 21 | 3.29 | 3.53 | 3.50 | 197,687 | 197,981 | 186,803 |
| Source | 22 | 3.24 | 3.23 | 3.30 | 197,627 | 197,627 | 186,835 |
| Bash | -131072 | 300.69 | 353.29 | 371.29 | 1,244,384 | 1,335,663 | 1,446,074 |
| Bash | -256 | 284.77 | 346.24 | 387.26 | 1,233,388 | 1,367,996 | 1,415,958 |
| Bash | 6 | 65.30 | 64.63 | 64.16 | 709,777 | 709,777 | 691,513 |
| Bash | 7 | 58.13 | 56.65 | 56.76 | 704,795 | 704,795 | 688,127 |
| Bash | 8 | 53.58 | 53.38 | 50.36 | 702,857 | 702,857 | 685,245 |
| Bash | 9 | 43.78 | 42.75 | 43.64 | 694,577 | 694,577 | 684,824 |
| Bash | 10 | 33.57 | 33.11 | 32.70 | 689,258 | 689,258 | 683,135 |
| Bash | 19 | 5.71 | 5.69 | 5.18 | 646,226 | 646,235 | 622,519 |
| Bash | 20 | 5.68 | 5.74 | 5.21 | 646,226 | 646,221 | 622,519 |
| Bash | 21 | 5.33 | 5.31 | 5.14 | 645,993 | 645,993 | 622,514 |
| Bash | 22 | 5.34 | 5.30 | 5.02 | 645,992 | 645,992 | 622,375 |

On this run, 12 workers gave the best throughput on LLVM. At 16 workers
the larger batch roughly doubled peak RSS compared with the previous
build. At levels 6–10 the Ada encoder was faster on the source sample.
On Bash, levels 7 and 9 trailed stock by 0.2% and 2.0% respectively.
On source, levels 20 and 21 gained speed at the cost of 293 and 294
additional bytes. The level-19 thesaurus decoder remained 1.9% behind
stock. These measurements do not establish parity on other machines.

### Release comparison with overlapping distant keys

The following measurements compare the preceding Ada build, the build
with overlapping distant keys and stock Zstandard 1.5.5. Both Ada builds
used GNAT 15.2 release profiles. Each file run used CPU 3 on Linux x86-64.
The release checks finished before timing began. The encoders used one
worker and a 4 MiB window. Rates include file I/O and process startup.
Stock decompressed each encoded file and the harness checked its bytes.

Encoding rates are five-run medians in MiB/s. The log is the generated
12,240,000-byte input from the interoperability driver. The other inputs
are the same snapshots as above.

| Input | Level | Previous MiB/s | Ada MiB/s | Stock MiB/s | Previous bytes | Ada bytes | Stock bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Thesaurus | 10 | 55.41 | 55.19 | 51.39 | 2,882,193 | 2,826,642 | 2,755,404 |
| Thesaurus | 11 | 50.81 | 43.28 | 33.91 | 2,862,101 | 2,791,067 | 2,736,523 |
| Thesaurus | 12 | 48.73 | 39.53 | 30.40 | 2,861,347 | 2,790,253 | 2,733,211 |
| Log | 10 | 36.24 | 35.58 | 30.00 | 3,251,138 | 3,255,511 | 3,301,783 |
| Log | 11 | 33.60 | 25.45 | 17.73 | 3,203,894 | 3,192,744 | 3,286,606 |
| Log | 12 | 33.45 | 24.81 | 16.56 | 3,203,674 | 3,192,594 | 3,284,613 |
| Source | 10 | 45.15 | 53.01 | 45.30 | 218,994 | 221,193 | 214,903 |
| Source | 11 | 42.95 | 37.01 | 37.04 | 218,278 | 216,324 | 212,030 |
| Source | 12 | 37.79 | 33.73 | 36.09 | 217,111 | 215,250 | 212,030 |
| LLVM | 10 | 45.88 | 47.62 | 51.97 | 3,420,368 | 3,420,368 | 3,392,841 |
| LLVM | 11 | 42.54 | 43.22 | 35.33 | 3,417,962 | 3,417,962 | 3,389,241 |
| LLVM | 12 | 40.80 | 41.25 | 31.84 | 3,414,071 | 3,414,071 | 3,388,490 |
| Bash | 10 | 25.25 | 25.33 | 33.23 | 689,620 | 689,620 | 683,135 |
| Bash | 11 | 23.12 | 23.40 | 23.41 | 687,854 | 687,854 | 682,187 |
| Bash | 12 | 22.41 | 22.97 | 24.96 | 687,397 | 687,397 | 682,187 |

On the thesaurus, the level-10 size gap narrowed from 4.6% to 2.6%
and the level-12 gap from 4.7% to 2.1%. The AUnit case with 1,024
permuted records added 3,053 bytes for the final block at all three
levels, down from 4,469 bytes. Binary inputs using four-byte local
keys retained the previous search.

Decoding used identical stock frames. Rates are medians of 15 runs on
the thesaurus and 11 runs on each of the two level-8 inputs. The level-19
difference was under 1%. Results vary with CPU frequency and load.

| Input | Stock level | Previous MiB/s | Ada MiB/s | Stock MiB/s |
| --- | ---: | ---: | ---: | ---: |
| Thesaurus | 10 | 773.1 | 765.0 | 753.3 |
| Thesaurus | 12 | 780.5 | 762.0 | 765.3 |
| Thesaurus | 16 | 774.4 | 768.8 | 765.3 |
| Thesaurus | 19 | 647.3 | 649.3 | 648.6 |
| LLVM | 8 | 720.8 | 707.3 | 734.2 |
| Repeated source | 8 | 1785.2 | 1792.4 | 1812.6 |

The streaming benchmark used 4 KiB input chunks, a 4 MiB window and
the thesaurus. Rates use the mean time over three verified round trips
per model. These measurements exclude file I/O.

| Level | Model | Frame bytes | Encode MiB/s | Decode MiB/s |
| ---: | --- | ---: | ---: | ---: |
| 10 | Callbacks | 2,826,638 | 58.24 | 1051.80 |
| 10 | Workspace | 2,826,638 | 57.98 | 985.53 |
| 10 | Filter | 2,826,638 | 56.55 | 913.47 |
| 12 | Callbacks | 2,790,249 | 41.93 | 1086.61 |
| 12 | Workspace | 2,790,249 | 41.81 | 981.00 |
| 12 | Filter | 2,790,249 | 40.16 | 930.96 |

The size gains carry a search cost. Level 12 on the thesaurus fell from
48.73 to 39.53 MiB/s and still beat stock's 30.40 MiB/s. At the same
level, source encoding trailed stock by 6.5%. On source at level 10,
the shorter local chain increased output by 2,199 bytes. The level-10
log grew by 4,373 bytes. Both binary inputs kept their previous sizes.

### Release comparison after tuning lazy lookahead

This run compares the overlapping-key build above with the revised
search. The level-10 local chain budget increased from 24 to 48 links
for five-byte keys with windows of at least 2 MiB. At levels 10–12 the
same search skips lookahead when the next chain head repeats the current
offset. Four-byte keys keep the previous search.

The files, compiler profiles, CPU affinity, 4 MiB window and stock
version match the preceding comparison. Each rate is the median of
five file runs in rotating order. Validation ran concurrently, so
these rates are load-dependent. Stock
decoded the first output from each encoder at each level and the
harness compared the decoded bytes with the input.

| Input | Level | Previous MiB/s | Ada MiB/s | Stock MiB/s | Previous bytes | Ada bytes | Stock bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Thesaurus | 10 | 38.45 | 35.54 | 43.00 | 2,826,642 | 2,826,155 | 2,755,404 |
| Thesaurus | 11 | 33.00 | 36.77 | 29.42 | 2,791,067 | 2,791,469 | 2,736,523 |
| Thesaurus | 12 | 33.68 | 38.00 | 26.78 | 2,790,253 | 2,790,322 | 2,733,211 |
| Log | 10 | 32.75 | 31.01 | 25.83 | 3,255,511 | 3,252,345 | 3,301,783 |
| Log | 11 | 22.96 | 23.94 | 16.48 | 3,192,744 | 3,193,612 | 3,286,606 |
| Log | 12 | 23.30 | 22.44 | 14.62 | 3,192,594 | 3,193,442 | 3,284,613 |
| Source | 10 | 48.92 | 44.48 | 42.03 | 221,193 | 217,905 | 214,903 |
| Source | 11 | 35.05 | 38.26 | 33.81 | 216,324 | 216,144 | 212,030 |
| Source | 12 | 29.85 | 32.66 | 33.58 | 215,250 | 214,992 | 212,030 |
| LLVM | 10 | 32.97 | 32.07 | 39.82 | 3,420,368 | 3,420,368 | 3,392,841 |
| LLVM | 11 | 35.96 | 40.13 | 33.12 | 3,417,962 | 3,417,962 | 3,389,241 |
| LLVM | 12 | 35.45 | 36.30 | 29.74 | 3,414,071 | 3,414,071 | 3,388,490 |
| Bash | 10 | 23.47 | 23.99 | 31.55 | 689,620 | 689,620 | 683,135 |
| Bash | 11 | 22.04 | 22.13 | 23.17 | 687,854 | 687,854 | 682,187 |
| Bash | 12 | 19.67 | 19.35 | 22.48 | 687,397 | 687,397 | 682,187 |

The streaming runs used the source snapshot and a 4 MiB window.
Each rate uses the mean time over seven verified round trips,
excluding file I/O.

| Level | Chunk | Model | Previous encode MiB/s | Ada encode MiB/s | Ada frame bytes |
| ---: | ---: | --- | ---: | ---: | ---: |
| 10 | 4 KiB | Callbacks | 45.93 | 41.11 | 217,901 |
| 10 | 4 KiB | Workspace | 49.61 | 44.58 | 217,901 |
| 10 | 4 KiB | Filter | 41.98 | 39.76 | 217,901 |
| 10 | 128 KiB | Callbacks | 46.19 | 40.91 | 217,901 |
| 10 | 128 KiB | Workspace | 47.57 | 44.12 | 217,901 |
| 10 | 128 KiB | Filter | 42.95 | 39.07 | 217,901 |
| 12 | 4 KiB | Callbacks | 26.01 | 29.97 | 214,988 |
| 12 | 4 KiB | Workspace | 28.42 | 30.88 | 214,988 |
| 12 | 4 KiB | Filter | 25.69 | 27.89 | 214,988 |
| 12 | 128 KiB | Callbacks | 26.79 | 33.74 | 214,988 |
| 12 | 128 KiB | Workspace | 27.17 | 34.30 | 214,988 |
| 12 | 128 KiB | Filter | 24.89 | 29.72 | 214,988 |

Level 10 saved 3,288 bytes on source and 3,166 on the log. It cost
throughput on all six source streaming runs. Level 12 improved source
throughput on all six and saved 258 bytes. The level-12 log grew by
848 bytes and the thesaurus by 69. The binary frame sizes were unchanged.

Host load varied substantially during a second file sweep, with all
16 logical CPUs near saturation during part of the run. A separate
11-run median on source after the sweep showed the same direction of
change at each level. The revised encoder still trailed stock on this
check. Absolute rates across runs are not directly comparable.

| Level | Previous MiB/s | Ada MiB/s | Stock MiB/s |
| ---: | ---: | ---: | ---: |
| 10 | 36.64 | 35.02 | 37.22 |
| 11 | 26.98 | 28.65 | 29.33 |
| 12 | 24.82 | 27.37 | 29.87 |

### Release comparison with a second local hash key

The preceding build and the revised matcher used GNAT 15.2 release
profiles. File runs used one worker, CPU 3, a 4 MiB window, stock
Zstandard 1.5.5 and the same inputs as above. The harness rotated the
encoder order, timed the whole process including file I/O and verified
each encoder's first frame at each level with stock. Rates are medians
of 15 runs on source and five on each other file.

| Input | Level | Previous MiB/s | Ada MiB/s | Stock MiB/s | Previous bytes | Ada bytes | Stock bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Source | 10 | 41.71 | 45.92 | 42.97 | 217,905 | 217,274 | 214,903 |
| Source | 11 | 37.08 | 41.14 | 35.31 | 216,144 | 215,275 | 212,030 |
| Source | 12 | 32.26 | 36.74 | 34.46 | 214,992 | 214,646 | 212,030 |
| Thesaurus | 10 | 34.79 | 34.39 | 38.48 | 2,826,155 | 2,824,089 | 2,755,404 |
| Thesaurus | 11 | 38.13 | 39.64 | 30.11 | 2,791,469 | 2,788,926 | 2,736,523 |
| Thesaurus | 12 | 36.33 | 40.51 | 27.41 | 2,790,322 | 2,788,236 | 2,733,211 |
| Log | 10 | 28.48 | 31.42 | 25.09 | 3,252,345 | 3,254,235 | 3,301,783 |
| Log | 11 | 21.21 | 22.42 | 15.32 | 3,193,612 | 3,193,789 | 3,286,606 |
| Log | 12 | 21.39 | 20.77 | 14.53 | 3,193,442 | 3,193,568 | 3,284,613 |
| LLVM | 10 | 42.06 | 41.07 | 49.17 | 3,420,368 | 3,420,368 | 3,392,841 |
| LLVM | 11 | 37.38 | 34.97 | 32.60 | 3,417,962 | 3,417,962 | 3,389,241 |
| LLVM | 12 | 35.43 | 35.55 | 28.90 | 3,414,071 | 3,414,071 | 3,388,490 |
| Bash | 10 | 21.89 | 21.57 | 29.41 | 689,620 | 689,620 | 683,135 |
| Bash | 11 | 21.37 | 20.56 | 22.16 | 687,854 | 687,854 | 682,187 |
| Bash | 12 | 20.10 | 19.52 | 22.52 | 687,397 | 687,397 | 682,187 |

Streaming source encoding rates in MiB/s use mean elapsed times for
seven verified round trips per model, excluding file I/O. Each pair
shows the previous build followed by the revised matcher.

| Level | Chunk | Callbacks | Workspace | Filter | Ada frame bytes |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 10 | 4 KiB | 55.05 → 59.46 | 56.71 → 60.83 | 50.87 → 52.45 | 217,270 |
| 10 | 128 KiB | 54.31 → 62.15 | 56.70 → 64.70 | 51.38 → 55.99 | 217,270 |
| 12 | 4 KiB | 39.78 → 46.88 | 39.15 → 48.24 | 36.75 → 44.21 | 214,642 |
| 12 | 128 KiB | 41.27 → 44.48 | 41.03 → 48.68 | 36.89 → 45.20 | 214,642 |

On source, the revised matcher improved median encoding throughput by
10.1%, 10.9% and 13.9% at levels 10, 11 and 12 respectively. Source
frames remained 1.1–1.5% larger than stock. All twelve streaming
measurements improved over the previous build.

The log grew by 1,890 bytes at level 10 and by under 200 bytes at the
other two levels. It remained smaller than stock at all three levels.
The four-byte search used for LLVM and Bash produced identical sizes
to the previous build. Bash still trailed stock at all three levels.
Host load varied, so small timing differences deserve caution.

### Release comparison with adaptive binary history

The preceding build and the revised matcher used GNAT 15.2 release
profiles. File runs used one worker, CPU 3, a 4 MiB window, stock
Zstandard 1.5.5 and the same inputs as above, plus the 10,585,728-byte
binary records file from the interoperability test. The harness rotated the
encoder order, timed the whole process including file I/O and verified
each encoder's first frame at each level with stock. Rates are medians
of 15 runs on Bash and source and five on each other file.

| Input | Level | Previous MiB/s | Ada MiB/s | Stock MiB/s | Previous bytes | Ada bytes | Stock bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Bash | 10 | 16.65 | 24.46 | 24.09 | 689,620 | 689,883 | 683,135 |
| Bash | 11 | 15.09 | 22.17 | 16.87 | 687,854 | 686,979 | 682,187 |
| Bash | 12 | 13.83 | 20.87 | 18.86 | 687,397 | 686,537 | 682,187 |
| LLVM | 10 | 31.81 | 36.04 | 38.38 | 3,420,368 | 3,422,138 | 3,392,841 |
| LLVM | 11 | 24.69 | 30.20 | 23.45 | 3,417,962 | 3,411,079 | 3,389,241 |
| LLVM | 12 | 26.28 | 28.54 | 22.64 | 3,414,071 | 3,408,642 | 3,388,490 |
| Records | 10 | 29.37 | 33.34 | 38.17 | 6,342,342 | 6,190,838 | 7,133,914 |
| Records | 11 | 19.16 | 20.88 | 26.93 | 6,252,403 | 6,130,574 | 7,130,742 |
| Records | 12 | 18.03 | 20.76 | 22.14 | 6,252,403 | 6,130,574 | 7,126,771 |
| Source | 10 | 37.47 | 35.14 | 33.21 | 217,274 | 217,274 | 214,903 |
| Source | 11 | 31.30 | 28.83 | 24.68 | 215,275 | 215,275 | 212,030 |
| Source | 12 | 27.59 | 27.04 | 26.61 | 214,646 | 214,646 | 212,030 |
| Thesaurus | 10 | 36.00 | 36.39 | 36.25 | 2,824,089 | 2,824,089 | 2,755,404 |
| Thesaurus | 11 | 27.12 | 26.87 | 21.77 | 2,788,926 | 2,788,926 | 2,736,523 |
| Thesaurus | 12 | 26.55 | 28.14 | 20.45 | 2,788,236 | 2,788,236 | 2,733,211 |
| Log | 10 | 22.24 | 21.58 | 19.86 | 3,254,235 | 3,254,235 | 3,301,783 |
| Log | 11 | 7.34 | 7.49 | 6.34 | 3,193,789 | 3,193,789 | 3,286,606 |
| Log | 12 | 7.70 | 7.31 | 6.15 | 3,193,568 | 3,193,568 | 3,284,613 |

Streaming encoding rates in MiB/s use mean elapsed times for
seven verified round trips per model, excluding file I/O. Each pair
shows the previous build followed by the revised matcher.

| Input | Level | Chunk | Callbacks | Workspace | Filter | Ada frame bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Bash | 10 | 4 KiB | 14.99 → 24.14 | 15.52 → 24.93 | 13.85 → 22.23 | 689,879 |
| Bash | 10 | 128 KiB | 16.97 → 22.91 | 17.19 → 26.60 | 16.13 → 23.21 | 689,879 |
| Bash | 12 | 4 KiB | 12.85 → 20.20 | 13.27 → 20.91 | 12.21 → 19.75 | 686,533 |
| Bash | 12 | 128 KiB | 11.07 → 9.42 | 11.14 → 8.62 | 6.50 → 8.80 | 686,533 |
| Source | 10 | 4 KiB | 20.82 → 18.84 | 21.17 → 19.77 | 18.57 → 20.39 | 217,270 |
| Source | 10 | 128 KiB | 25.64 → 23.13 | 20.14 → 27.86 | 17.20 → 21.71 | 217,270 |
| Source | 12 | 4 KiB | 24.27 → 23.78 | 22.23 → 26.48 | 19.56 → 21.76 | 214,642 |
| Source | 12 | 128 KiB | 24.52 → 29.97 | 25.02 → 30.67 | 23.37 → 26.46 | 214,642 |

Host load increased during the sweep. Compare the encoders within
each row and treat small differences cautiously. The Bash level-10
file rate rose 46.9% while its frame grew by 263 bytes. LLVM level 10
gained 13.3% and remained 6.1% behind stock. The revised matcher
produced smaller binary record frames at every level, with lower
throughput than stock. Source, log and thesaurus sizes stayed unchanged.
Source file throughput fell by 2–8% relative to the preceding build.

The Bash level-12 streaming comparison at 128 KiB showed slower callback
and workspace rates. A repeat with five alternating-order pairs of
three round trips each gave median rates of 7.43 → 9.48 MiB/s for
callbacks, 7.00 → 10.30 for workspace and 7.07 → 9.90 for filters.
The change in direction makes the magnitude of the gain uncertain.

The interoperability test permutes 1,024 binary records from the first
block after the index expands. The final block added 3,252, 3,250 and
3,250 bytes at levels 10, 11 and 12 respectively. Keeping the compact
index throughout the frame in a trial added 18,042, 7,799 and 7,799
bytes with a 24-link level-10 limit and a 40-link level-11 limit.

### Release comparison with paired binary history samples

The previous build used adaptive binary history. The revised build
indexes adjacent pairs in the full 4 and 8 MiB window searches for
binary data. Levels 11 and 12 also skip alternate positions after 16
literal bytes in that mode. The raw block check examines up to 4 MiB
of history for automatic and lazy searches at levels 10–12 with a
window of at least 2 MiB.

Both builds used GNAT 15.2 release profiles. Each file comparison
used the inputs above, CPU 3, a 4 MiB window and stock Zstandard 1.5.5
in single-thread mode. The harness rotated the order, verified each
encoder's first frame per level with stock and checked sizes on every
run. Medians use nine runs on Bash and source and five on other files.

The host was busy. Each throughput pair gives MiB per elapsed second
followed by MiB per CPU second. CPU time includes user and system time
for the encoder process. It excludes time waiting to run but still
reflects CPU frequency and cache contention.

| Input | Level | Previous | Ada | Stock | Previous bytes | Ada bytes | Stock bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Records | 10 | 13.79 / 16.19 | 19.32 / 22.96 | 24.62 / 27.94 | 6,190,838 | 6,175,024 | 7,133,914 |
| Records | 11 | 10.95 / 13.84 | 17.29 / 22.34 | 15.12 / 20.02 | 6,130,574 | 6,124,632 | 7,130,742 |
| Records | 12 | 10.66 / 13.93 | 18.63 / 23.70 | 16.92 / 21.59 | 6,130,574 | 6,124,632 | 7,126,771 |
| LLVM | 10 | 21.35 / 27.14 | 23.65 / 30.24 | 23.80 / 30.29 | 3,422,138 | 3,421,439 | 3,392,841 |
| LLVM | 11 | 17.49 / 22.82 | 19.57 / 25.23 | 14.72 / 19.10 | 3,411,079 | 3,408,848 | 3,389,241 |
| LLVM | 12 | 14.61 / 19.01 | 15.16 / 19.89 | 11.91 / 16.21 | 3,408,642 | 3,406,427 | 3,388,490 |
| Bash | 10 | 11.42 / 14.68 | 10.56 / 14.35 | 13.54 / 17.87 | 689,883 | 689,883 | 683,135 |
| Bash | 11 | 9.67 / 11.89 | 9.15 / 11.95 | 8.45 / 10.87 | 686,979 | 686,979 | 682,187 |
| Bash | 12 | 9.08 / 11.23 | 9.86 / 12.44 | 9.28 / 12.75 | 686,537 | 686,537 | 682,187 |
| Source | 10 | 22.88 / 28.75 | 23.34 / 30.09 | 22.91 / 30.13 | 217,274 | 217,274 | 214,903 |
| Source | 11 | 19.02 / 24.43 | 18.20 / 22.63 | 18.31 / 23.18 | 215,275 | 215,275 | 212,030 |
| Source | 12 | 14.85 / 19.27 | 14.31 / 18.58 | 14.63 / 19.98 | 214,646 | 214,646 | 212,030 |
| Thesaurus | 10 | 18.22 / 21.09 | 18.88 / 21.76 | 19.99 / 22.94 | 2,824,089 | 2,824,089 | 2,755,404 |
| Thesaurus | 11 | 16.20 / 18.45 | 16.68 / 19.04 | 14.57 / 16.72 | 2,788,926 | 2,788,926 | 2,736,523 |
| Thesaurus | 12 | 16.35 / 19.23 | 16.38 / 18.87 | 14.03 / 16.39 | 2,788,236 | 2,788,236 | 2,733,211 |
| Log | 10 | 11.49 / 13.58 | 11.18 / 13.32 | 12.39 / 14.41 | 3,254,235 | 3,254,235 | 3,301,783 |
| Log | 11 | 9.69 / 11.16 | 9.02 / 10.42 | 8.64 / 9.95 | 3,193,789 | 3,193,789 | 3,286,606 |
| Log | 12 | 9.71 / 11.25 | 9.54 / 10.95 | 8.65 / 9.98 | 3,193,568 | 3,193,568 | 3,284,613 |

Streaming rates in MiB/s use mean elapsed times for three verified
round trips per model, excluding file I/O. Each pair shows the
previous build followed by the revised matcher with 4 KiB input
chunks and a 4 MiB window.

| Input | Level | Callbacks | Workspace | Filter | Ada frame bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| Records | 10 | 20.36 → 27.55 | 19.05 → 29.73 | 21.43 → 27.75 | 6,175,020 |
| Records | 12 | 16.47 → 27.74 | 16.68 → 26.93 | 16.35 → 25.66 | 6,124,628 |
| Bash | 10 | 17.21 → 20.99 | 24.32 → 20.12 | 21.83 → 19.88 | 689,879 |
| Bash | 12 | 16.22 → 16.98 | 17.19 → 17.09 | 17.29 → 17.18 | 686,533 |
| Source | 10 | 31.79 → 22.29 | 32.08 → 28.57 | 28.83 → 31.76 | 217,270 |
| Source | 12 | 25.41 → 25.22 | 26.90 → 24.42 | 23.54 → 23.08 | 214,642 |

At level 10, LLVM was within 1% of stock on both measures. The records
file gained 40% in elapsed throughput but still trailed stock by 22%.
Its frame was 13% smaller than stock. All six streaming measurements
on records improved. The interoperability test now checks the three
record frames against a 6,500,000-byte ceiling and decodes each with
stock. A trial indexing every other byte at level 10 needed 6,846,664
bytes because consecutive probes could miss the same parity.

Bash and source kept their previous frame sizes. A repeat on these
shorter files used five pairs in alternating order with two verified
round trips per run. Median source callback throughput at level 10
changed from 22.29 to 23.54 MiB/s, reversing the initial result.
At level 12 all three source models were slower on the repeat, by
5–8%. Bash level 12 improved in all three models on the repeat.
Host load varied substantially, so the results do not establish a
consistent speedup on these shorter inputs.

### Release comparison with distant table prefetching

The previous build used paired indexing. The revised matcher batches
four pairs and prefetches likely distant lookups. The builds used the
same compiler, release profile, CPU affinity, window and six inputs as
the preceding comparison. Each row gives median MiB per elapsed second
followed by median MiB per CPU second. The harness rotated encoder order
and used nine runs for Bash and source and five for each other file.

| Input | Level | Previous | Ada | Stock 1.5.5 |
| --- | ---: | ---: | ---: | ---: |
| Records | 10 | 34.40 / 34.43 | 41.42 / 41.46 | 40.15 / 40.20 |
| Records | 11 | 32.77 / 32.80 | 38.85 / 38.88 | 28.33 / 28.38 |
| Records | 12 | 34.14 / 34.16 | 43.33 / 43.39 | 26.74 / 26.76 |
| LLVM | 10 | 39.90 / 39.92 | 40.39 / 40.42 | 38.20 / 38.23 |
| LLVM | 11 | 23.16 / 23.17 | 21.41 / 21.43 | 15.18 / 15.19 |
| LLVM | 12 | 27.98 / 28.00 | 29.38 / 29.40 | 20.10 / 20.11 |
| Bash | 10 | 22.03 / 22.10 | 21.63 / 21.69 | 23.48 / 23.59 |
| Bash | 11 | 17.19 / 17.23 | 17.49 / 17.58 | 15.95 / 16.03 |
| Bash | 12 | 13.70 / 13.74 | 15.06 / 15.10 | 12.57 / 12.60 |
| Source | 10 | 34.34 / 34.50 | 35.21 / 35.40 | 32.25 / 32.43 |
| Source | 11 | 30.19 / 30.31 | 31.34 / 31.47 | 27.38 / 27.50 |
| Source | 12 | 21.97 / 22.07 | 22.57 / 22.65 | 19.66 / 19.73 |
| Thesaurus | 10 | 29.87 / 29.89 | 32.15 / 32.17 | 29.75 / 29.77 |
| Thesaurus | 11 | 25.44 / 25.46 | 28.09 / 28.10 | 22.04 / 22.15 |
| Thesaurus | 12 | 26.68 / 26.69 | 25.05 / 25.07 | 19.82 / 19.84 |
| Log | 10 | 20.10 / 20.20 | 21.09 / 21.10 | 19.73 / 19.75 |
| Log | 11 | 16.45 / 16.46 | 16.11 / 16.11 | 13.84 / 13.85 |
| Log | 12 | 17.22 / 17.23 | 17.67 / 17.67 | 12.57 / 12.58 |

The first frame from each Ada build was byte-identical in all 18
comparisons. Stock decoded the first frame from every encoder at each
level and the harness checked the decoded bytes against the input.

Streaming rates use 4 KiB input chunks, a 4 MiB window and three verified
round trips per model. The entries give previous and revised encoding
rates in MiB per elapsed second, excluding file I/O.

| Input | Level | Callbacks | Workspace | Filter |
| --- | ---: | ---: | ---: | ---: |
| Records | 10 | 41.91 → 55.79 | 46.09 → 56.41 | 47.51 → 53.40 |
| Records | 12 | 42.20 → 22.34 | 21.14 → 22.30 | 17.57 → 23.07 |
| Bash | 10 | 10.59 → 10.35 | 11.43 → 11.07 | 10.22 → 10.71 |
| Bash | 12 | 8.80 → 9.05 | 8.40 → 9.84 | 9.15 → 9.08 |
| Source | 10 | 20.51 → 22.56 | 22.93 → 23.93 | 21.29 → 21.70 |
| Source | 12 | 16.03 → 17.10 | 18.23 → 16.54 | 17.11 → 16.90 |

Level-10 records gained 20% in elapsed throughput and level-12 source
gained 2.7%. Both beat stock in the first comparison. A second run
under heavier load gave the following elapsed rates in MiB/s. The
gains over the previous Ada build persisted on both inputs, but
stock finished ahead on the repeat. Bash level 10 still lagged stock.

| Input | Level | Runs | Previous | Ada | Stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| Records | 10 | 9 | 18.82 | 23.10 | 23.98 |
| Bash | 10 | 15 | 9.74 | 9.73 | 14.17 |
| Source | 12 | 15 | 14.45 | 14.97 | 15.84 |

The large drop in level-12 records callback throughput did not recur
in five alternating-order pairs of single round trips. Median rates
went from 17.54 to 22.97 MiB/s for callbacks, 18.09 to 23.98 for
workspace and 17.65 to 23.66 for filters. The corresponding source
rates were 16.26 to 17.48, 17.75 to 19.43 and 17.34 to 18.07.
Host load varied substantially, so these results do not establish
consistent parity with stock.

### Release comparison with deferred history initialization

These runs compare the preceding prefetch build with the encoder that
clears only the active distant slots, batches dense binary indexing
and prefetches compact binary lookups. The GNAT 15.2 release builds
and stock Zstandard 1.5.5 ran single-threaded on CPU 3 with a 4 MiB
window. The harness rotated the order and took medians of nine file
runs below 2 MiB and five on larger inputs. All 18 pairs of Ada frames
were byte-identical on the first run. Stock decoded each encoder's
first output and the harness compared it with the original input.

Rates are MiB per elapsed second including startup and file I/O.
The last two columns count minor page faults for the Ada encoder
processes. They include pages outside the history table.

| Input | Level | Previous | Ada | Stock | Previous faults | Ada faults |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| bash | 10 | 10.17 | 12.56 | 14.48 | 3,095 | 1,551 |
| bash | 12 | 11.27 | 15.23 | 13.95 | 3,093 | 1,550 |
| zstd | 10 | 20.70 | 22.50 | 26.04 | 2,995 | 1,450 |
| zstd | 12 | 18.35 | 20.94 | 18.21 | 2,990 | 1,446 |
| readelf | 10 | 23.22 | 27.54 | 23.48 | 2,944 | 1,398 |
| readelf | 12 | 19.41 | 22.78 | 18.53 | 2,942 | 1,397 |
| objdump | 10 | 16.66 | 22.82 | 20.73 | 2,847 | 1,302 |
| objdump | 12 | 16.41 | 21.70 | 19.09 | 2,847 | 1,302 |
| records | 10 | 37.69 | 36.62 | 35.29 | 4,078 | 4,069 |
| records | 12 | 37.81 | 37.33 | 22.03 | 4,078 | 4,070 |
| LLVM | 10 | 46.39 | 43.87 | 34.46 | 4,130 | 4,122 |
| LLVM | 12 | 38.74 | 43.03 | 27.08 | 4,130 | 4,120 |
| source | 10 | 45.11 | 44.77 | 39.13 | 3,061 | 3,052 |
| source | 12 | 34.10 | 35.11 | 31.28 | 3,060 | 3,051 |
| Thesaurus | 10 | 44.14 | 44.84 | 42.71 | 3,977 | 3,969 |
| Thesaurus | 12 | 33.21 | 32.89 | 24.95 | 3,977 | 3,968 |
| log | 10 | 21.14 | 21.41 | 17.92 | 4,002 | 3,995 |
| log | 12 | 16.77 | 16.26 | 12.53 | 4,005 | 3,998 |

Streaming rates use 4 KiB input chunks, a 4 MiB window and three verified
round trips per model. The entries give previous and revised encoding
rates in MiB per elapsed second, excluding file I/O.

| Input | Level | Callbacks | Workspace | Filter |
| --- | ---: | ---: | ---: | ---: |
| Records | 10 | 46.83 → 46.23 | 44.00 → 48.26 | 49.92 → 54.02 |
| Records | 12 | 47.59 → 41.95 | 49.01 → 39.51 | 42.50 → 45.00 |
| Bash | 10 | 28.10 → 25.94 | 32.46 → 33.57 | 30.65 → 27.53 |
| Bash | 12 | 23.89 → 28.27 | 26.17 → 27.64 | 26.62 → 23.67 |
| Source | 10 | 43.83 → 42.45 | 45.74 → 50.65 | 42.55 → 45.06 |
| Source | 12 | 33.55 → 39.63 | 34.30 → 39.73 | 31.28 → 41.09 |

The four smaller executables saved about 1,544 minor page faults
per process. With 4 KiB pages the 6 MiB of unused table capacity
corresponds to 1,536 pages. The workspace still reserves the same
capacity. Larger files that used the whole table saw little change
in page faults.

The host load varied considerably. A repeat with 15 runs per encoder
gave these medians in MiB/s. The input named zstd is the executable
being compressed. Stock refers to the reference encoder.

| Input | Level | Previous | Ada | Stock |
| --- | ---: | ---: | ---: | ---: |
| Bash | 10 | 29.20 | 32.03 | 29.01 |
| Bash | 11 | 27.42 | 30.47 | 22.15 |
| Bash | 12 | 26.12 | 28.58 | 22.57 |
| zstd | 10 | 32.26 | 36.76 | 36.36 |
| zstd | 11 | 27.32 | 31.89 | 29.03 |
| zstd | 12 | 25.89 | 29.15 | 28.67 |

Both level-10 files trailed stock on the first run and finished ahead
on the repeat. Both improved over the previous Ada build in each run.

Five alternating-order pairs of single streaming round trips put
Bash level 10 at 25.61 → 27.92 MiB/s for callbacks, 28.13 → 28.11 for
workspace and 25.91 → 28.76 for filters. The level-12 records slowdown
did not recur. Level-10 records still fell from 59.41 to 55.29 MiB/s
with a workspace. The file gains did not carry over to every stream.

### Release comparison with specialized lazy searches

These GNAT 15.2 release builds use the same search rules. The revised
build selects a regular, large-window binary or large-window text
search once per block. The following comparison used CPU 3, 4 MiB
windows and 4 KiB input chunks. Each of five pairs ran the previous
and revised builds in alternating order. Each process verified one
round trip per model. The entries are median ratios of revised to
previous encoding throughput within pairs. Above 1 means faster.

| Input | Level | Callbacks | Workspace | Filter |
| --- | ---: | ---: | ---: | ---: |
| Records | 10 | 1.0629 | 1.0536 | 1.0620 |
| Records | 12 | 1.0244 | 1.0374 | 1.0786 |
| LLVM | 10 | 1.1672 | 0.9191 | 1.4749 |
| LLVM | 12 | 0.9038 | 1.0549 | 1.2191 |
| Bash | 10 | 0.8554 | 0.9004 | 0.9833 |
| Bash | 12 | 0.8573 | 0.8637 | 0.9519 |
| Source | 10 | 0.4280 | 0.5556 | 0.5149 |
| Source | 12 | 0.9740 | 0.9333 | 0.9803 |

File encoding medians in MiB/s include process startup and I/O. Runs
used the previous six files, rotated the order of the three encoders
and used nine runs on Bash and source and five on each larger input.
The harness compared the first two Ada frames for each input and level
byte for byte and verified each encoder's first result with stock.

| Input | Level | Previous | Ada | Stock 1.5.5 |
| --- | ---: | ---: | ---: | ---: |
| Records | 10 | 14.09 | 13.62 | 14.89 |
| Records | 11 | 20.55 | 16.61 | 9.16 |
| Records | 12 | 25.34 | 25.31 | 16.31 |
| LLVM | 10 | 44.31 | 45.79 | 41.73 |
| LLVM | 11 | 29.34 | 29.05 | 18.70 |
| LLVM | 12 | 28.33 | 27.80 | 18.05 |
| Bash | 10 | 23.06 | 22.50 | 22.26 |
| Bash | 11 | 24.48 | 24.66 | 18.34 |
| Bash | 12 | 23.14 | 22.30 | 18.51 |
| Source | 10 | 27.83 | 26.75 | 23.31 |
| Source | 11 | 24.08 | 24.76 | 21.08 |
| Source | 12 | 30.94 | 29.51 | 29.80 |
| Thesaurus | 10 | 38.70 | 40.15 | 33.22 |
| Thesaurus | 11 | 21.26 | 21.13 | 19.66 |
| Thesaurus | 12 | 25.89 | 28.28 | 22.66 |
| Log | 10 | 23.50 | 24.71 | 22.81 |
| Log | 11 | 16.83 | 15.81 | 13.78 |
| Log | 12 | 10.95 | 12.31 | 7.76 |

The earlier 7% workspace drop on level-10 records did not recur when
the two earlier binaries were retested in alternating order. Their
workspace medians were 28.28 and 28.95 MiB/s. The specialized search
then gained 5.4% on the preceding build in the paired comparison above.
The file result on the same input was slower. These timings varied
with host load, including large swings between runs of the same binary.

A repeat on the smaller files used seven pairs and three verified
round trips per process. The large level-10 source slowdown did not
recur. Level 12 still showed small losses across all three models
on both files. Ratios use the same convention as above.

| Input | Level | Callbacks | Workspace | Filter |
| --- | ---: | ---: | ---: | ---: |
| Bash | 10 | 1.0404 | 1.0010 | 1.0016 |
| Bash | 12 | 0.9645 | 0.9863 | 0.9619 |
| Source | 10 | 1.0063 | 1.0096 | 0.9783 |
| Source | 12 | 0.9936 | 0.9850 | 0.9855 |

### Release comparison after removing redundant match bounds checks

The lazy parser now relies on the candidate and lookahead bounds
inside two byte comparisons. It still checks distant positions before
reading them. The GNAT 15.2 release builds produced byte-identical
frames on all 18 file comparisons at levels 10 through 12.

With the same 4 MiB window, CPU 3 and rotating encoder order as above,
the revised build was faster than the preceding build in 15 of 18
comparisons and faster than stock 1.5.5 in 15 of 18. The table shows
the two target cases and all three cases where stock led. Rates are
median MiB/s over nine runs on Bash and source and five elsewhere.

| Input | Level | Previous | Revised | Stock |
| --- | ---: | ---: | ---: | ---: |
| Records | 10 | 26.32 | 26.79 | 26.18 |
| Source | 12 | 18.57 | 19.19 | 18.53 |
| Bash | 10 | 14.98 | 15.85 | 17.26 |
| Thesaurus | 11 | 14.57 | 11.98 | 12.54 |
| Log | 10 | 11.63 | 10.60 | 11.61 |

Host load changed considerably. Repeating the three losses gave
32.49 versus 27.76 MiB/s on Bash (15 runs), 34.77 versus 26.13
on the thesaurus and 18.96 versus 16.58 on logs (seven runs each),
revised versus stock. Logs still trailed the previous Ada build
at 19.76 MiB/s. The reversals make a general speed ranking unreliable.

At levels 6 through 9 with the same window and five runs each, the
revised encoder beat the previous build in 10 of 12 file cases on
Bash, source and records. Stock led all 12. For example, level-9
records rose from 39.31 to 43.23 MiB/s against 63.39 for stock.
The Ada frame was 6,894,859 bytes against 7,488,018 for stock.
All 12 pairs of Ada frames matched byte for byte.

Streaming ratios below compare revised to previous encode throughput
within alternating pairs using 4 KiB chunks. Records and LLVM used five
pairs with one verified round trip per process and model. The smaller
files used a repeat with seven pairs and three round trips. Level-12
source filters slowed in both runs, by 1.6% initially and 5.3% on repeat.

| Input | Level | Callbacks | Workspace | Filter |
| --- | ---: | ---: | ---: | ---: |
| Records | 10 | 1.0404 | 1.0322 | 1.0234 |
| Records | 12 | 1.0506 | 1.0344 | 1.0636 |
| LLVM | 10 | 1.0480 | 1.0641 | 1.1675 |
| LLVM | 12 | 0.9533 | 1.0211 | 1.1356 |
| Bash | 10 | 1.0383 | 1.0401 | 1.0166 |
| Bash | 12 | 1.0891 | 1.0884 | 1.0822 |
| Source | 10 | 1.0965 | 1.2054 | 1.0028 |
| Source | 12 | 0.9983 | 1.1212 | 0.9470 |

### Levels 6–9 with compact history and binary pair sampling

For lazy compression with at least a 2 MiB window and no cancellation
callback, that build started with 2 MiB of the reserved distant table
and prefetches the next likely slot. It rebuilds the full index after
1.5 MiB of distant history. With 4 or 8 MiB windows the full index
samples two adjacent positions out of four on binary input. Text
retains uniform spacing. Applying pair sampling to text increased log
size by about 4.8% in a trial.

GNAT 15.2 release builds and single-threaded stock 1.5.5 ran on CPU 3
with a 4 MiB window. The table shows median file encoding rates in MiB/s,
including startup and file I/O, with rotating order and nine runs on
Bash and source and five elsewhere. Size change compares the new Ada
frame with the previous Ada frame. Stock decoded the first frame from
each encoder for each case and the harness checked the decoded bytes.

| Input | Level | Previous | Revised | Stock | Size change |
| --- | ---: | ---: | ---: | ---: | ---: |
| Bash | 6 | 16.72 | 22.20 | 27.34 | -0.003% |
| Bash | 7 | 15.61 | 19.84 | 24.53 | -0.010% |
| Bash | 8 | 15.77 | 20.19 | 22.82 | -0.009% |
| Bash | 9 | 14.36 | 17.07 | 20.13 | -0.019% |
| Source | 6 | 35.01 | 42.31 | 43.62 | +0.045% |
| Source | 7 | 33.35 | 39.66 | 37.65 | +0.052% |
| Source | 8 | 31.71 | 38.05 | 33.54 | +0.045% |
| Source | 9 | 30.47 | 34.69 | 30.03 | +0.036% |
| Records | 6 | 29.43 | 31.75 | 54.55 | -10.475% |
| Records | 7 | 21.35 | 26.78 | 39.95 | -10.475% |
| Records | 8 | 28.79 | 30.83 | 48.39 | -10.475% |
| Records | 9 | 28.97 | 34.50 | 48.83 | -10.162% |
| LLVM | 6 | 30.93 | 33.62 | 46.00 | +0.002% |
| LLVM | 7 | 30.68 | 32.62 | 39.77 | +0.006% |
| LLVM | 8 | 31.59 | 33.85 | 35.53 | +0.002% |
| LLVM | 9 | 27.42 | 29.30 | 33.67 | +0.015% |
| Log | 6 | 15.41 | 17.50 | 24.98 | +0.005% |
| Log | 7 | 20.71 | 22.22 | 21.64 | +0.005% |
| Log | 8 | 27.54 | 28.30 | 25.22 | +0.003% |
| Log | 9 | 26.38 | 28.18 | 23.24 | +0.004% |

Streaming entries are median ratios of revised to previous encode
throughput across five alternating pairs with 4 KiB input chunks.
Each process verified three round trips per model on Bash and source
and one on records. Values above 1 indicate a speedup.

| Input | Level | Callbacks | Workspace | Filter |
| --- | ---: | ---: | ---: | ---: |
| Bash | 7 | 1.3644 | 1.2899 | 1.4003 |
| Bash | 9 | 1.2415 | 1.3089 | 1.4332 |
| Source | 7 | 1.2732 | 1.1439 | 1.2421 |
| Source | 9 | 1.3064 | 1.2781 | 1.3591 |
| Records | 7 | 1.2341 | 1.2259 | 1.2325 |
| Records | 9 | 1.2260 | 1.2140 | 1.1886 |

The revised build led the preceding build in all 20 file cases and
all 18 streaming comparisons. It led stock in six file cases. The
largest remaining speed gap was on records, where the revised encoder
also produced smaller frames. At level 6 it wrote 6,200,153 bytes
against 9,440,665 for stock. Host load varied during the measurements,
so small differences may fall within timing noise. Control runs at
levels 10 and 12 on Bash, source and records produced byte-identical
frames across the two Ada builds.

### Sampling long histories before a full match search

Levels 6–9 now use the same raw-block check as levels 10–12 with
windows of at least 2 MiB. The encoder samples up to 4 MiB of retained
history. A tag in the existing sample table rejects unrelated entries
before a byte comparison. Beyond 1 MiB of history, a distant four-byte
hit needs four more matching bytes when available. Matches in the
current and preceding blocks still use four bytes.

These GNAT 15.2 release builds ran on CPU 3 against single-threaded
stock 1.5.5 with a 4 MiB window. Noise is the first 3 MiB of the
records input, where all 24 blocks were stored raw. The table shows
median file encoding throughput in MiB/s over five runs per encoder
with rotating order, including startup and file I/O.

| Input | Level | Previous | Revised | Stock |
| --- | ---: | ---: | ---: | ---: |
| Noise | 6 | 47.57 | 334.77 | 256.34 |
| Noise | 7 | 49.85 | 337.21 | 228.49 |
| Noise | 8 | 54.44 | 337.95 | 228.70 |
| Noise | 9 | 44.96 | 320.83 | 190.69 |
| Records | 6 | 37.28 | 45.84 | 59.40 |
| Records | 7 | 35.96 | 43.43 | 53.27 |
| Records | 8 | 35.82 | 44.00 | 50.21 |
| Records | 9 | 33.91 | 41.71 | 46.90 |

Including Bash, source, LLVM and logs, the revised build led the
previous one in 18 of 24 file comparisons and stock in 10 of 24.
The two Ada builds produced identical bytes in those 24 cases and
six control cases at levels 10 and 12 on Bash, source and records.
Stock decoded each encoder's first result for every input and level.

Streaming entries are median ratios of revised to previous encode
rates within alternating pairs using 4 KiB input chunks. Values above
1 indicate a speedup. Noise and records used five pairs with three
and one verified round trips per process and model respectively.

| Input | Level | Callbacks | Workspace | Filter |
| --- | ---: | ---: | ---: | ---: |
| Noise | 7 | 12.3894 | 15.0613 | 16.2426 |
| Noise | 9 | 13.8072 | 16.6936 | 18.0457 |
| Records | 7 | 1.2068 | 1.2356 | 1.1611 |
| Records | 9 | 1.2163 | 1.1994 | 1.1553 |

Results varied with host load. Level-7 source fell from 55.08 to
43.04 MiB/s in the initial nine-run file comparison. A 15-run repeat
after the test suites finished gave 78.03 and 79.60 MiB/s respectively.
The level-9 Bash filter ratio reached 0.8385 in a seven-pair run.
A nine-pair repeat gave 0.9923 for callbacks, 1.0049 for workspace
and 1.0040 for filters. Both Bash runs used five round trips per process
for streaming. The small inputs showed no consistent streaming gain.

### Updating match history after a window slide

The encoder checks the source and destination ranges once when moving
the previous block's links. GNAT 15.2 generated vector instructions for
both the head and link updates in the x86-64 release build. Levels 6–9
also prefetch the next likely distant slot after a binary match when
the full paired index is active.

The following file comparisons used CPU 3, rotating encoder order and
single-threaded stock 1.5.5 with the same window as Ada. Rates are
median MiB/s including process startup and I/O over nine runs on Bash
and source and five on larger files. At the default 128 KiB window the
revised build led stock in all 12 cases and the previous build in 10.

| Input | Level | Previous | Revised | Stock |
| --- | ---: | ---: | ---: | ---: |
| Bash | 6 | 49.94 | 41.87 | 33.18 |
| Bash | 7 | 38.36 | 42.26 | 33.11 |
| Bash | 8 | 34.54 | 35.09 | 28.58 |
| Bash | 9 | 29.09 | 30.07 | 28.68 |
| LLVM | 6 | 75.58 | 85.10 | 63.24 |
| LLVM | 7 | 65.27 | 76.89 | 64.01 |
| LLVM | 8 | 67.78 | 71.07 | 49.44 |
| LLVM | 9 | 53.18 | 54.76 | 40.51 |
| Source | 6 | 57.68 | 63.57 | 46.28 |
| Source | 7 | 67.59 | 68.82 | 59.08 |
| Source | 8 | 67.37 | 73.26 | 52.24 |
| Source | 9 | 61.42 | 55.66 | 39.51 |

With a 4 MiB window the revised build led the previous build in 16 of
20 file cases and stock in seven. On records it gained 3–12% over the
previous build and trailed stock at all four levels. LLVM gained 4–10%
and led stock only at level 8. Bash trailed stock at all four levels.
The harness compared the two Ada encoders byte for byte and verified
each encoder's first frame with stock. All 32 file cases, six controls
at levels 10 and 12 and 150 checks spanning five windows and six
compression levels produced identical bytes across the Ada builds.

The following streaming results are median ratios of revised to
previous encode throughput. They use five alternating pairs with one
verified round trip per process and model and 4 KiB input chunks.

| Window | Input | Level | Callbacks | Workspace | Filter |
| --- | --- | ---: | ---: | ---: | ---: |
| 128 KiB | LLVM | 7 | 1.1540 | 1.0540 | 1.0898 |
| 128 KiB | LLVM | 9 | 1.1248 | 1.1603 | 1.1346 |
| 4 MiB | LLVM | 7 | 1.1311 | 1.0436 | 1.0370 |
| 4 MiB | LLVM | 9 | 1.1276 | 1.0659 | 1.1182 |
| 4 MiB | Records | 7 | 1.0449 | 1.0926 | 1.0933 |
| 4 MiB | Records | 9 | 1.0835 | 1.0839 | 1.0550 |

Host load varied. The two 128 KiB file regressions reversed in a
15-run repeat after validation finished. Bash level 6 went from
67.63 to 72.44 MiB/s and source level 9 from 78.22 to 83.66 MiB/s.
Repeating Bash streaming with seven pairs and three round trips per
process at levels 7 and 9 gave gains of 2–7% at 128 KiB. At 4 MiB,
callbacks were within 0.2%, while workspace and filter rates fell
by 1.8–4.3%.

### Distant history at levels 6–9

With a window of at least 2 MiB and no cancellation callback, these
levels now start with 1 MiB of the reserved distant table. Sampling
every other position halves the slots needed for the same average
occupancy. The encoder still switches to the full table after 1.5 MiB
of distant history. It prefetches two probes ahead during literal runs.
Each four-byte slot holds a 28-bit position and a four-bit hash tag.

GNAT 15.2 release builds ran on CPU 3 against single-threaded stock
1.5.5 with a 4 MiB window. The table shows median file encoding rates
in MiB/s over nine runs on Bash and source and five elsewhere. Order
rotated across runs. Stock decoded the first frame from each encoder
for every case and the harness checked the decoded bytes. The last
column shows the size change from the previous Ada frame in bytes.

| Input | Level | Previous | Revised | Stock | Byte change |
| --- | ---: | ---: | ---: | ---: | ---: |
| Bash | 6 | 56.24 | 59.43 | 59.10 | 59 |
| Bash | 7 | 47.93 | 52.14 | 48.19 | 19 |
| Bash | 8 | 51.91 | 55.11 | 50.44 | 27 |
| Bash | 9 | 38.87 | 40.61 | 36.99 | 0 |
| Source | 6 | 83.16 | 93.80 | 83.46 | 150 |
| Source | 7 | 78.87 | 81.65 | 67.35 | 76 |
| Source | 8 | 67.92 | 72.58 | 57.11 | 76 |
| Source | 9 | 65.67 | 68.32 | 52.11 | 80 |
| Records | 6 | 65.79 | 69.52 | 90.11 | 0 |
| Records | 7 | 63.79 | 70.48 | 76.36 | 0 |
| Records | 8 | 69.29 | 73.64 | 83.12 | 0 |
| Records | 9 | 69.11 | 72.25 | 68.57 | 0 |
| LLVM | 6 | 79.78 | 77.19 | 93.74 | 1388 |
| LLVM | 7 | 72.66 | 75.45 | 83.22 | 1268 |
| LLVM | 8 | 71.08 | 75.85 | 70.62 | 1237 |
| LLVM | 9 | 58.99 | 62.60 | 60.52 | 1024 |
| Log | 6 | 57.51 | 57.41 | 72.14 | 97 |
| Log | 7 | 52.74 | 55.66 | 52.60 | 49 |
| Log | 8 | 44.70 | 45.96 | 37.62 | 25 |
| Log | 9 | 50.67 | 51.66 | 39.01 | 21 |

The revised build led the previous build in 18 of 20 cases and stock
in 14. Frames changed on all inputs except records. The largest relative
increase was 0.0642% on source at level 6. With the default 128 KiB
window, all 12 cases on Bash, LLVM and source beat stock and produced
byte-identical frames across Ada builds.

The following ratios compare revised to previous encode throughput
within five alternating pairs using 4 KiB input chunks and a 4 MiB
window. Each process verified three round trips per model on Bash
and one on larger inputs.

| Input | Level | Callbacks | Workspace | Filter |
| --- | ---: | ---: | ---: | ---: |
| Bash | 7 | 0.9311 | 1.0813 | 1.1759 |
| Bash | 9 | 1.1033 | 1.0069 | 1.0227 |
| LLVM | 7 | 1.0121 | 1.1077 | 1.0621 |
| LLVM | 9 | 1.0925 | 1.0136 | 0.9816 |
| Records | 7 | 1.0710 | 1.0830 | 1.1052 |
| Records | 9 | 1.0030 | 1.0947 | 1.0682 |

Timings varied with host load. A 13-run repeat on Bash and source at
4 MiB beat the previous build in all eight cases and stock in seven.
Bash level 6 reached 60.64 MiB/s against 61.09 for stock. The initial
Bash callback loss reversed in a repeat with seven pairs and five
round trips per process. All six Bash streaming ratios then ranged
from 1.0353 to 1.0589. At 128 KiB, the initial 6.6% loss on LLVM at
level 8 disappeared in a nine-run repeat at 129.88 MiB/s for both
Ada builds.

### Binary match sampling at levels 6–10

When the parser skips two bytes per probe, an index containing only
even positions can miss every match in an odd-offset copy. At levels
6–10 the cached lazy search now indexes adjacent pairs when sampling
binary history with an even stride. At levels 6–8 with a 4 MiB window,
once distant history exceeds 1.5 MiB, the encoder samples two positions
per eight bytes and uses a 4 MiB table. This halves both the number of
insertions and the active table size for that phase. A preallocated
workspace can still reserve more memory.

In a level 6 test with a 64 MiB window, appending a 256 KiB copy to
2,097,151 random bytes produced a 2,097,240-byte frame. The previous
sampling pattern produced 2,359,363 bytes. Stock decoded all 144
shifted-copy cases across six window sizes, including copies beyond
the requested window.

The following GNAT 15.2 release measurements used CPU 2 and the same
rotating order and file verification as the preceding comparison.
Rates are median MiB/s over five runs with a 4 MiB window. The last
column compares revised and previous Ada frame sizes.

| Input | Level | Previous | Revised | Stock 1.5.5 | Size change |
| --- | ---: | ---: | ---: | ---: | ---: |
| Records | 6 | 60.21 | 73.83 | 77.97 | +3.85% |
| Records | 7 | 56.45 | 76.62 | 68.68 | +3.85% |
| Records | 8 | 59.49 | 66.47 | 64.36 | +3.85% |
| LLVM | 6 | 59.91 | 75.88 | 78.15 | +0.50% |
| LLVM | 7 | 63.56 | 75.09 | 69.03 | +0.47% |
| LLVM | 8 | 68.31 | 79.15 | 61.55 | +0.46% |

Records frames remained 24–32% smaller than stock. LLVM frames were
4.6–5.7% larger. Across Bash, source, records, LLVM and log at levels
6–9, Ada led stock in 13 of 20 file cases at 4 MiB. With the default
128 KiB window, Ada led in all 12 cases on Bash, LLVM and source,
with byte-identical frames between Ada builds.

With 4 KiB input chunks and a 4 MiB window, all 18 combinations of
callbacks, workspace and filter at levels 6–8 on records and LLVM
improved over the previous Ada build. Median paired throughput gains
ranged from 10.0% to 30.1% for records and 1.6% to 22.9% for LLVM.
Each of five alternating pairs verified one round trip per model.

Host load affected the timings. A seven-run repeat on records and LLVM
improved on the previous build in all six file cases and beat stock in
four. Records level 8 reached 76.16 MiB/s against 76.35 for stock.
LLVM level 6 reached 91.45 against 91.84. In a 13-run repeat on Bash
and source at levels 6–9, 10 and 12, only Bash level 6 trailed stock
at 56.93 against 58.46 MiB/s.

Bash streaming slowed compared with the previous Ada build. With
seven alternating pairs and five round trips per process at levels
6–8, callbacks lost 4.8–7.6% and workspace and filter lost 0.8–2.1%.

### Initial binary history at levels 6–8

With a 4 MiB window and no cancellation callback, the binary matcher
now samples two adjacent positions per eight bytes from the start
of distant history. Its initial active table shrinks from 1 MiB to
512 KiB. The reserved capacity is unchanged. After 1.5 MiB of distant
history, the encoder rebuilds the 4 MiB table from retained bytes.
Both phases prefetch the next likely match after a successful probe.

To check the transition, a 256 KiB copy starting at offset 60,003
was appended to eight random prefixes of 1,441,791 to 1,835,009 bytes.
At levels 6–9, all 32 frames were 74–86 bytes larger than their
uncompressed prefixes, including framing. Stock decoded each frame
and the output matched the original bytes.

On Bash, GNAT 15.2 release builds ran with 4 KiB input chunks, a
4 MiB window and five verified round trips per process. The initial
seven-pair run on CPU 2 improved in eight of nine streaming cases
under varying host load. The table shows median paired encoding
throughput changes versus the preceding build over nine alternating
pairs on CPU 8 after the test suites finished. The last column gives
the compressed size change in bytes for each streaming model.

| Level | Callbacks | Workspace | Filter | Byte change |
| --- | ---: | ---: | ---: | ---: |
| 6 | +14.01% | +18.05% | +7.79% | +957 |
| 7 | +8.45% | +3.31% | +3.54% | +903 |
| 8 | +8.23% | +9.51% | +0.70% | +876 |

Compared directly with the earlier build from before the alignment
fix, Bash gained in seven of nine cases on CPU 2. Level 7 and 8
callbacks still trailed by 2.64% and 0.06% respectively.

The file comparison used Bash, OpenSSL, zstd, tmux, GPG, tcpdump,
systemctl and w3m executables. Each level from 6 through 8 ran
11 times in rotating order with a 4 MiB window. Stock 1.5.5 ran
single-threaded and verified the first output of each encoder.
The table counts wins across 24 cases and reports the median of
the per-case wall-clock throughput changes.

| CPU | Wins vs previous | Median change | Wins vs stock | Median change |
| --- | ---: | ---: | ---: | ---: |
| 3 | 21 | +6.27% | 7 | −7.02% |
| 8 | 24 | +10.82% | 21 | +15.08% |

Frame sizes grew by at most 0.154% versus the preceding build. On
CPU 8, the remaining losses to stock were tmux, GPG and w3m at
level 6. The large spread between runs under different host loads
makes the stock comparisons sensitive to scheduling.

On CPU 2 the broader 4 MiB file run on Bash, source, records, LLVM
and log led the previous build in 11 of 15 cases and stock in three.
Streaming on records and LLVM showed mixed results. All six level 8
streaming cases initially slowed and then improved in repeats on
CPUs 8 and 3 respectively. Records frame sizes were unchanged and
LLVM sizes changed by at most 12 bytes across levels 6–8. The 12
default-window file cases produced identical bytes across Ada builds.

### Specializing binary match searches at levels 6–8

When the paired history index is active, the encoder can decide once
per block that the window covers the entire local chain and that the
distant index uses eight-byte keys. The specialized search skips the
per-probe checks for other modes. It uses the same sampling positions,
search depths and match choices as the previous build.

The table shows percentage reductions in user-space instructions
reported by `perf stat` for one file encode per GNAT 15.2 release
build on CPU 13 with a 4 MiB window. Branch counts fell by 6.8–11.6%
across these cases. Instruction counts help separate changes in work
from timing variation under load.

| Input | Level 6 | Level 7 | Level 8 |
| --- | ---: | ---: | ---: |
| tmux | 6.96% | 6.74% | 6.83% |
| GPG | 7.30% | 7.06% | 7.15% |
| w3m | 8.73% | 8.48% | 8.62% |
| LLVM | 6.08% | 5.92% | 6.02% |
| Records | 8.87% | 8.70% | 8.88% |

On the same eight executables as the preceding comparison, each case
used 13 runs per encoder on CPU 8 in rotating order with a 4 MiB
window. Stock 1.5.5 ran single-threaded. The two Ada builds produced
identical frames and stock verified the decoded bytes. The table
shows wins out of eight and the median per-input throughput change.

| Level | Wins vs previous | Median change | Wins vs stock | Median change |
| --- | ---: | ---: | ---: | ---: |
| 6 | 7 | +4.37% | 5 | +4.61% |
| 7 | 6 | +2.06% | 4 | +7.01% |
| 8 | 5 | +6.81% | 6 | +21.89% |

On LLVM and records at levels 6–8 with seven runs, the revised build
led the previous build in all six cases and stock in five. The level
6 LLVM timing was unusually variable. A 15-run repeat at that level
put LLVM at 39.99 MiB/s against 40.30 for stock and records at 53.07
against 54.64. At the default 128 KiB window the frames remained
identical across Ada builds and all 12 cases on Bash, LLVM and source
at levels 6–9 led stock.

With 4 KiB input chunks and a 4 MiB window, 17 of 24 streaming cases
improved over the previous Ada build. Median paired throughput rose
3.8% across cases, with individual changes from −7.0% to +18.8%.
CPU 13 ran seven alternating pairs per case using callbacks,
workspace and filter. Each process verified three round trips for
tmux, GPG, w3m and Bash and one for LLVM and records. All inputs ran
at level 6 and Bash also ran at levels 7 and 8. Frame sizes matched
between builds in all cases.

A 21-run level 6 repeat on CPU 8 after the native tests finished
improved on the previous build in all eight executable cases
(median +3.14%) and led stock in seven (median +9.53%). Absolute
rates varied substantially with host load. The three inputs that
previously trailed stock at level 6 measured as follows in MiB/s.

| Input | Previous | Revised | Stock 1.5.5 |
| --- | ---: | ---: | ---: |
| tmux | 61.24 | 62.57 | 56.96 |
| GPG | 56.50 | 58.50 | 55.29 |
| w3m | 68.59 | 70.75 | 76.91 |

### Batching local binary keys and specializing level 6

The encoder now reads complete local keys directly when the whole
range has at least eight bytes per position. For binary input, it
indexes four positions per iteration with a fixed shift. Updates
remain in input order so equal keys chain to the same predecessors.
The last zero to three complete keys use the scalar loop. Short keys
and cancellation keep their existing paths. At level 6 the paired
binary search also has a compile-time limit of four local probes,
matching the previous runtime limit.

User-space instruction counts fell by 14.7–18.2% at level 6 and
10.2–14.4% at levels 7 and 8. Branch counts fell by 22.3–33.2%.
These ranges cover tmux, GPG, w3m, LLVM and records, using one
`perf stat` measurement per GNAT 15.2 release build, level and input
on CPU 13 with a 4 MiB window.

On CPU 8, median file encoding throughput over 13 runs led both the
previous build and single-threaded stock 1.5.5 in all 24 cases on
the same eight executables as above. The order rotated on each run.
The table reports median percentage changes across the eight inputs.

| Level | vs previous | vs stock |
| --- | ---: | ---: |
| 6 | +8.43% | +16.90% |
| 7 | +4.50% | +14.92% |
| 8 | +4.17% | +25.00% |

Both comparisons also favored the revised build on LLVM and records
over seven runs at levels 6–8 with a 4 MiB window. The table gives
median MiB/s for these inputs and the level 6 w3m run above.

| Input | Level | Previous | Revised | Stock 1.5.5 |
| --- | ---: | ---: | ---: | ---: |
| w3m | 6 | 65.81 | 71.82 | 70.17 |
| LLVM | 6 | 70.88 | 77.05 | 71.47 |
| LLVM | 7 | 65.49 | 70.96 | 60.43 |
| LLVM | 8 | 66.46 | 70.28 | 52.14 |
| Records | 6 | 76.14 | 84.34 | 82.05 |
| Records | 7 | 60.56 | 65.44 | 56.90 |
| Records | 8 | 66.30 | 74.49 | 60.26 |

At the default 128 KiB window the revised build led both comparisons
in all 12 cases on Bash, LLVM and source at levels 6–9. File frames
matched the previous Ada build byte for byte. Stock decoded the
first frame of each case and the harness checked its contents.

Repeating the preceding 24 streaming cases with the same settings
gave a median 7.84% increase in paired encode throughput. The revised
build led in 23 cases. Bash callbacks at level 8 slowed by 3.87%.
Repeating that level with 13 pairs and five verified round trips per
process put callbacks 0.42% behind, workspace 4.46% ahead and filter
11.91% ahead. Output sizes matched throughout.

Additional seven-run file checks at 4 MiB covered Bash, w3m, source,
LLVM and records. At level 9 the revised build led stock in four
cases, with w3m at 49.66 MiB/s against 49.67. At level 10 it led
stock in all five cases. With an 8 MiB window, LLVM streaming at
levels 6, 9 and 10 improved in all nine combinations of level and
model over five pairs with one round trip per process.

Level 5 still trailed stock in all five file cases. On records it
reached 16.41 MiB/s against 70.08 for stock, producing 6,397,496
bytes against 9,443,823. A separate user-space cycle profile on
this input attributed about 87% of samples to the greedy chain scan.

Repeating level 6 on CPU 8 over 21 runs for the executables and
13 for LLVM and records again favored the revised build in all ten
cases. LLVM reached 100.64 MiB/s against 88.77 for stock and records
reached 98.05 against 87.31. On w3m, the lead was just 71.28 against
70.98. A separate 19-run comparison on CPU 13 reversed that result
at 59.81 against 64.53. The w3m result remains sensitive to host load
and CPU selection.

### Level 5 greedy search with prebuilt chains

Level 5 now uses the prebuilt chain search without lazy lookahead
when cancellation is disabled. The general search still handles
short tails and cancellation. The revised parser can choose different
matches. The largest frame increase in this comparison was 1.62%
on Bash. Source and log frames got smaller.

GNAT 15.2 release builds ran on CPU 8 against single-threaded stock
1.5.5 with a 4 MiB window. The order rotated on each run. Stock decoded
the first frame from each encoder in every case and the harness checked
the decoded bytes. Rates are median MiB/s over nine runs on inputs
under 2 MiB and five on larger inputs. The last column compares the
revised and previous Ada frame sizes.

| Input | Previous | Revised | Stock | Size change |
| --- | ---: | ---: | ---: | ---: |
| tmux | 15.14 | 35.11 | 34.19 | +1.34% |
| GPG | 14.12 | 34.28 | 33.09 | +1.55% |
| w3m | 12.67 | 45.54 | 54.38 | +0.88% |
| Bash | 19.67 | 51.77 | 50.59 | +1.62% |
| OpenSSL | 23.32 | 59.05 | 55.83 | +0.69% |
| zstd | 22.85 | 57.86 | 54.19 | +1.08% |
| tcpdump | 25.07 | 63.42 | 59.97 | +1.03% |
| systemctl | 15.39 | 36.51 | 37.33 | +1.59% |
| Source | 35.15 | 50.49 | 51.73 | -0.38% |
| Records | 11.89 | 43.32 | 42.68 | +0.75% |
| LLVM | 32.39 | 65.43 | 59.90 | +1.60% |
| Log | 34.80 | 39.90 | 48.50 | -1.82% |

Median throughput across the 12 per-input ratios was 2.48 times the
previous build. The revised build beat stock in eight cases. On records
it produced 6,445,313 bytes against 9,443,823 for stock. At the default
128 KiB window the revised build led both comparisons on all five
inputs tested (Bash, w3m, source, records and LLVM).

On CPU 13, user-space instruction counts measured by `perf stat`
fell by 31–55% on tmux, GPG, w3m, LLVM and records. Branch misses
fell by 29–74%. Each measurement used one encode per build and input.

All 18 streaming cases improved over the previous Ada build.
The median of the paired encode ratios was 3.03, ranging from
1.83 to 5.53. CPU 13 ran five alternating pairs with 4 KiB input
chunks and a 4 MiB window. Each process verified three round trips
per model on tmux, GPG, w3m and Bash and one on LLVM and records.
The models were callbacks, workspace and filter.

On Bash, w3m and LLVM at levels 6–10, all 15 Ada file comparisons
produced byte-identical frames. The revised build led stock in
12 cases. The three slower cases were w3m at levels 6, 7 and 9.

A nine-run repeat on CPU 8 after the native tests finished again
led the previous build in all 12 level 5 file cases (median 2.57×)
and stock in eight. The losses shifted to w3m, records, LLVM and
log. Host load varied between runs. Log and w3m trailed stock in
both comparisons.

### Level 5 text history and local key batching

In this comparison at level 5 with a 4 MiB window, five-byte local keys
and no cancellation callback, the distant table expanded from 1 MiB to
2 MiB after 1.5 MiB of distant history. The previous build expanded
to 8 MiB. The smaller table keeps the same sampling rate but can
discard older matches sooner. A prepared workspace can still reserve
the larger capacity.

Prebuilt chains now batch four positions for both four-byte and
five-byte local keys. For a four-byte key the encoder uses a 32-bit
multiply to compute the same slot. A left shift of 32 bits in the
original expression discarded the upper half of the input word.
The two implementations produced identical frames in all 300 LLVM
comparisons spanning five window sizes, six input lengths and ten
levels.

The following GNAT 15.2 release results use CPU 8 and a 4 MiB window.
Each level 5 case ran seven times in rotating order. The table shows
median file encoding throughput in MiB/s and the change in compressed
size from the previous Ada build. Single-threaded stock 1.5.5 decoded
the first frame from each encoder for comparison with the input.

The first run overlapped compilation and the boundary checks. The
repeat started after both finished. Both runs used the same files,
settings and rotating order. All rates below are wall-clock medians.

| Input | First previous | First revised | First stock | Repeat previous | Repeat revised | Repeat stock | Size change |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Log | 14.89 | 12.67 | 28.70 | 31.06 | 41.84 | 41.60 | +2.50% |
| oui.txt | 21.32 | 16.78 | 23.43 | 50.52 | 59.68 | 72.18 | +0.75% |
| LICENSES.chromium.html | 53.18 | 99.60 | 142.95 | 129.45 | 173.32 | 328.89 | +0.41% |
| typescript.js | 39.85 | 46.41 | 52.26 | 52.96 | 59.16 | 65.26 | +0.31% |
| validusage.json | 52.47 | 72.70 | 104.39 | 139.28 | 163.30 | 171.27 | +0.20% |
| BidiTest.txt | 43.08 | 50.10 | 59.00 | 98.58 | 108.23 | 128.71 | −0.17% |

The revised build led the previous build in four of six cases in the
first run and all six in the repeat. The median of the six throughput
changes in the repeat was +17.7%. Only the log exceeded stock speed
in the repeat. Its frame grew from 3,217,179 to 3,297,527 bytes,
still smaller than stock's 3,539,640 bytes.

The preceding 12-input level 5 file comparison also ran on CPU 8
with the same run counts as before. Ten cases improved over the
previous build and eight led stock. Only the log frame changed.
The five default-window file cases and all 15 level 6–10 file cases
produced byte-identical frames across Ada builds.

Across 21 streaming cases, 14 improved against the previous build in
the first run and 16 in the repeat. Median paired throughput changes
were +1.60% and +2.77%. These used the previous section's settings
with the log added at one round trip per process. On the repeat the
log gained 28.0% with callbacks, 15.9% with workspace and 27.6% with
filter. Records slowed by 0.8–6.6% across these models.

After the native tests finished, an 11-run check on CPU 8 at 4 MiB
put the log at 40.29 MiB/s against 33.17 previously and 43.56 for
stock. On w3m, the new build reached 60.60 against 62.29 previously
and 61.70 for stock. Neither input consistently beat stock. A separate
11-run check on CPU 13 at the default window led both comparisons on
all five inputs, including Bash and LLVM. The median gain over the
previous build at that window was 1.5%.

### Keeping a single distant table for level 5 text

With five-byte local keys, a 4 MiB window and no cancellation callback,
level 5 now uses 1 MiB of distant slots throughout the frame. This
avoids replaying 1.5 MiB of retained history when the table grows.
Sampling every fourth position halves the insertions and keeps the
same average number of positions per slot at a full window. After 18
literals the parser probes every third byte, reaching all four
alignments. Prepared workspaces can still reserve larger tables.

Keeping the old sampling rate with the smaller table lost part of a
32 KiB copy near the window limit after a slide. The four-byte stride
restored the previous frame sizes in all 16 checks, covering four
alignments after prefixes of 2 MiB, 4 MiB, 4 MiB plus one byte and
6 MiB. Stock decoded each frame and the decoded bytes matched the input.

These GNAT 15.2 release results use seven runs per case in rotating
order on CPU 8. Rates are median MiB/s for single-threaded level 5
file encoding at 4 MiB. The size change compares the two Ada builds.
Stock 1.5.5 decoded the first frame from each encoder in every case.

| Input | Previous | Revised | Stock | Size change |
| --- | ---: | ---: | ---: | ---: |
| Log | 61.45 | 67.42 | 64.87 | +0.58% |
| oui.txt | 70.17 | 75.31 | 80.35 | +1.29% |
| LICENSES.chromium.html | 181.21 | 221.91 | 337.72 | +2.11% |
| typescript.js | 99.23 | 104.48 | 99.67 | +1.01% |
| validusage.json | 179.72 | 210.29 | 198.18 | +0.67% |
| BidiTest.txt | 106.39 | 118.90 | 128.57 | −2.78% |

All six inputs improved, with a median throughput gain of 10.74%.
The revised build led stock on three. User-space instruction counts
fell by 7.3–23.0% in one `perf stat` measurement per input and build
on CPU 13. Branch misses increased by 1.6–4.1%.

On CPU 13 the log, JSON, HTML and BidiTest files improved in all 12
combinations of input and streaming model. The median gain was 19.08%,
ranging from 6.47% to 28.61%. Each of five alternating pairs used
4 KiB input chunks and one verified round trip per process and model.
The 18 binary streaming cases from the preceding comparisons showed
mixed results, with a median change of −0.49%.

Repeating the 12-input level 5 file comparison at 4 MiB led stock in
nine cases. The source and log frames changed. All ten binary frame
sizes stayed the same. The revised build beat stock in all five
default-window cases and 14 of 15 level 6–10 cases at 4 MiB. Only w3m
level 9 trailed stock in the latter group. Both groups produced
byte-identical frames between Ada builds.

A nine-run repeat on CPU 8 after the native tests finished improved
all six text inputs by a median 13.57% and again beat stock on the
same three. On w3m, the seven-run comparison reached 72.02 MiB/s
against 78.53 previously and 75.62 for stock. The repeat measured
66.13 against 67.89 previously and 64.91 for stock. Repeating the
streaming checks over seven pairs improved 11 of 12 text cases by
a median 13.38% across all 12. The log workspace case fell 1.93%.
The median change on binary inputs was −1.10%.

### Adapting level 5 to long matches

The next revision reduced the local search limit from eight candidates
to six for the same 4 MiB text configuration. It keeps all local links
and halves distant insertions after blocks dominated by long matches.
Sampling local links as well grew the HTML and JSON frames by 15%
and 31% in a trial, so that change was dropped.

The seven-run comparison used the same GNAT 15.2 release setup, CPU 8
and stock 1.5.5 as above. Throughput is median MiB/s including process
startup and file I/O. Frame size changes are relative to the preceding
Ada build.

| Input | Previous | Revised | Stock | Size change |
| --- | ---: | ---: | ---: | ---: |
| Log | 68.90 | 76.37 | 72.20 | +0.05% |
| oui.txt | 84.37 | 87.91 | 85.57 | +0.39% |
| LICENSES.chromium.html | 248.56 | 267.83 | 394.24 | +2.15% |
| typescript.js | 108.02 | 113.40 | 98.77 | +1.41% |
| validusage.json | 223.83 | 243.49 | 207.22 | +3.02% |
| BidiTest.txt | 132.00 | 139.12 | 139.80 | +1.53% |

Median throughput improved 6.57% across these six inputs. HTML still
trailed stock by 32%, though its frame was 4.8% smaller than stock's.
Five alternating pairs on CPU 13 with 4 KiB chunks improved 11 of the
12 text streaming cases above, with a median gain of 5.63%. The log
callback case fell 4.10%. The 18 binary cases changed by a median
+1.02%, with individual changes from −15.59% to +20.31%.

A nine-run file repeat after native tests improved all six text cases
by a median 5.61%. TypeScript and JSON beat stock. The log, oui.txt
and BidiTest trailed by 0.18%, 0.53% and 1.07% respectively. HTML
reached 301.47 MiB/s against 457.92 for stock.

Seven streaming pairs improved all 12 text cases by a median
6.09%. Binary results split evenly, with a median change below 0.1%.

At levels 6–10 the Ada builds produced identical frames on bash, w3m
and LLVM at 4 MiB. The revised build beat stock in 12 of 15 cases.
Only w3m at levels 6, 7 and 9 trailed stock. In an 11-run repeat
on w3m only level 6 still trailed, at 75.59 versus 76.94 MiB/s.

The decoder was unchanged. On CPU 8 both decoders read the same stock
level 6 and 10 frames for the six text files, LLVM and w3m. Seven
alternating runs per case included startup and file I/O and verified
every output byte. Ada led stock in 9 of 16 cases and 11 of 16 on
repeat. LLVM and the log trailed at both levels in both comparisons.
On repeat the largest deficit was on the level 6 log at 462.68 versus
491.18 MiB/s.

### Checking Zstandard index ranges once per batch

The prebuilt local chain now checks the input and link slices before
the insertion loop. The five-byte key folds its fixed shift into the
multiplier. Batched distant insertions use the same eight-byte key as
lookups and check the active table and input spans once. The general
path still handles longer keys and cancellation. Sampling intervals,
collision order and search limits are unchanged.

On CPU 8 the same seven-run GNAT 15.2 release comparison at level 5
and a 4 MiB window gave these median file encoding rates in MiB/s.
Both Ada builds produced byte-identical frames on all six inputs.
Stock 1.5.5 decoded the first frame from each encoder per case.

| Input | Previous | Revised | Stock |
| --- | ---: | ---: | ---: |
| Log | 82.30 | 79.18 | 77.82 |
| oui.txt | 96.01 | 101.34 | 95.57 |
| LICENSES.chromium.html | 273.82 | 318.20 | 412.41 |
| typescript.js | 118.03 | 119.92 | 98.25 |
| validusage.json | 197.09 | 258.04 | 181.41 |
| BidiTest.txt | 139.60 | 145.32 | 149.58 |

The median change was +4.82%. The log slowed by 3.79%. A single
user-space instruction count per build and input on CPU 13 showed
7.64–17.42% fewer instructions and 17.23–44.06% fewer branches.

Five alternating pairs at level 5 on CPU 13 used the same 4 KiB
chunks and three streaming models as before. All 12 text cases
improved, with a median gain of 12.27%. Of the 18 binary cases,
17 improved, with a median gain of 4.84% across all 18.

At levels 6–10 and 4 MiB, the revised build improved all 15 file
cases on bash, w3m and LLVM by a median 5.50% and beat stock on
all 15. It produced smaller frames than stock in two. These runs
used nine samples per encoder for inputs below 2 MiB and five for
larger inputs. The six text inputs above used three samples per
encoder and level. The revised build improved 26 of 30 text cases
by a median 6.10% across all 30, beating stock on 17 and producing
smaller frames than stock on seven. HTML and BidiTest trailed
stock at all five levels. The other deficits were the log at level
6 and oui.txt at levels 6 and 7. Both Ada builds produced identical
frames across all 45 comparisons.

With five alternating pairs per case and one round trip per process
and model, all 30 level 6–10 streaming cases on w3m and oui.txt
improved, with a median gain of 6.41%. The two Ada builds produced
equal frame sizes in all 60 streaming comparisons.

A nine-run level 5 repeat after the native tests improved all six
text files by a median 7.94%. HTML reached 261.83 MiB/s against
223.38 previously and 335.68 for stock. BidiTest reached 105.77
against 103.27 previously and 113.49 for stock. The other four
text cases again beat stock. Binary w3m fell from 51.07 to 50.28
MiB/s in this repeat, with stock at 48.49.

### Batching twelve-byte history keys at levels 10–12

For windows of at least 2 MiB the encoder can now build eight
twelve-byte keys per batch. The last sampled position precedes the
local history block, which supplies the remaining eleven bytes.
Batched insertion and individual lookups use the same key calculation.
The position spacing and collision order are unchanged.

On CPU 8 the GNAT 15.2 release builds and single-threaded stock
1.5.5 ran in rotating order five times each at a 4 MiB window.
All 18 file cases improved over the preceding Ada build by a median
8.67%. Both Ada builds produced identical frames in each case.
Stock decoded the first frame from each encoder per case.

| Level | Median gain over previous Ada | Faster than stock | Smaller than stock |
| --- | ---: | ---: | ---: |
| 10 | 4.88% | 3/6 | 2/6 |
| 11 | 11.73% | 4/6 | 2/6 |
| 12 | 7.31% | 4/6 | 2/6 |

At level 10 the median file encoding rates in MiB/s included startup
and file I/O. Single measurements on CPU 13 showed 8.41–22.07% fewer
user-space instructions and 20.93–46.29% fewer branches.

| Input | Previous | Revised | Stock |
| --- | ---: | ---: | ---: |
| Log | 27.23 | 28.70 | 22.02 |
| oui.txt | 26.15 | 27.29 | 28.16 |
| LICENSES.chromium.html | 96.81 | 114.27 | 158.90 |
| typescript.js | 36.80 | 37.63 | 34.57 |
| validusage.json | 90.19 | 104.27 | 92.18 |
| BidiTest.txt | 27.82 | 28.47 | 36.18 |

A seven-run repeat at level 10 improved all six files by a median
10.62%. The revised build beat stock on four inputs, including
oui.txt. HTML still trailed at 127.97 versus 162.83 MiB/s and
BidiTest at 35.33 versus 40.37 MiB/s. Those two inputs also trailed
stock at levels 11 and 12 in the five-run comparison.

Five alternating pairs on CPU 13 covered oui.txt, HTML, BidiTest
and JSON at levels 10–12 with 4 KiB input chunks. Each process ran
one round trip per streaming model. Frame sizes stayed equal.
Of 36 cases, 32 improved, with a median gain of 9.05% across all 36.
All four slowdowns were on oui.txt, including a 12.04% drop in one
level 11 case. Repeating all nine oui.txt cases with seven pairs on
CPU 8 showed gains from 0.35% to 7.90%, with a median of 4.26%.

### Row matching and skipping long match interiors

The fixed comparison counts how often the Ada file encoder beats
single-threaded stock Zstandard 1.5.5. It covers the same six text
inputs at levels 10, 11 and 12 with a 4 MiB window. The previous and
revised GNAT 15.2 release builds ran alongside stock in rotating
order on CPU 8. Each case uses the median of five runs per encoder,
including startup and file I/O. Stock decoded the first frame from
each encoder in each case and the decoded bytes matched the input.

In this run the previous build beat stock in 12 of 18 cases and the
row matcher build beat stock in 18 of 18. Rates below are MiB/s.

| Input | Level | Previous | Revised | Stock |
| --- | ---: | ---: | ---: | ---: |
| log | 10 | 23.79 | 24.72 | 19.47 |
| log | 11 | 16.32 | 15.30 | 11.32 |
| log | 12 | 15.26 | 14.04 | 10.25 |
| oui.txt | 10 | 28.81 | 28.18 | 23.88 |
| oui.txt | 11 | 21.59 | 21.82 | 18.39 |
| oui.txt | 12 | 20.48 | 20.44 | 16.11 |
| LICENSES.chromium.html | 10 | 115.01 | 212.39 | 153.49 |
| LICENSES.chromium.html | 11 | 101.77 | 222.56 | 119.64 |
| LICENSES.chromium.html | 12 | 97.89 | 229.56 | 101.27 |
| typescript.js | 10 | 38.13 | 38.67 | 34.63 |
| typescript.js | 11 | 24.70 | 24.66 | 21.93 |
| typescript.js | 12 | 25.20 | 26.67 | 20.08 |
| validusage.json | 10 | 105.82 | 103.48 | 91.95 |
| validusage.json | 11 | 95.49 | 97.75 | 72.87 |
| validusage.json | 12 | 92.76 | 100.38 | 67.50 |
| BidiTest.txt | 10 | 29.67 | 37.63 | 37.26 |
| BidiTest.txt | 11 | 18.81 | 37.47 | 24.76 |
| BidiTest.txt | 12 | 15.61 | 36.20 | 20.24 |

Frame size is a separate comparison. Relative to the previous Ada
build, HTML grew 11.16–12.28% and BidiTest shrank 12.24–13.62%.
JSON ranged from 0.74% smaller to 0.41% larger. The log, oui.txt
and TypeScript frames were unchanged in size. Across the 18 cases,
the previous build wrote 21,964,751 bytes, the revised build wrote
21,578,335 and stock wrote 21,167,008.

Repeating the full 18-case comparison with the same settings gave
12 wins for the previous build and 17 for the revised build. Only
BidiTest at level 10 trailed stock, at 38.04 versus 38.71 MiB/s.
It had led narrowly in the first run, at 37.63 versus 37.26 MiB/s.

Separate streaming checks used 4 KiB input chunks, callbacks,
workspaces and filters. Stock was absent from those comparisons.
Stock decoded a 156,589,074-byte repeated HTML input at all three
levels, exercising the row table across the position rebase.

### Direct candidate checks and five-byte fallback

The revised row matcher writes each tag as a byte and checks candidates
as it visits the bits in the mask. This removes the temporary array and
its second pass. For blocks following long matches, the five-byte
lookup above recovers shorter matches when the eight-byte lookup misses.

The comparison uses the same 18 file cases, GNAT 15.2 release builds,
stock Zstandard 1.5.5, 4 MiB window and CPU 8. The two Ada builds and
stock ran in rotating order five times each per case. A win means higher
median throughput than stock in the same run. The machine was shared,
so absolute rates varied between runs. The benchmark checked the first
frame for each encoder and case by decoding with stock and comparing
the bytes with the original input.

Frame sizes were unchanged in 12 cases. At each level HTML shrank
by 1,133 bytes and JSON by 4,422 bytes relative to the preceding
build. The revised build wrote 21,561,670 bytes across all 18 cases,
compared with 21,578,335 previously and 21,167,008 for stock.

Both runs gave 16 wins out of 18 for the previous build and 18 out
of 18 for the revised build. The narrowest leads were JSON at level
10 in the first run and BidiTest at level 10 in the repeat. Rates
below are median MiB/s. These counts apply only to this file benchmark.

| Input | Level | Revised | Stock | Revised repeat | Stock repeat |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 10 | 12.53 | 11.41 | 14.59 | 12.15 |
| log | 11 | 10.18 | 7.21 | 10.60 | 7.85 |
| log | 12 | 10.62 | 7.49 | 9.51 | 6.82 |
| oui.txt | 10 | 22.44 | 21.28 | 21.62 | 19.65 |
| oui.txt | 11 | 16.83 | 12.33 | 16.45 | 13.40 |
| oui.txt | 12 | 16.48 | 12.62 | 18.00 | 13.23 |
| LICENSES.chromium.html | 10 | 178.53 | 109.23 | 155.95 | 105.35 |
| LICENSES.chromium.html | 11 | 167.25 | 85.50 | 170.75 | 80.11 |
| LICENSES.chromium.html | 12 | 185.03 | 66.80 | 157.07 | 64.87 |
| typescript.js | 10 | 24.52 | 21.60 | 22.88 | 21.88 |
| typescript.js | 11 | 27.20 | 22.15 | 17.56 | 14.76 |
| typescript.js | 12 | 16.81 | 15.01 | 17.54 | 14.27 |
| validusage.json | 10 | 67.99 | 67.04 | 68.55 | 58.02 |
| validusage.json | 11 | 67.74 | 48.58 | 73.66 | 48.77 |
| validusage.json | 12 | 63.57 | 43.60 | 69.14 | 44.73 |
| BidiTest.txt | 10 | 21.62 | 19.87 | 25.05 | 24.49 |
| BidiTest.txt | 11 | 21.51 | 17.46 | 26.47 | 15.59 |
| BidiTest.txt | 12 | 26.79 | 14.74 | 26.68 | 15.63 |

### Checking the most recent distance after one literal

For the same 18 file cases, the revised encoder wrote 21,041,254
bytes in total. The preceding build wrote 21,561,670 and stock
Zstandard 1.5.5 wrote 21,167,008. The revised total was 125,754 bytes
smaller than stock. This aggregate depends on the corpus. BidiTest
accounted for all the savings relative to the preceding build.
At each level its frame shrank by 173,482 bytes and the HTML frame
grew by 10 bytes. The other 12 frame sizes stayed the same.

The throughput comparison again used the two GNAT 15.2 release
builds and single-threaded stock in rotating order on CPU 8. Each
case used five runs per encoder with a 4 MiB window. A win means
higher median file encoding throughput than stock for that case.
Stock decoded the first frame from each encoder per case and the
benchmark compared each decoded file with the input.

The revised encoder beat stock in 17 of 18 cases on the first run
and 18 of 18 on the repeat. Its only loss was oui.txt at level 10.
The preceding build beat stock in 17 of 18 cases on each run.
Throughput varied considerably between runs, so the results do
not establish a consistent lead on every input. Rates are in MiB/s.

| Input | Level | Revised | Stock | Revised repeat | Stock repeat |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 10 | 13.47 | 11.95 | 21.02 | 17.09 |
| log | 11 | 9.74 | 6.74 | 12.32 | 9.76 |
| log | 12 | 9.25 | 6.06 | 16.95 | 11.38 |
| oui.txt | 10 | 17.79 | 18.69 | 39.21 | 34.12 |
| oui.txt | 11 | 16.08 | 12.89 | 31.57 | 23.48 |
| oui.txt | 12 | 15.68 | 12.52 | 30.46 | 20.99 |
| LICENSES.chromium.html | 10 | 175.04 | 103.02 | 307.41 | 172.68 |
| LICENSES.chromium.html | 11 | 165.33 | 85.42 | 304.57 | 141.89 |
| LICENSES.chromium.html | 12 | 161.24 | 64.75 | 299.15 | 113.93 |
| typescript.js | 10 | 23.78 | 21.91 | 44.22 | 38.36 |
| typescript.js | 11 | 25.14 | 20.67 | 31.63 | 25.33 |
| typescript.js | 12 | 16.93 | 12.49 | 31.74 | 24.25 |
| validusage.json | 10 | 66.64 | 50.45 | 113.23 | 98.86 |
| validusage.json | 11 | 74.19 | 46.59 | 111.67 | 73.87 |
| validusage.json | 12 | 85.31 | 45.41 | 110.62 | 69.62 |
| BidiTest.txt | 10 | 40.03 | 30.59 | 67.15 | 40.33 |
| BidiTest.txt | 11 | 28.40 | 11.79 | 63.79 | 25.36 |
| BidiTest.txt | 12 | 35.81 | 12.74 | 65.88 | 24.47 |

### Following common prefixes at levels 10–12

When a local text match improves, the encoder can use the five bytes
ending at the new mismatch to skip candidates that share only the
shorter prefix. The level 10 search tries up to 20 candidates in this
path, down from 32. Levels 11 and 12 retain their previous limits.

The revised encoder beat stock in 18 of 18 cases on the first run
and 18 of 18 on the repeat. The preceding build beat stock in
18 of 18 and 18 of 18 respectively. Both comparisons used the same
GNAT 15.2 release binaries, single-threaded Zstandard 1.5.5, CPU 8,
a 4 MiB window and five runs per encoder in rotating order. The table
shows median file encoding throughput in MiB/s, including startup.
Stock decoded each encoder's first frame for every case and the
benchmark compared each result with the input.

The frames totaled 21,017,733 bytes across the 18 cases, down from
21,041,254 in the preceding build. Stock wrote 21,167,008 bytes.
TypeScript accounted for 22,468 bytes of the 23,521-byte reduction.
The log at level 10 grew by 2,264 bytes and BidiTest grew by 71 and
76 bytes at levels 11 and 12. OUI at level 10 shrank by 506 bytes
but remained 61,265 bytes larger than stock.

| Input | Level | Revised | Stock | Revised repeat | Stock repeat |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 10 | 14.78 | 12.45 | 21.40 | 17.48 |
| log | 11 | 9.73 | 7.38 | 12.49 | 8.94 |
| log | 12 | 20.68 | 12.96 | 8.25 | 6.05 |
| oui.txt | 10 | 40.69 | 34.86 | 36.07 | 30.60 |
| oui.txt | 11 | 30.95 | 22.31 | 27.18 | 19.89 |
| oui.txt | 12 | 34.38 | 21.56 | 24.68 | 18.76 |
| LICENSES.chromium.html | 10 | 290.54 | 172.86 | 274.79 | 159.51 |
| LICENSES.chromium.html | 11 | 280.58 | 138.35 | 269.13 | 126.13 |
| LICENSES.chromium.html | 12 | 298.32 | 113.38 | 257.49 | 102.56 |
| typescript.js | 10 | 45.31 | 37.55 | 40.77 | 33.62 |
| typescript.js | 11 | 33.23 | 25.45 | 32.57 | 24.21 |
| typescript.js | 12 | 33.48 | 23.36 | 30.78 | 21.88 |
| validusage.json | 10 | 125.57 | 103.91 | 117.50 | 98.69 |
| validusage.json | 11 | 119.06 | 75.62 | 120.16 | 76.01 |
| validusage.json | 12 | 120.24 | 69.79 | 121.80 | 74.03 |
| BidiTest.txt | 10 | 59.63 | 38.39 | 63.87 | 39.98 |
| BidiTest.txt | 11 | 57.88 | 24.95 | 56.92 | 23.24 |
| BidiTest.txt | 12 | 48.87 | 20.07 | 63.89 | 23.86 |

### Match selection, literal coding and streaming history

For the fixed file encoding comparison, the revised release build beat stock in
**18 of 18** cases on the first run and **18 of 18** on the repeat.
The previous build also beat stock in 18 of 18 cases on both runs.
Both comparisons used GNAT 15.2, CPU 8 and single-threaded
Zstandard 1.5.5. A win requires a strictly higher median encoding rate
than stock on one input at one level. Each comparison stands on its own.

The encoder uses eight-byte distant keys for these 4 MiB windows.
It can use a recent distance after one literal and check another
candidate across a shared prefix. It estimates the Huffman payload
size before encoding literals and distributes excess FSE states
across common symbols while retaining the rare ones.

The revised total was 20,834,534 bytes, compared with 21,017,733
previously and 21,167,008 for stock. OUI still accounted for
120,785 bytes over stock across the three levels, down from 179,435.
The log accounted for 121,437 bytes of the 183,199-byte reduction.
TypeScript grew by 2,941 bytes across the three levels. A positive byte
difference in the table means the revised frame was larger than stock.
The rates include process startup and file I/O and are in MiB/s.

| Input | Level | Revised | Stock | Revised repeat | Stock repeat | Bytes vs stock |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| log | 10 | 43.65 | 25.43 | 33.70 | 22.14 | -131,459 |
| log | 11 | 29.94 | 13.05 | 31.55 | 14.38 | -110,568 |
| log | 12 | 23.58 | 11.88 | 26.59 | 12.69 | -108,931 |
| oui.txt | 10 | 41.12 | 35.43 | 48.01 | 36.56 | +38,269 |
| oui.txt | 11 | 35.74 | 23.70 | 39.23 | 24.63 | +40,655 |
| oui.txt | 12 | 32.57 | 20.91 | 39.36 | 22.31 | +41,861 |
| LICENSES.chromium.html | 10 | 298.47 | 174.52 | 297.00 | 179.45 | +12,557 |
| LICENSES.chromium.html | 11 | 294.46 | 141.63 | 289.95 | 141.87 | +14,546 |
| LICENSES.chromium.html | 12 | 293.45 | 115.70 | 282.22 | 107.40 | +14,613 |
| typescript.js | 10 | 47.21 | 39.32 | 49.98 | 38.53 | -1,371 |
| typescript.js | 11 | 27.97 | 20.86 | 40.62 | 26.06 | +1,845 |
| typescript.js | 12 | 30.89 | 21.37 | 37.81 | 23.98 | +293 |
| validusage.json | 10 | 115.83 | 99.05 | 120.81 | 102.03 | +10,907 |
| validusage.json | 11 | 116.72 | 71.41 | 117.93 | 83.21 | +20,969 |
| validusage.json | 12 | 124.27 | 73.22 | 131.72 | 81.33 | +20,936 |
| BidiTest.txt | 10 | 52.50 | 30.72 | 69.09 | 42.45 | -61,376 |
| BidiTest.txt | 11 | 57.06 | 23.36 | 69.01 | 26.93 | -68,129 |
| BidiTest.txt | 12 | 65.64 | 24.74 | 69.95 | 25.86 | -68,091 |

Run the following command twice with the two release builds of
`zstd_file`. Use the same input versions for each comparison. The log
is the 12,240,000-byte file generated by `tools/bin/zstd_interop`.
The driver rotates the three encoders over five runs per case at a
4 MiB window, checks stable frame lengths and verifies the first
frame for each encoder against the input using the stock decoder.
It writes CSV to standard output and summaries to standard error.

```sh
taskset -c 8 ./tools/bin/benchmark_driver panel "$old" "$new" \
  log oui.txt LICENSES.chromium.html typescript.js validusage.json BidiTest.txt
```

#### Binary inputs

A separate check used three runs per encoder on CPU 13 at levels 6–10
and window logs 17, 21, 22 and 23. The inputs were `/usr/bin/bash`
and a 2 MiB file with fifteen blocks of independent six-bit values
followed by a block of reordered 128-byte records from the first block.
In the latter case the encoder can use Huffman coding without building
a match index for every block. A sampled index recovers distant records
when repeated phrases return. These are level 10 medians in MiB/s.

| Input | Window log | Previous | Revised | Stock | Revised bytes | Stock bytes |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| bash | 17 | 40.89 | 41.05 | 40.65 | 691997 | 699100 |
| Reordered records | 17 | 76.62 | 261.27 | 208.01 | 1573218 | 1573215 |
| bash | 21 | 34.18 | 34.68 | 26.64 | 689754 | 683135 |
| Reordered records | 21 | 50.99 | 172.44 | 81.87 | 1478285 | 1528686 |
| bash | 22 | 34.44 | 35.21 | 28.93 | 689754 | 683135 |
| Reordered records | 22 | 48.22 | 183.14 | 83.24 | 1478285 | 1528686 |
| bash | 23 | 37.75 | 37.33 | 27.76 | 690521 | 683135 |
| Reordered records | 23 | 55.08 | 196.85 | 86.15 | 1478285 | 1528686 |

#### Decoding stock frames

Use two release builds of `zstd_file` to repeat the decoder comparison.
The driver reports medians in CSV and checks the first output from each
decoder byte for byte. It checks the output length on every run. For
small inputs it limits the number of copies to 1,024.

```sh
taskset -c 8 ./tools/bin/benchmark_driver decode "$old" "$new" \
  oui.txt log LICENSES.chromium.html typescript.js BidiTest.txt llvm
```

This check uses the same compressed bytes for all decoders. Stock
produced a level 10 frame with a 4 MiB window for each input, capped
at the first 12 MiB. Whole copies of the frame were concatenated to
produce up to 48 MiB of decoded data. Each decoder wrote a file and
the first output was checked byte for byte. Rates are medians of five
rotating runs on CPU 8 in MiB/s.

| Input | Previous | Revised | Stock |
| --- | ---: | ---: | ---: |
| oui.txt | 690.3 | 681.4 | 713.0 |
| log | 500.1 | 509.9 | 595.9 |
| LICENSES.chromium.html | 1452.6 | 1458.6 | 1283.0 |
| typescript.js | 780.9 | 786.8 | 791.4 |
| BidiTest.txt | 706.4 | 685.7 | 784.8 |
| llvm | 697.2 | 677.5 | 744.5 |

Only HTML decoded faster than stock in this run. The largest
absolute deficit was on BidiTest, at 685.7 versus 784.8 MiB/s.
The stock frame results measure decoding independently of improvements
to the Ada encoder.

#### Incremental stream round trips

The workspace can reserve two additional 128 KiB blocks when its
memory budget permits. It can then decode directly after the retained
history. A filter can use existing spare space in its history buffer.
Both keep the ring buffer path when space is tight. The configured
window limit still applies.

The following medians use five alternating pairs of release builds,
level 10, a 4 MiB window and 4 KiB input chunks. Each build decoded
its own output. These rates in MiB/s include differences in the
compressed frames and do not enter the file encoding count.

| Input | Model | Previous encode | Revised encode | Previous decode | Revised decode |
| --- | --- | ---: | ---: | ---: | ---: |
| oui.txt | CALLBACKS | 46.39 | 47.18 | 490.33 | 498.34 |
| oui.txt | WORKSPACE | 49.18 | 51.38 | 577.80 | 668.09 |
| oui.txt | FILTER | 48.94 | 51.24 | 566.91 | 639.72 |
| BidiTest.txt | CALLBACKS | 72.46 | 69.44 | 585.64 | 572.14 |
| BidiTest.txt | WORKSPACE | 73.64 | 70.93 | 708.36 | 747.73 |
| BidiTest.txt | FILTER | 74.13 | 74.43 | 856.97 | 849.10 |
| bash | CALLBACKS | 34.30 | 35.49 | 388.83 | 381.21 |
| bash | WORKSPACE | 36.85 | 37.38 | 382.48 | 460.65 |
| bash | FILTER | 37.13 | 37.62 | 409.58 | 463.40 |

Workspace decoding improved on all three files. Callback decoding
slowed for BidiTest and bash. BidiTest encoding slowed for callbacks
and the workspace. These measurements do not establish a general
speed advantage across streaming models.

#### Sequence decoder follow-up

The grouped decoder loads the next literal, match and offset entries
before copying the current sequence. It keeps the three tables in one
record and skips both length extractions when neither needs extra bits.

The table reports MiB/s on identical stock frames using the decoder
command above. Each column gives the median of three five-run medians
on CPU 8 after validation finished. Host load varied substantially.
For example, stock OUI throughput ranged from 312 to 664 MiB/s across
the three runs. Compare builds within this experiment. The earlier
table was measured under different load.

| Input | Previous Ada | Revised Ada | Stock |
| --- | ---: | ---: | ---: |
| oui.txt | 467.9 | 477.2 | 497.5 |
| log | 353.3 | 388.7 | 396.8 |
| LICENSES.chromium.html | 1142.9 | 1220.2 | 1121.9 |
| typescript.js | 658.0 | 688.6 | 653.2 |
| BidiTest.txt | 622.1 | 683.9 | 675.1 |
| llvm | 645.4 | 678.7 | 695.8 |

The revised decoder beat the previous Ada build on each input in
each run. Stock remained faster on the log throughout. The ordering
against stock varied for OUI, BidiTest and LLVM. These measurements
do not establish consistent parity.

For incremental decoding, the following are medians in MiB/s over
five alternating pairs at level 10 with a 4 MiB window and 4 KiB
chunks. Each build decoded its own frames. Compressed sizes matched
between builds for every model.

| Input | Model | Previous Ada | Revised Ada |
| --- | --- | ---: | ---: |
| log | CALLBACKS | 369.98 | 380.08 |
| log | WORKSPACE | 567.89 | 573.07 |
| log | FILTER | 500.71 | 556.65 |
| BidiTest.txt | CALLBACKS | 612.62 | 658.30 |
| BidiTest.txt | WORKSPACE | 826.21 | 887.28 |
| BidiTest.txt | FILTER | 904.25 | 999.04 |
| oui.txt | CALLBACKS | 453.75 | 451.83 |
| oui.txt | WORKSPACE | 573.87 | 585.17 |
| oui.txt | FILTER | 369.70 | 611.31 |

The small change in OUI callback throughput and the large change
in OUI filter throughput warrant another measurement on an idle
machine. Timings taken during the validation suite varied enough
to reverse some comparisons.

#### Decoding blocks with few literals

A block can contain thousands of matches after its last literal. The
grouped decoder previously switched to scalar decoding with fewer than
16 literal bytes left. It now checks the exact literal count for each
remaining sequence and skips the literal copy entirely for a match
with no literals. The usual loop still copies 16 bytes at a time for
short literal runs when enough input remains.

The extra workload below draws 32-byte records from a fixed catalog
of 2,048 entries. This encourages the encoder to emit successive
matches without intervening literals. It is a synthetic decoder test
and stays outside the fixed file encoding comparison.

```sh
perl -e '
  srand 9;
  my @records = map { pack "C*", map { int rand 256 } 1 .. 32 } 1 .. 2048;
  print $records[int rand @records] for 1 .. 262144;
' > catalog
taskset -c 8 ./tools/bin/benchmark_driver decode "$old" "$new" \
  oui.txt log LICENSES.chromium.html typescript.js BidiTest.txt llvm catalog
```

Each cell is the median of three five-run release measurements on
CPU 8 in MiB/s. All decoders read identical stock level 10 frames
with a 4 MiB window. The previous build includes the sequence decoder
changes in the preceding section.

| Input | Previous Ada | Revised Ada | Stock |
| --- | ---: | ---: | ---: |
| oui.txt | 712.8 | 691.5 | 706.4 |
| log | 562.9 | 571.3 | 616.7 |
| LICENSES.chromium.html | 1407.8 | 1409.7 | 1239.7 |
| typescript.js | 832.0 | 843.2 | 792.6 |
| BidiTest.txt | 761.4 | 744.8 | 785.9 |
| llvm | 738.1 | 744.9 | 788.7 |
| catalog | 565.3 | 1134.0 | 1084.0 |

Catalog throughput doubled, exceeding stock in all three measurements.
The smaller changes on the other inputs went both ways. OUI and
BidiTest lost 3.0% and 2.2% respectively against the previous build.
The largest remaining deficit against stock was 7.4% on the log.

Incremental decoding used five alternating pairs of release builds,
level 10, a 4 MiB window and 4 KiB input chunks. Each build decoded
its own frames. Output sizes matched between builds for each model.
All values below are medians in MiB/s.

| Input | Callbacks before | After | Workspace before | After | Filter before | After |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| catalog | 513.88 | 934.22 | 645.78 | 1475.92 | 546.29 | 1104.29 |
| log | 538.60 | 537.15 | 732.50 | 731.95 | 600.21 | 615.91 |
| BidiTest.txt | 652.14 | 679.33 | 887.84 | 921.08 | 998.04 | 984.68 |
| oui.txt | 603.67 | 632.48 | 761.24 | 785.72 | 769.09 | 768.89 |

#### Matches in retained history

The grouped decoder now copies the exact match length from retained
history when the source bytes are contiguous. Previously it switched
to scalar decoding for matches longer than 64 bytes or when there
was too little room for a speculative read at the end of history.
A match that spans the wrap or extends into current output still
uses the scalar reader.

The additional input uses the same sampling method as `catalog` with
256-byte records and a larger set of source records.

```sh
perl -e '
  srand 9;
  my @records = map { pack "C*", map { int rand 256 } 1 .. 256 } 1 .. 8192;
  print $records[int rand @records] for 1 .. 49152;
' > longcatalog
```

On CPU 6, `perf stat -e instructions:u` measured the user-space
instructions for one file decode per build and level. Each input
was one stock frame of the 12 MiB `longcatalog` file with a 4 MiB
window. Every output matched the original bytes. These counts
measure work on the synthetic workload and exclude kernel time.

| Stock frame level | Previous instructions | Revised instructions | Change |
| ---: | ---: | ---: | ---: |
| 6 | 24,551,267 | 23,766,167 | −3.2% |
| 7 | 28,974,055 | 26,205,026 | −9.6% |
| 8 | 28,973,903 | 26,205,008 | −9.6% |
| 9 | 33,159,950 | 27,809,533 | −16.1% |
| 10 | 33,204,109 | 27,825,457 | −16.2% |
| 11 | 33,205,279 | 27,825,715 | −16.2% |
| 12 | 33,210,187 | 27,821,416 | −16.2% |

The level 10 instruction counts for the log, BidiTest, OUI, LLVM and
the original 32-byte catalog each changed by less than 0.5%.

The file comparison used the same command as the preceding section
with `longcatalog` appended. Each rate in MiB/s is the median of
three five-run medians on CPU 8. The machine was under sustained
load, so compare columns within this table. The absolute rates are
lower for all three decoders than in the earlier experiment.

| Input | Previous Ada | Revised Ada | Stock |
| --- | ---: | ---: | ---: |
| oui.txt | 285.3 | 287.1 | 288.9 |
| log | 180.7 | 185.1 | 190.7 |
| LICENSES.chromium.html | 716.3 | 724.5 | 658.9 |
| typescript.js | 368.8 | 366.9 | 358.3 |
| BidiTest.txt | 384.8 | 367.5 | 397.9 |
| llvm | 382.1 | 373.0 | 392.2 |
| catalog | 530.0 | 541.6 | 525.9 |
| longcatalog | 633.8 | 664.7 | 615.3 |

The revised decoder led on the 256-byte record workload in each run.
It lost 4.5% on BidiTest and 2.4% on LLVM against the previous build.
The largest remaining gap to stock was 7.6% on BidiTest.

After host activity subsided, a second series with the same binaries,
inputs and timing method gave the following medians in MiB/s.

| Input | Previous Ada | Revised Ada | Stock |
| --- | ---: | ---: | ---: |
| oui.txt | 730.6 | 752.0 | 729.2 |
| log | 534.9 | 532.0 | 567.2 |
| LICENSES.chromium.html | 1379.5 | 1417.4 | 1263.5 |
| typescript.js | 826.7 | 839.5 | 749.5 |
| BidiTest.txt | 744.6 | 730.7 | 773.2 |
| llvm | 726.7 | 734.5 | 760.8 |
| catalog | 1111.2 | 1106.8 | 1011.3 |
| longcatalog | 1421.2 | 1474.5 | 1263.2 |

The 256-byte record workload improved in every run of both series.
The LLVM slowdown did not repeat. BidiTest was 1.9% below the previous
build on the second series' medians, although individual runs varied
in direction. Stock still led on the log, BidiTest and LLVM.

The following incremental decoding rates in MiB/s use five alternating
pairs at level 10 with a 4 MiB window and 4 KiB input chunks. Host
load fell during the series. Each build decoded its own frames and
compressed sizes matched for each model.

| Input | Callbacks before | After | Workspace before | After | Filter before | After |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| log | 196.48 | 199.26 | 239.32 | 248.33 | 226.16 | 230.53 |
| BidiTest.txt | 329.36 | 353.44 | 425.48 | 471.01 | 500.01 | 501.52 |
| oui.txt | 263.97 | 264.50 | 329.98 | 359.45 | 336.61 | 331.47 |
| catalog | 810.38 | 811.84 | 1326.30 | 1348.40 | 974.53 | 958.47 |
| longcatalog | 943.73 | 1080.57 | 1914.32 | 2136.32 | 1413.38 | 1457.97 |

#### Sequence buffer indexing and bounds checks

The grouped decoder makes the output buffer's one-based indexing
explicit and passes an eight-byte slice to the bit reader. It checks
extended lengths only when a length field has extra bits. The loop
already reserves enough output for both lengths when neither field
has extra bits. The short-literal path still checks the exact number
of available literals.

The following counts come from `perf stat -e instructions:u` on CPU 6.
Each GNAT 15.2 release build decoded one stock level 10 frame per
input with a 4 MiB window, using at most the first 12 MiB of each
file. Every output was checked against the input. The counts measure
user-space instructions, independently of elapsed time.

| Input | Previous instructions | Revised instructions | Change |
| --- | ---: | ---: | ---: |
| oui.txt | 65,195,292 | 59,119,770 | −9.3% |
| log | 218,407,839 | 194,239,728 | −11.1% |
| LICENSES.chromium.html | 27,756,146 | 26,679,373 | −3.9% |
| typescript.js | 96,637,596 | 86,736,022 | −10.2% |
| BidiTest.txt | 119,572,497 | 107,688,617 | −9.9% |
| llvm | 171,401,632 | 156,246,669 | −8.8% |
| catalog | 58,073,917 | 52,510,482 | −9.6% |
| longcatalog | 27,825,719 | 27,465,347 | −1.3% |

The release comparison on CPU 8 used the same stock level 10 frames
for all three decoders. Rates in MiB/s are medians of three five-run
medians. Compare columns within the table because host load varied.

| Input | Previous Ada | Revised Ada | Stock |
| --- | ---: | ---: | ---: |
| oui.txt | 675.8 | 699.2 | 650.7 |
| log | 473.6 | 546.0 | 534.6 |
| LICENSES.chromium.html | 1259.0 | 1289.2 | 1136.6 |
| typescript.js | 754.5 | 768.0 | 707.4 |
| BidiTest.txt | 691.9 | 739.4 | 720.2 |
| llvm | 660.7 | 699.0 | 682.8 |
| catalog | 1009.9 | 1051.2 | 972.7 |
| longcatalog | 1296.4 | 1295.8 | 1112.9 |

The revised decoder led stock on every input by the median measure.
Stock was faster in the second run on the log (580.8 versus 573.4)
and LLVM (682.8 versus 677.6). The margin for these inputs is too
small to claim that Ada wins consistently.

Set `ZSTD_FRAME_LEVEL` to an integer from 1 through 22 to change the
stock encoder level. The default is 10. The window stays at 4 MiB.
Save each CSV under its level so the results stay distinguishable.

```sh
for level in 6 7 8 9 10; do
  ZSTD_FRAME_LEVEL=$level taskset -c 8 ./tools/bin/benchmark_driver decode \
    "$old" "$new" log BidiTest.txt llvm > "decode-$level.csv"
done
```

This separate level sweep repeated the command three times. Each cell
is the median of three five-run medians in MiB/s. The revised decoder
improved on the previous build throughout this sweep. Stock led on
BidiTest at level 7 and the log at level 10. Host load varied, and
the level 10 log result changed direction from the earlier comparison.

| Level | Input | Previous Ada | Revised Ada | Stock |
| ---: | --- | ---: | ---: | ---: |
| 6 | log | 523.5 | 576.1 | 559.2 |
| 6 | BidiTest.txt | 588.0 | 624.2 | 622.5 |
| 6 | llvm | 647.5 | 672.8 | 638.6 |
| 7 | log | 539.7 | 581.4 | 575.0 |
| 7 | BidiTest.txt | 517.3 | 521.9 | 544.1 |
| 7 | llvm | 595.5 | 603.9 | 595.0 |
| 8 | log | 434.0 | 484.5 | 454.6 |
| 8 | BidiTest.txt | 697.4 | 739.0 | 727.9 |
| 8 | llvm | 679.5 | 682.0 | 672.0 |
| 9 | log | 501.0 | 539.3 | 534.9 |
| 9 | BidiTest.txt | 651.6 | 696.0 | 676.6 |
| 9 | llvm | 674.8 | 706.5 | 700.5 |
| 10 | log | 489.3 | 520.3 | 533.8 |
| 10 | BidiTest.txt | 693.5 | 731.3 | 718.4 |
| 10 | llvm | 675.5 | 700.4 | 700.0 |

Incremental decoding used five alternating pairs of release builds
at level 10 with a 4 MiB window and 4 KiB input chunks. Each build
decoded its own frames. Compressed sizes matched between builds for
each model. These medians in MiB/s compare the Ada builds only.

| Input | Callbacks before | After | Workspace before | After | Filter before | After |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| log | 494.17 | 493.98 | 621.14 | 656.47 | 578.03 | 608.97 |
| BidiTest.txt | 608.22 | 627.26 | 817.92 | 887.13 | 931.24 | 1008.09 |
| oui.txt | 516.63 | 523.67 | 674.63 | 662.40 | 653.64 | 667.54 |
| catalog | 800.93 | 844.19 | 1309.15 | 1336.04 | 974.20 | 1020.87 |
| longcatalog | 964.99 | 986.33 | 1932.36 | 1927.28 | 1357.67 | 1319.80 |

#### Grouped XXH64 reads and four-stream literal decoding

The checksum loop processes eight 32-byte stripes from one 256-byte
slice, then handles the remaining stripes and partial input as before.
The four-stream Huffman decoder passes each eight-byte load the exact
slice covered by its 57-bit lookahead check.

The following GNAT 15.2 release measurements use the same commands,
inputs and CPU assignments as the sequence buffer comparison above.
Each rate in MiB/s is the median of three five-run medians on identical
stock level 10 frames with a 4 MiB window. The final column shows the
change in user-space instructions per frame relative to the preceding
Ada build, measured separately with `perf stat`.

| Input | Previous Ada | Revised Ada | Stock | Instruction change |
| --- | ---: | ---: | ---: | ---: |
| oui.txt | 579.5 | 600.9 | 562.2 | -6.2% |
| log | 452.1 | 482.1 | 440.1 | -4.4% |
| LICENSES.chromium.html | 1141.3 | 1178.8 | 1038.5 | -22.2% |
| typescript.js | 701.2 | 689.5 | 610.8 | -6.9% |
| BidiTest.txt | 672.9 | 664.4 | 627.3 | -5.3% |
| llvm | 604.0 | 623.7 | 599.1 | -5.9% |
| catalog | 864.8 | 882.0 | 796.5 | -10.2% |
| longcatalog | 1061.9 | 1069.2 | 944.8 | -29.2% |

The separate level sweep used the same median calculation. Each pair
shows revised Ada and stock throughput in MiB/s for that run series.
The level 10 row was measured independently of the table above.

| Level | Log Ada | Stock | BidiTest Ada | Stock | LLVM Ada | Stock |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 6 | 561.4 | 534.7 | 624.4 | 598.4 | 629.1 | 565.2 |
| 7 | 505.0 | 469.6 | 598.8 | 554.6 | 626.8 | 593.9 |
| 8 | 466.7 | 450.3 | 662.9 | 611.1 | 650.9 | 643.7 |
| 9 | 494.7 | 484.9 | 667.0 | 642.3 | 653.9 | 631.0 |
| 10 | 477.7 | 435.6 | 676.1 | 663.6 | 663.4 | 647.5 |

In this sweep the previous build also led stock on level 7 BidiTest
and the level 10 log. The changes from the previous Ada build were
+1.2% and +2.0% respectively. The larger differences against stock
depend on the run conditions.

For incremental decoding, each cell is the median of three five-pair
runs in MiB/s. The builds alternated at level 10 with 4 KiB input
chunks and a 4 MiB window. Each decoded its own frames and compressed
sizes matched within each model. Host load varied substantially.
For example, the previous build's log workspace medians ranged from
357.86 to 741.22 MiB/s. These runs give no consistent indication of
a streaming speedup.

| Input | Callbacks before | After | Workspace before | After | Filter before | After |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| log | 430.41 | 428.33 | 703.56 | 606.14 | 574.85 | 461.23 |
| BidiTest.txt | 631.19 | 620.05 | 893.56 | 865.88 | 1009.66 | 996.30 |
| oui.txt | 517.69 | 543.11 | 590.29 | 708.94 | 693.55 | 689.42 |
| catalog | 775.87 | 799.29 | 1303.83 | 1287.52 | 933.74 | 883.00 |
| longcatalog | 557.75 | 836.50 | 1116.89 | 1734.85 | 808.91 | 1227.26 |

The fixed six-file encoding comparison at levels 10–12 used
`tools/bin/benchmark_driver panel` on CPU 8. The revised build beat stock
in 17 of 18, 18 of 18 and 18 of 18 cases. Taking the median of
the three five-run medians per case gave 18 of 18 for both Ada builds.
The first run's only loss was TypeScript at level 10. Its three-run
median was 46.10 MiB/s against stock's 37.74 MiB/s. Frame sizes
matched between Ada builds in every case, totaling 20,834,534 bytes
compared with 21,167,008 for stock.

#### Decode-only streaming with fixed stock frames

The filter now copies individual bytes directly and checks the exact
session type on each transfer and end query. The workspace reads the
required field length once before calling the input provider. On the log
input, `perf stat -e instructions:u` on CPU 6 measured 22.6% fewer
instructions at one byte and 11.2% fewer at seven bytes. The difference
was below 0.1% at 4 KiB and 128 KiB. Each count covers all three models,
file loading, one warm-up and two verified decodes per model.

Both GNAT 15.2 release builds ran the same decode-only benchmark on
CPU 8. The log and LLVM frames used stock level 10 and BidiTest used
level 7. Stock compression was single-threaded with a 4 MiB window
and the same 12 MiB input cap as the file tests. Each process verified
a warm-up and timed two decodes at one byte, four at seven bytes and
eight at the larger chunk sizes. Rates are MiB/s. The three executables
rotated over five runs. At 4 KiB and 128 KiB, host load changed sharply,
so the table reports the median of three such five-run medians.

Only the filter has the same input and output chunk limits as the stock
comparison. A local C benchmark called `ZSTD_decompressStream` with
those limits, created and freed the stream inside each timed iteration,
copied the output into a result buffer and verified it after timing.
Callback and workspace consumers receive whole decoded blocks.

| Input | Chunk bytes | Callbacks before | After | Workspace before | After | Filter before | After | Stock stream |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| log | 1 | 220.8 | 241.3 | 237.2 | 228.4 | 28.8 | 38.2 | 38.4 |
| BidiTest.txt | 1 | 442.1 | 441.8 | 469.0 | 456.1 | 35.5 | 51.4 | 51.6 |
| llvm | 1 | 362.1 | 343.1 | 350.2 | 352.7 | 31.2 | 44.4 | 44.4 |
| log | 7 | 488.3 | 534.1 | 440.5 | 522.8 | 149.9 | 179.5 | 196.5 |
| BidiTest.txt | 7 | 755.0 | 743.5 | 788.9 | 772.1 | 196.0 | 231.5 | 259.6 |
| llvm | 7 | 772.4 | 767.3 | 802.2 | 790.5 | 193.8 | 225.9 | 238.9 |
| log | 4096 | 555.1 | 588.1 | 518.9 | 431.7 | 480.7 | 541.2 | 619.7 |
| BidiTest.txt | 4096 | 775.8 | 814.8 | 835.6 | 850.4 | 741.0 | 792.9 | 950.9 |
| llvm | 4096 | 902.5 | 567.5 | 760.2 | 591.4 | 562.6 | 614.2 | 994.1 |
| log | 131072 | 502.1 | 436.2 | 475.8 | 424.3 | 475.6 | 423.6 | 454.5 |
| BidiTest.txt | 131072 | 712.4 | 715.6 | 826.9 | 645.1 | 762.1 | 435.5 | 903.0 |
| llvm | 131072 | 505.6 | 533.9 | 547.4 | 555.1 | 537.0 | 503.9 | 631.0 |

Using unrounded medians, the revised filter was within 0.5% of stock
at one byte on all three files. It trailed by 5.5–10.8% at seven bytes.
The revised filter beat its predecessor on all three 4 KiB tests and
fell behind it on all three 128 KiB tests. The larger-chunk results
varied widely between runs. They do not establish streaming parity.

#### Direct output for complete blocks

The filter and `Zstd_Decompress_Into` can decode into the caller's
destination when a whole block fits. Compressed blocks require 128 KiB
of space for speculative copies. Raw and repeated-byte blocks use their
declared length. Blocks that already decode into contiguous history keep
that layout, except for final raw or repeated-byte blocks, which never
read or extend history. Short output buffers still drain in pieces.

The following separate test targets the new path. Each of the first
three inputs concatenates 64 single-block frames of 128 KiB each.
The repeated-byte frame expands to copies of byte 65. The raw and
compressed frames use the first 128 KiB of the log. Stock level 10
produced the compressed frame and the full log frame, the latter with
an 8 MiB window. The benchmark used 128 KiB chunks, seven rotating
runs on CPU 8 and the same stock streaming API as above. Each run
included one untimed warm-up and the listed number of verified decodes.
The rates are median filter throughput in MiB/s on GNAT 15.2 release
builds. Host load varied during testing.

| Input | Decodes per run | Previous Ada | Revised Ada | Stock stream | Change vs previous |
| --- | ---: | ---: | ---: | ---: | ---: |
| Repeated byte | 20 | 9439.1 | 13532.9 | 11341.3 | +43.4% |
| Raw | 18 | 5313.9 | 6475.4 | 7547.7 | +21.9% |
| Compressed | 8 | 801.5 | 829.1 | 1093.8 | +3.5% |
| Full log | 5 | 467.8 | 488.7 | 597.7 | +4.5% |

The original 12-case filter comparison used the same frame files, 4 MiB
window setting and median calculation as the decode-only table above.
The revised filter beat stock in 0 of 12 cases. These compressed frames
use contiguous history for most blocks, so they rarely benefit from
direct output. The filter trailed the previous build in five of six
small-chunk cases. Host load varied, particularly for the log.

| Input | Chunk bytes | Previous Ada | Revised Ada | Stock stream | Change vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 1 | 34.1 | 30.5 | 33.6 | -9.3% |
| BidiTest.txt | 1 | 42.4 | 43.6 | 45.0 | -3.1% |
| llvm | 1 | 44.3 | 41.0 | 42.7 | -4.0% |
| log | 7 | 143.3 | 134.7 | 151.2 | -10.9% |
| BidiTest.txt | 7 | 232.3 | 225.5 | 260.7 | -13.5% |
| llvm | 7 | 222.9 | 218.5 | 248.7 | -12.1% |
| log | 4096 | 484.0 | 474.9 | 552.1 | -14.0% |
| BidiTest.txt | 4096 | 664.1 | 678.7 | 859.7 | -21.1% |
| llvm | 4096 | 663.2 | 757.5 | 867.7 | -12.7% |
| log | 131072 | 451.9 | 455.0 | 487.1 | -6.6% |
| BidiTest.txt | 131072 | 723.4 | 746.1 | 930.2 | -19.8% |
| llvm | 131072 | 729.0 | 791.2 | 984.9 | -19.7% |

#### Short filter drains and incomplete input fields

The filter drains short output buffers before setting up the main
transfer loop. When no output is pending and an input fragment cannot
complete the current field, the decoder buffers the fragment and returns.
Finish still checks for truncation.

On the same 12-case decode-only comparison, the revised release filter
beat stock in **3 of 12** cases, up from 0 of 12. All three wins were
at one byte. The previous and revised Ada builds used identical stock
frames within this run. Compare rates in MiB/s within each row because
host load varied. The 4 KiB and 128 KiB rows again use the median of
three five-run medians. The smaller chunks use five-run medians.

| Input | Chunk bytes | Previous Ada | Revised Ada | Stock stream | Change vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 1 | 27.1 | 29.6 | 27.6 | +7.3% |
| BidiTest.txt | 1 | 34.2 | 38.8 | 35.8 | +8.5% |
| llvm | 1 | 31.8 | 37.0 | 33.2 | +11.7% |
| log | 7 | 110.7 | 123.3 | 131.9 | -6.5% |
| BidiTest.txt | 7 | 163.1 | 168.4 | 178.2 | -5.5% |
| llvm | 7 | 154.1 | 169.7 | 185.4 | -8.5% |
| log | 4096 | 391.4 | 384.6 | 474.6 | -19.0% |
| BidiTest.txt | 4096 | 585.2 | 537.5 | 726.2 | -26.0% |
| llvm | 4096 | 629.5 | 645.4 | 808.9 | -20.2% |
| log | 131072 | 381.7 | 436.3 | 488.9 | -10.8% |
| BidiTest.txt | 131072 | 583.5 | 624.9 | 702.2 | -11.0% |
| llvm | 131072 | 676.9 | 654.6 | 796.1 | -17.8% |

On the log input the three-model benchmark executed 8.5% fewer
user-space instructions at one byte and 5.5% fewer at seven bytes.
Instruction counts changed by less than 0.1% at 4 KiB and 128 KiB.
The larger chunks showed mixed throughput changes against the previous
build and remained slower than stock throughout.

#### Short matches in the sequence decoder

An experimental build tested matches in the current output at least
16 bytes behind the write position. It skipped the second 16-byte copy
when the match fit in the first. Longer matches still copied in order.

The retained release filter beat stock in **2 of 12** cases in this
rerun, down from 3 of 12 in the preceding run of the same binary.
The one-byte log case changed sides. The experimental build won 3 of
12, with a lead of just 0.6% on that case. Rates are in MiB/s on the
same stock frames and use the same medians as above.

| Input | Chunk bytes | Previous Ada | Revised Ada | Stock stream | Change vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 1 | 21.7 | 22.5 | 22.4 | +0.6% |
| BidiTest.txt | 1 | 30.6 | 31.1 | 28.5 | +9.5% |
| llvm | 1 | 29.4 | 33.1 | 29.3 | +13.0% |
| log | 7 | 113.1 | 115.1 | 117.1 | -1.7% |
| BidiTest.txt | 7 | 154.5 | 155.7 | 176.3 | -11.7% |
| llvm | 7 | 149.6 | 147.9 | 158.5 | -6.7% |
| log | 4096 | 297.2 | 308.7 | 364.8 | -15.4% |
| BidiTest.txt | 4096 | 551.6 | 548.7 | 640.0 | -14.3% |
| llvm | 4096 | 637.4 | 560.9 | 746.5 | -24.9% |
| log | 131072 | 306.0 | 332.7 | 369.5 | -10.0% |
| BidiTest.txt | 131072 | 515.9 | 517.4 | 687.0 | -24.7% |
| llvm | 131072 | 594.0 | 599.3 | 760.2 | -21.2% |

The experiment improved log throughput at both larger chunk sizes.
LLVM at 4 KiB lost 12.0% against the previous Ada build. In eight
additional alternating pairs on another core, median LLVM filter
throughput fell from 754.8 to 645.2 MiB/s. Across the three Ada
streaming models combined, median CPU cycles fell 2.3% while branch
misses rose 28.6%. Host load varied substantially. Given the repeated
filter slowdown and narrow log win, we kept the previous copy
path and added regression tests around the 16-byte boundaries.

#### Sequence scheduling by offset distribution

The decoder now computes the three transition shifts together. It
replaces an eight-entry rolling prefetch queue with separate decode and
copy phases for batches of up to 64 sequences. Matches in the same
batch may depend on earlier output, so only their addresses are
prefetched. A partial batch runs before control returns to the scalar
reader.

The first version staged blocks if one eighth of the offset states
indicated distances of roughly 512 KiB or more. It lost 7.5% on the log
at 4 KiB and 14.3% at 128 KiB against the preceding Ada build. Raising
the thresholds to one quarter and 2 MiB reduced that extra work. For
histories above 4 MiB the decoder stages copies regardless of the table.
On a separate 8 MiB-window stress frame with distant matches, the table
alone missed expensive reads. With the large-history rule, median
filter throughput at 4 KiB was 1,188 versus 1,171 MiB/s for the previous
Ada build over eight alternating pairs. This stress frame is outside
the stock comparison.

Both release builds beat stock in **3 of 12** filter decode cases in
the same run, all at one byte. The revised filter gained roughly 2–5% over
the previous Ada build at 4 KiB and 128 KiB. BidiTest at seven bytes
fell 2.0%. Host load varied substantially, so small changes may be
noise. Rates are MiB/s on identical stock frames. The small chunks
use five-run medians and the larger chunks use the median of three
five-run medians. Percentages use unrounded rates.

| Input | Chunk bytes | Previous Ada | Revised Ada | Stock stream | Change vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 1 | 22.9 | 23.1 | 21.8 | +6.2% |
| BidiTest.txt | 1 | 25.7 | 26.7 | 23.3 | +14.5% |
| llvm | 1 | 26.8 | 27.4 | 25.1 | +9.0% |
| log | 7 | 90.2 | 90.7 | 98.8 | -8.2% |
| BidiTest.txt | 7 | 138.1 | 135.4 | 149.2 | -9.3% |
| llvm | 7 | 132.0 | 134.2 | 146.8 | -8.6% |
| log | 4096 | 269.3 | 275.9 | 294.8 | -6.4% |
| BidiTest.txt | 4096 | 525.5 | 548.0 | 666.5 | -17.8% |
| llvm | 4096 | 592.1 | 618.7 | 733.0 | -15.6% |
| log | 131072 | 271.0 | 276.5 | 318.8 | -13.3% |
| BidiTest.txt | 131072 | 543.9 | 564.9 | 676.4 | -16.5% |
| llvm | 131072 | 579.4 | 607.5 | 733.5 | -17.2% |

#### Ordinary sequence loop and packed transitions

The ordinary Ada loop follows the field order and copy strategy of
[Zstandard 1.5.5](https://github.com/facebook/zstd/blob/v1.5.5/lib/decompress/zstd_decompress_block.c#L1185).
It retains the Ada decoder's checked fallback for malformed input and
sequences near block boundaries. Predefined, transmitted and dictionary
tables now carry the decoded values directly. A repeated table keeps
those values across blocks.

Using the ordinary loop for every eligible block beat stock in 1 of
12 filter cases. The preceding Ada release beat stock in 3 of 12 in
that run. The ordinary loop lost throughput against that build on all
three 128 KiB rows. It also executed about 6–7% more instructions across
the three streaming models at 4 KiB. Individual short-frame timings
varied in both directions. The combined build keeps the ordinary loop
for short runs and uses the packed loop for dense blocks. The latter
now builds its packed entries from the expanded FSE values directly.

In the final paired comparison, **3 of 12** filter decode cases beat
stock for each Ada build. All wins were at one byte. Every seven-byte
case improved over the previous Ada build. Larger chunks improved on
the log and regressed on BidiTest and LLVM. The largest regression was
11.4% on BidiTest at 4 KiB. Load varied during timing, so the narrow
differences may be noise. The combined build executed about 2% more
instructions across the three streaming models at 4 KiB.

The GNAT 15.2 release builds and libzstd 1.5.5 used identical frames.
Rates are MiB/s. As above, the two smallest chunks use five-run medians
and larger chunks use the median of three five-run medians.

| Input | Chunk bytes | Previous Ada | Combined Ada | Stock stream | Change vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 1 | 30.4 | 29.8 | 29.5 | +1.0% |
| BidiTest.txt | 1 | 40.0 | 39.0 | 37.5 | +4.0% |
| llvm | 1 | 37.8 | 37.3 | 35.5 | +5.3% |
| log | 7 | 142.2 | 144.7 | 149.3 | -3.1% |
| BidiTest.txt | 7 | 196.8 | 202.8 | 203.0 | -0.1% |
| llvm | 7 | 190.4 | 200.0 | 209.4 | -4.5% |
| log | 4096 | 358.6 | 397.7 | 472.5 | -15.8% |
| BidiTest.txt | 4096 | 725.9 | 643.4 | 763.9 | -15.8% |
| llvm | 4096 | 700.5 | 690.6 | 828.8 | -16.7% |
| log | 131072 | 274.2 | 289.1 | 366.2 | -21.1% |
| BidiTest.txt | 131072 | 656.5 | 591.9 | 676.5 | -12.5% |
| llvm | 131072 | 702.2 | 655.2 | 793.3 | -17.4% |

#### Filter drains, sequence batches and checksum stripes

A filter can now drain part of a decoded block directly from the
decoder's history. The sequence decoder reserves space for several
sequences at once. Longer lengths must leave enough space for the
rest of the batch. A separate loop handles streams where many short
codes fit in the last 56 bits. Both paths preserve the next sequence
for the checked reader when a reservation fails.

The first release with these changes beat stock in **6 of 12** filter
cases. The next release also lets GNAT vectorize the four independent
XXH64 accumulators on Linux x86-64 processors supporting x86-64-v4.
It beat stock in **7 of 12** cases in the paired run below. The extra
win was the log at 128 KiB. LLVM at 128 KiB regressed against the
previous build. Host load varied substantially, so the narrow margins
need confirmation on an idle machine.

The same three stock frames, chunk limits, verified decodes and
rotation described above ran on CPU 5 with GNAT 15.2 release builds
and libzstd 1.5.5. Rates are filter MiB/s. Each small chunk uses the
median of five runs. Each larger chunk uses the median of three
five-run medians. A win requires strictly higher throughput than
stock before rounding.

| Input | Chunk bytes | Batched Ada | With checksum dispatch | Stock stream | Change vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 1 | 65.5 | 66.4 | 49.6 | +33.9% |
| BidiTest.txt | 1 | 81.9 | 82.8 | 59.2 | +39.9% |
| llvm | 1 | 78.0 | 79.3 | 56.9 | +39.3% |
| log | 7 | 298.4 | 295.9 | 250.6 | +18.1% |
| BidiTest.txt | 7 | 392.6 | 403.4 | 323.9 | +24.5% |
| llvm | 7 | 386.1 | 393.6 | 320.8 | +22.7% |
| log | 4096 | 993.2 | 1034.7 | 1074.0 | -3.7% |
| BidiTest.txt | 4096 | 1240.8 | 1277.8 | 1297.8 | -1.5% |
| llvm | 4096 | 1373.7 | 1394.0 | 1438.1 | -3.1% |
| log | 131072 | 973.6 | 1093.9 | 1063.9 | +2.8% |
| BidiTest.txt | 131072 | 1197.5 | 1264.7 | 1344.1 | -5.9% |
| llvm | 131072 | 1321.0 | 1258.8 | 1399.4 | -10.0% |

A follow-up release used one distance comparison when the current
prefix covered the window or the entire block fit inside it. In this
paired run it beat stock in **7 of 12** cases. The seventh win changed
to BidiTest at 128 KiB, where the stock rate dropped sharply. The two
runs agree on the six wins at one and seven bytes. Neither establishes
a consistent advantage for larger chunks.

| Input | Chunk bytes | With checksum dispatch | With history checks specialized | Stock stream | Change vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 1 | 61.1 | 60.0 | 45.9 | +30.69% |
| BidiTest.txt | 1 | 75.5 | 77.7 | 56.0 | +38.62% |
| llvm | 1 | 77.3 | 75.8 | 53.7 | +41.23% |
| log | 7 | 304.2 | 305.8 | 254.0 | +20.42% |
| BidiTest.txt | 7 | 365.2 | 373.9 | 300.2 | +24.53% |
| llvm | 7 | 362.4 | 364.1 | 293.3 | +24.11% |
| log | 4096 | 993.2 | 1021.8 | 1022.3 | -0.05% |
| BidiTest.txt | 4096 | 1336.5 | 1322.1 | 1346.3 | -1.80% |
| llvm | 4096 | 1342.3 | 1433.9 | 1434.7 | -0.05% |
| log | 131072 | 998.5 | 998.2 | 1015.6 | -1.71% |
| BidiTest.txt | 131072 | 1195.6 | 1130.7 | 881.4 | +28.28% |
| llvm | 131072 | 1375.2 | 1369.3 | 1405.4 | -2.57% |

A subsequent experiment precomputed FSE transition fields for each
table size and split the symbol spread loop. It beat stock in **5 of
12** cases, losing all six larger chunks. The one-byte log case varied
from 38 to 67 MiB/s on the same binary. The experiment was discarded.
The rebuilt benchmark matched the preceding release binary byte for byte.

#### Reusing history within the frame window

Previously a filter could use its entire allocated buffer before
wrapping, even when the frame required a smaller window. The revised
decoder wraps once more than one spare block follows the live window.
This bounds the active span by the window plus two blocks. Workspace
allocation and the maximum accepted window are unchanged.

The release beat stock in **8 of 12** cases using the same measurement
procedure. All six larger chunks improved over the preceding Ada build.
BidiTest won at both larger sizes. The log and LLVM still trailed stock
by 1.4–2.5% at those sizes.

| Input | Chunk bytes | Previous Ada | Bounded history | Stock stream | Change vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 1 | 71.8 | 72.1 | 52.6 | +37.2% |
| BidiTest.txt | 1 | 87.1 | 87.1 | 62.8 | +38.6% |
| llvm | 1 | 83.3 | 83.6 | 56.9 | +46.9% |
| log | 7 | 349.9 | 348.9 | 295.7 | +18.0% |
| BidiTest.txt | 7 | 422.1 | 426.5 | 339.9 | +25.5% |
| llvm | 7 | 414.8 | 421.0 | 339.6 | +24.0% |
| log | 4096 | 1074.1 | 1096.2 | 1118.0 | -1.9% |
| BidiTest.txt | 4096 | 1364.3 | 1440.3 | 1410.8 | +2.1% |
| llvm | 4096 | 1466.3 | 1506.9 | 1545.7 | -2.5% |
| log | 131072 | 1055.7 | 1102.8 | 1118.2 | -1.4% |
| BidiTest.txt | 131072 | 1352.6 | 1429.0 | 1403.3 | +1.8% |
| llvm | 131072 | 1489.6 | 1532.2 | 1567.7 | -2.3% |

Prefetching the source in the previous history segment before advancing
the three entropy states raised the count to **9 of 12** in the next
paired release comparison. The LLVM win at 128 KiB was only 0.4%.
Both BidiTest rates at large chunk sizes were lower than in the paired
baseline but remained above stock. The other three large-chunk rates
still fell short of stock.

| Input | Chunk bytes | Bounded history | With prefetch | Stock stream | Change vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 1 | 72.3 | 72.6 | 53.7 | +35.2% |
| BidiTest.txt | 1 | 87.9 | 88.1 | 61.6 | +43.1% |
| llvm | 1 | 83.8 | 83.5 | 58.7 | +42.4% |
| log | 7 | 351.8 | 354.9 | 296.9 | +19.5% |
| BidiTest.txt | 7 | 436.0 | 431.2 | 339.8 | +26.9% |
| llvm | 7 | 423.9 | 424.1 | 340.2 | +24.7% |
| log | 4096 | 1056.1 | 1096.4 | 1110.5 | -1.3% |
| BidiTest.txt | 4096 | 1429.3 | 1390.8 | 1379.5 | +0.8% |
| llvm | 4096 | 1494.4 | 1511.2 | 1553.3 | -2.7% |
| log | 131072 | 1085.7 | 1107.2 | 1132.1 | -2.2% |
| BidiTest.txt | 131072 | 1427.4 | 1422.3 | 1400.6 | +1.5% |
| llvm | 131072 | 1507.8 | 1545.7 | 1539.2 | +0.4% |

Two more release comparisons each measured **9 of 12** wins. Handling
zero-bit repeat offsets first left gaps of 0.9% on LLVM at 4 KiB
and 1.3% on both LLVM and the log at 128 KiB. Adding a 16-byte copy
for short matches entirely inside the previous segment moved the
large log win from 4 KiB to 128 KiB. The losses in that run were
2.3% on the log at 4 KiB and 1.6% and 1.1% on LLVM at 4 KiB and
128 KiB respectively. The changing set of wins illustrates why the
count must come from a single comparison.

A separate loop for the previous history segment measured **8 of 12**.
The simpler version was retained.

### Tracking Huffman consumption with a marker bit

Five Huffman lookups inspect at most 55 bits of a 64-bit word. Setting
the low bit before decoding lets the decoder count the consumed bits
with one trailing-zero count after the fifth lookup. The first release
comparison measured **10 of 12** wins. A repeat with identical binaries
measured **8 of 12**. The repeat results below show the remaining gaps
at both large chunk sizes. Rates are in MiB/s.

| Input | Chunk bytes | Previous Ada | With marker | Stock stream | Change vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 1 | 69.0 | 65.7 | 49.7 | +32.3% |
| BidiTest.txt | 1 | 84.1 | 84.3 | 59.1 | +42.6% |
| llvm | 1 | 79.0 | 79.8 | 57.1 | +39.6% |
| log | 7 | 335.0 | 335.7 | 283.7 | +18.3% |
| BidiTest.txt | 7 | 409.5 | 408.5 | 331.5 | +23.2% |
| llvm | 7 | 404.7 | 403.5 | 322.1 | +25.3% |
| log | 4096 | 1023.9 | 1049.2 | 1020.2 | +2.8% |
| BidiTest.txt | 4096 | 1323.3 | 1295.7 | 1336.4 | -3.0% |
| llvm | 4096 | 1386.6 | 1424.3 | 1450.3 | -1.8% |
| log | 131072 | 1083.7 | 1053.7 | 1070.5 | -1.6% |
| BidiTest.txt | 131072 | 1268.6 | 1303.9 | 1270.6 | +2.6% |
| llvm | 131072 | 1486.0 | 1450.2 | 1470.2 | -1.4% |

### Short matches and direct Huffman indexing

The ordinary and packed decoders now copy a short match in one move
when its length fits within the distance. Only the speculative tail
can overlap that move. The packed decoder also compares the total
extra width with the offset width to detect sequences with no extra
length bits. The four-stream Huffman decoder uses the shifted 64-bit
word as its table index.

Both comparisons below pinned the three executables to CPU 5 and
rotated their order. The log (12,240,000 bytes) and LLVM (12,582,912
bytes) used level 10 frames. BidiTest.txt (7,959,974 bytes) used level
7. The window log was 22. Each process warmed up once, then timed two
iterations at one byte, four at seven bytes and eight at both larger
chunk sizes. Only the filter matched the stock input and output limits.

The first release comparison measured **12 of 12** filter wins over
stock libzstd 1.5.5. The previous column uses the marker version.
Rates are MiB/s on the same frames, with five runs per small chunk
and the median of three five-run medians per large chunk. Each win
requires strictly higher throughput before rounding.

| Input | Chunk bytes | Previous Ada | Updated Ada | Stock stream | Change vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 1 | 66.7 | 66.4 | 48.1 | +38.1% |
| BidiTest.txt | 1 | 81.8 | 82.1 | 56.8 | +44.5% |
| llvm | 1 | 67.1 | 75.6 | 54.9 | +37.6% |
| log | 7 | 299.4 | 300.0 | 254.9 | +17.7% |
| BidiTest.txt | 7 | 406.1 | 411.3 | 321.8 | +27.8% |
| llvm | 7 | 404.6 | 403.4 | 324.1 | +24.5% |
| log | 4096 | 1028.4 | 1047.0 | 1040.1 | +0.7% |
| BidiTest.txt | 4096 | 1336.8 | 1305.2 | 1239.5 | +5.3% |
| llvm | 4096 | 1448.7 | 1461.2 | 1417.3 | +3.1% |
| log | 131072 | 1073.3 | 1100.5 | 1030.1 | +6.8% |
| BidiTest.txt | 131072 | 1363.7 | 1397.1 | 1345.7 | +3.8% |
| llvm | 131072 | 1466.3 | 1495.2 | 1494.0 | +0.1% |

The narrowest win above was just 0.1%. Repeating the entire comparison
with the same binaries measured **9 of 12**. The three losses were
within 0.5% of stock. This build reached 12 wins in one run but did
not demonstrate a repeatable lead in all cases.

| Input | Chunk bytes | Previous Ada | Updated Ada | Stock stream | Change vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 1 | 65.3 | 63.2 | 48.0 | +31.6% |
| BidiTest.txt | 1 | 77.2 | 79.1 | 54.2 | +46.0% |
| llvm | 1 | 77.2 | 75.5 | 54.4 | +38.8% |
| log | 7 | 309.5 | 312.7 | 261.2 | +19.7% |
| BidiTest.txt | 7 | 368.1 | 383.5 | 295.8 | +29.7% |
| llvm | 7 | 385.5 | 390.5 | 313.5 | +24.6% |
| log | 4096 | 984.3 | 1051.4 | 1038.8 | +1.2% |
| BidiTest.txt | 4096 | 1318.9 | 1325.0 | 1299.3 | +2.0% |
| llvm | 4096 | 1407.3 | 1414.2 | 1421.3 | -0.5% |
| log | 131072 | 1045.3 | 1034.9 | 1036.8 | -0.2% |
| BidiTest.txt | 131072 | 1292.4 | 1298.6 | 1275.2 | +1.8% |
| llvm | 131072 | 1435.9 | 1436.5 | 1442.9 | -0.4% |

### Repeated release comparisons

For the consistency check, each of three consecutive comparisons must
win all 12 filter cases with the same binaries. Each comparison retains
the input files, chunk sizes, CPU affinity, rotation, iteration counts
and median calculation above. A loss ends the check for that build.
No wins are carried forward between comparisons.

A further comparison of the short-match build measured **11 of 12**.
The log at 128 KiB trailed by 1.9%. Fetching the next match and offset
entries before resolving the current distance also measured **11 of 12**.
The same case trailed by 1.0%. The decoder commits the next states only
after checking the distance and history bounds.

A subsequent build extracted length fields directly from a 64-bit word
and copied checksummed blocks while hashing them. It measured **8 of 12**
on a busy host. LLVM lost at one byte, BidiTest at seven bytes and
128 KiB, and the log at 4 KiB. Throughput on both implementations varied
substantially. The generated x86-64-v4 loop also spilled eight vectors
to the stack across a call to `memmove` per 256-byte group.

Copying each 32-byte stripe beside its hash load eliminated the
`memmove` call and the stack spills on this host. That build measured
**11 of 12**. BidiTest at 4 KiB trailed by 0.8%. Extending the same
approach to blocks drained over multiple filter calls measured
**11 of 12** again. The log at 128 KiB trailed by 3.6%. This version
hashes nonfinal blocks during delivery when at least 256 bytes of
output space remain. Tiny buffers keep the inline drain. Final blocks
and CPU-budgeted decoding retain checksum verification in the normal
decoder step.

| Input | Chunk bytes | Whole-block copy | Partial drains | Stock stream | Change vs stock |
| --- | ---: | ---: | ---: | ---: | ---: |
| log | 1 | 49.6 | 46.6 | 25.0 | +86.6% |
| BidiTest.txt | 1 | 54.5 | 41.8 | 30.9 | +35.5% |
| llvm | 1 | 61.9 | 48.4 | 39.8 | +21.6% |
| log | 7 | 218.8 | 223.2 | 130.3 | +71.4% |
| BidiTest.txt | 7 | 201.9 | 215.4 | 163.2 | +31.9% |
| llvm | 7 | 199.3 | 205.4 | 161.3 | +27.3% |
| log | 4096 | 452.4 | 475.7 | 434.7 | +9.4% |
| BidiTest.txt | 4096 | 798.2 | 793.1 | 716.1 | +10.8% |
| llvm | 4096 | 873.8 | 856.5 | 811.8 | +5.5% |
| log | 131072 | 475.3 | 446.9 | 463.4 | -3.6% |
| BidiTest.txt | 131072 | 751.9 | 766.7 | 716.7 | +7.0% |
| llvm | 131072 | 879.8 | 871.1 | 853.5 | +2.1% |

A repeat after a five-second idle check also measured **11 of 12**.
The log at 128 KiB trailed by 11.7%. An experiment staging batches of
32 matches for more frequent long offsets measured **9 of 12** and
was reverted. The restored release executable matched the previously
tested partial-drain build byte for byte.

### Three consecutive comparisons with the same release binary

Before starting the series, the runner sampled CPU 5 and its sibling
CPU 13 for 45 seconds. Both exceeded the 90% idle threshold (96.2%
and 99.1% respectively). The three comparisons then ran consecutively
without further idle checks or discarded results. Each measured
**12 of 12** filter decode wins against stock libzstd 1.5.5.
The smallest lead was 1.6% on LLVM at 128 KiB in the first comparison.
The earlier results show that contention can reverse small leads.

Each rate column gives Ada / stock in MiB/s. Percentages use unrounded
rates. Each comparison uses its own medians and win count.

| Input | Chunk bytes | Run 1 | Change | Run 2 | Change | Run 3 | Change |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| log | 1 | 69.5 / 51.6 | +34.7% | 69.0 / 51.0 | +35.3% | 68.7 / 47.7 | +44.2% |
| BidiTest.txt | 1 | 84.4 / 59.0 | +43.0% | 83.4 / 58.3 | +43.0% | 83.9 / 58.7 | +43.0% |
| llvm | 1 | 80.3 / 56.8 | +41.3% | 80.1 / 55.1 | +45.3% | 79.1 / 55.9 | +41.5% |
| log | 7 | 344.1 / 282.9 | +21.6% | 346.5 / 279.7 | +23.9% | 343.5 / 277.0 | +24.0% |
| BidiTest.txt | 7 | 411.7 / 327.3 | +25.8% | 415.4 / 324.3 | +28.1% | 257.3 / 204.2 | +26.0% |
| llvm | 7 | 412.5 / 329.5 | +25.2% | 410.9 / 321.7 | +27.7% | 387.0 / 300.6 | +28.8% |
| log | 4096 | 1135.5 / 1063.2 | +6.8% | 1122.9 / 1061.4 | +5.8% | 1111.0 / 1061.2 | +4.7% |
| BidiTest.txt | 4096 | 1480.4 / 1349.5 | +9.7% | 1475.8 / 1352.8 | +9.1% | 1497.8 / 1382.2 | +8.4% |
| llvm | 4096 | 1564.9 / 1505.4 | +4.0% | 1552.4 / 1513.0 | +2.6% | 1563.1 / 1515.1 | +3.2% |
| log | 131072 | 1150.9 / 1062.6 | +8.3% | 1117.2 / 1061.9 | +5.2% | 1147.2 / 1069.0 | +7.3% |
| BidiTest.txt | 131072 | 1440.1 / 1336.0 | +7.8% | 1476.8 / 1340.0 | +10.2% | 1413.7 / 1344.7 | +5.1% |
| llvm | 131072 | 1548.3 / 1523.9 | +1.6% | 1557.9 / 1514.4 | +2.9% | 1572.8 / 1508.7 | +4.2% |

## Paired performance checks

For the cross-codec matrix, run `./tools/bin/audit_driver check-performance paired.csv`
on the summary produced with both candidate and baseline probes. Use the same
host and CPU affinity for both, with no competing builds. The check expects
56 cases including four new LZMA rows. Each direction must retain at least
85% of baseline throughput by median across the 52 paired ratios. A case
with at most 10% spread (maximum divided by minimum at most 1.10) must
retain at least 70%. Recheck failures on a quiet host. Hosted CI gates
resources separately because timing varies across runners.

### Candidate review after c114624

The [review matrix](codec_review.csv) compares the fixes with `c114624` on a
Ryzen 7 7840U running Linux x86-64 with GNAT 15.2. Both probes used the release
library and dependencies built with the stack audit flags, the heap audit project
at `-O3` and CPU affinity 2 and 3. The corpus, codec settings and worker counts
follow the [cross-codec matrix](#cross-codec-matrix). Each case used 131,085 bytes,
one heap audit and three timing runs per version. The runner alternated versions.
Its standard 52-case comparison excludes the four standalone LZMA rows, which
were measured only for the candidate.

All 56 candidate cases passed byte comparison. Median candidate throughput was higher
in 32 of 52 encoding cases and 29 of 52 decoding cases. Median paired throughput
ratios were 1.009 for encoding and 1.015 for decoding. The performance checks
passed. The host was only 63% idle during measurement, so the small differences
are inconclusive.

### Follow-up measurements after XZ worker changes

All three repeats used the same compiler, build profiles, corpus, modes, CPU affinity
(2 and 3) and three timing repetitions as the cross-codec matrix above.
Each began after a five-second sampling interval with at least 80% host
idle time. Background work resumed during the first two runs. The idle column gives
the share of aggregate CPU ticks spent idle over the measurement interval.
The final two columns give median candidate/baseline throughput ratios.

| Run | Host idle | Faster encode | Faster decode | Encode ratio | Decode ratio |
| --- | ---: | ---: | ---: | ---: | ---: |
| [First](codec_repeat_1.csv) | 34% | 24/52 | 38/52 | 0.993 | 1.082 |
| [Second](codec_repeat_2.csv) | 28% | 30/52 | 26/52 | 1.035 | 0.999 |
| [Quiet host](codec_repeat_idle.csv) | 85% | 23/52 | 30/52 | 0.991 | 1.018 |

All 56 cases per run passed the byte comparison and all three summaries
passed the regression thresholds. The final run started at 95% idle after
the other release jobs finished. Its median ratios are close to parity.
The variability across runs prevents a reliable speedup claim.
