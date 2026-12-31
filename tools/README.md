# Zlib tools

These command-line tools use only the public `Zlib` root package.

Run `./tools/bin/benchmark_driver xz` from the repository root with release builds
of `codec_interop_check` and `zstd_file`. The driver benchmarks both native
codecs and the stock commands and verifies cross-decoding. Set
`XZ_BASELINE` to a saved release `codec_interop_check` to compare two XZ
builds and require identical compressed bytes. Paired mode accepts
`XZ_BENCH_LEVEL` from 1 through 9 and defaults to 3. See the
[measurement procedure](../docs/BENCHMARKS.md#xz-encoder-and-indexed-decoder).

Build:

```sh
(cd tools && alr build)
```

## Source distribution

Build the standalone audit and release tools from the repository root with
`alr exec -- gprbuild -P tools/drivers/drivers.gpr`.

From the repository root run `./tools/bin/release_driver package` followed by
`./tools/bin/release_driver verify`. Both accept an optional directory
instead of `obj/packages`. See [release packaging](../docs/TESTING.md#release-source-archive)
for the archive contents, local verification and workflow triggers.

## Codec interoperability

Run `./tools/bin/codec_interop --required` to require the Linux CI tool set
and run the 7z corpus in both directions. RISC-V is not a supported
platform, so its filter is left out; `ZLIB_CHECK_RISCV=1` includes it. Use the
separate [worker probes](../docs/HEAP_USAGE.md#worker-batches)
and [codec matrix](../docs/BENCHMARKS.md#cross-codec-matrix) for release measurements.

Run `./tools/bin/codec_interop` after building the tools. It calls
`codec_interop_check` for deterministic LZ4 and Brotli boundary inputs
(seed 0x49A383C1), native archive round trips and independent decoding.
It also checks XZ headers, filter properties, index and footer errors.
The no-argument tool run injects consumer failures and checks backpressure
and cancellation after worker batches. The shell checks include stock ZIP
and 7z writers, solid filters and native writer output read by 7-Zip.
The ZIP tests use `zipnote` for large central records and HWZip for
legacy methods when available. Set `LARGE_ARCHIVES=1` for 7z offsets above
2 GiB and `LARGE_RAR=1` for a 5 GiB dictionary with UnRAR 7 or newer.
Allow about 8 GiB of RAM for the latter.
Set `XZ_MATRIX=1` for the full XZ filter order and integrity check sweep.
The driver also verifies full-chunk parsing with a 96 KiB dictionary,
adaptive context settings, both block sizes and CRC64. Reproduce the writer
with `tools/bin/codec_interop_check --xz-extreme input output.xz 9`.
See [testing](../docs/TESTING.md#optional-codec-interoperability) for the
external programs and skipped cases.

## Zstandard

```sh
./tools/bin/zstd_file train samples.bin sample.dict
./tools/bin/zstd_file encode input.bin packed.zst sample.dict
./tools/bin/zstd_file decode packed.zst restored.bin sample.dict
./tools/bin/zstd_file seekable input.bin indexed.zst
./tools/bin/zstd_file parallel indexed.zst restored-parallel.bin
./tools/bin/zstd_file workers indexed.zst restored-four.bin 4
./tools/bin/zstd_file range indexed.zst slice.bin 0 128
./tools/bin/zstd_file single input.bin parallel.zst
./tools/bin/zstd_file workspace input.bin buffer.zst
./tools/bin/zstd_file arena input.bin arena.zst
./tools/bin/zstd_file level input.bin fast.zst -3
./tools/bin/zstd_interop  # optional, requires zstd
./tools/bin/benchmark_driver zstd
ZSTD_WINDOW_LOG=22 ZSTD_LEVELS=10,12 ZSTD_CROSS_DECODE=1 ./tools/bin/benchmark_driver zstd
ZSTD_LEVELS=6,7,8,9,10 ZSTD_BENCH_RUNS=7 ./tools/bin/benchmark_driver zstd
ZSTD_LEVELS=-256,0,11,16,22 ZSTD_BENCH_RSS=1 ./tools/bin/benchmark_driver zstd  # Linux with GNU time
ZSTD_DECODE_FRAMES=16 ZSTD_DECODE_WORKERS=4 ZSTD_CROSS_DECODE=1 ./tools/bin/benchmark_driver zstd
ZSTD_DECODE_FRAMES=16 ./tools/bin/benchmark_driver zstd  # time concatenated decoding
ZSTD_DECODE_FRAMES=16 ZSTD_PARALLEL_DECODE=1 ./tools/bin/benchmark_driver zstd  # three Ada workers
ZSTD_CROSS_DECODE=1 ./tools/bin/benchmark_driver zstd   # also decode the other encoder's frames
./tools/bin/soak_zstd 12500
./tools/bin/zlib_bench_zstd 1048576 3
./tools/bin/zlib_bench_zstd 1048576 3 4096 src/zlib.adb all
ZSTD_WINDOW_LOG=22 ./tools/bin/benchmark_driver streams \
  /tmp/previous-zstd-bench tools/bin/zlib_bench_zstd src/zlib.adb 10 4096
./tools/bin/zlib_bench_zstd 4096 3 31 - 6 src/zlib.ads sync  # train once and flush filter after each chunk
```

Choose new output paths. The optional dictionary argument works with
`encode`, `decode`, `seekable` and `single`. The two-worker encoder writes
independent frames by default. The `parallel` decoder uses three workers.
The `workers` command takes a worker count from 1 through 16 and uses
the same dictionary-free input as the comparison driver.
The `range` command takes a zero-based offset and length in decoded bytes.
Use `single` to compress blocks with shared input history
in a single frame, or `seekable` to append an index. The `level` command uses
one worker and defaults to a 1 MiB window. Append a window log from 17
through 26 after the level to change it. The comparison driver accepts
`ZSTD_WINDOW_LOG=17` through `23` to set both encoders within the decoder’s
8 MiB limit. The `workspace` command loads the full input
and allocates the destination before compression. Training selects up to
16 KiB of content. The decode command limits output to 256 MiB.
The benchmark takes a byte count and repeat count. Add a chunk size to
measure callbacks, a prepared workspace and a filter. A fourth argument
selects a corpus file (overriding the byte count) or `-` for synthetic
inputs. A fifth selects a level or `all` for all nonnegative levels and
three negative settings. Set `ZSTD_WINDOW_LOG=17` through `23` to select
the one-shot or streaming window and include it in the benchmark CSV.
See [benchmark details](../docs/BENCHMARKS.md#zstandard).

## Other tools

```sh
./tools/bin/zlib_deflate_stored_file INPUT OUTPUT.z
./tools/bin/zlib_deflate_fixed_file INPUT OUTPUT.z
./tools/bin/zlib_deflate_dynamic_file INPUT OUTPUT.z
./tools/bin/zlib_inflate_file [--header=zlib|gzip|raw] INPUT OUTPUT
./tools/bin/zlib_compress_file --level=6 INPUT OUTPUT.z
./tools/bin/gzip_file --level=6 INPUT OUTPUT.gz
./tools/bin/zlib_streaming_roundtrip INPUT
./tools/bin/gzip_streaming_roundtrip INPUT
./tools/bin/raw_deflate_file --level=6 INPUT OUTPUT.deflate
./tools/bin/raw_inflate_file INPUT.deflate OUTPUT
./tools/bin/gzip_metadata_file --mode=auto --name=payload.bin --comment=demo --mtime=0 --os=255 INPUT OUTPUT.gz
./tools/bin/smoke_test
./tools/bin/seven_zip_interop_check
```

`tools/bin/check_all` runs the release checklist and fails fast.
`tools/bin/seven_zip_interop_check` is optional: it runs stock-7z
interoperability checks for method, filter, corpus, file-list directory, BCJ2,
solid, encrypted listing/wrong-password, and multi-volume cases when `7z` is on
`PATH`. It probes the stock `RISCV` filter and runs RISC-V cases when available;
it skips successfully when `7z` is not available, or when the installed `7z`
predates the RISC-V method. The final line reports executed check count and
skip count.

## Optional benchmarks

Ada-only benchmark/profiling tools are included. They are intentionally not part
of the correctness test runner and should not be used for wall-clock assertions.
The compression benchmarks verify roundtrips by default and fail with a non-zero
process exit status on compression, inflate, parsing, or verification errors.
Repeated runs report last-run and aggregate ratio plus minimum, maximum, and
average byte counts, which are intended for local before/after comparisons.

Build all tools with:

```sh
(cd tools && alr build)
```

Compression benchmarks:

```sh
./tools/bin/zlib_bench_deflate --pattern=text-like --size=1048576 --wrapper=zlib --mode=auto --repeat=5
./tools/bin/zlib_bench_gzip --input payload.bin --mode=dynamic --input-chunk=4096 --output-chunk=1024
./tools/bin/zlib_bench_raw --pattern=repeated --size=1048576 --level=6 --no-verify
./tools/bin/zlib_bench_matrix --size=1048576 --repeat=3
```

Compression benchmark options:

```text
--input FILE
--pattern=random-ish|repeated|text-like
--size BYTES
--wrapper=zlib|gzip|raw
--mode=stored|fixed|dynamic|auto
--level=0..9
--input-chunk BYTES
--output-chunk BYTES
--repeat N
--no-verify
```

`--mode` and `--level` are mutually exclusive. When `--input` is not supplied,
the tools use deterministic Ada-generated synthetic input.
`zlib_bench_matrix` runs a compact CSV matrix across random-ish, repeated, and
text-like synthetic inputs, zlib/gzip/raw wrappers, and levels 0, 1, 6, and 9.
Rows include last-run ratio, aggregate ratio, minimum/maximum/average compressed
bytes, and percentage saved relative to the input size. It is intended for quick
local before/after comparisons, not release gating.

Inflate benchmark:

```sh
./tools/bin/zlib_bench_inflate --input payload.z --wrapper=zlib --expect-size=1048576 --repeat=5
```

Inflate benchmark options:

```text
--input FILE
--wrapper=zlib|gzip|raw
--input-chunk BYTES
--output-chunk BYTES
--repeat N
--expect-size BYTES
```


## Raw Deflate tools

Public-API raw Deflate tools:

- `raw_deflate_file (--mode=stored|fixed|dynamic|auto | --level=0..9) INPUT OUTPUT`
- `raw_inflate_file INPUT OUTPUT`
- `raw_roundtrip INPUT`
- `raw_vs_zlib_vs_gzip INPUT`

`raw_deflate_file` writes raw Deflate payload bytes only. The output has no zlib
header, no Adler-32 trailer, no gzip header, no CRC32 trailer, and no ISIZE
trailer. Use `raw_inflate_file` for the raw-inflate convenience API,
or use `zlib_inflate_file --header=raw` for the general explicit-wrapper path.

Build and smoke-test with:

```sh
(cd tools && alr build)
./tools/bin/smoke_test
```

## Gzip metadata tool

`gzip_metadata_file` writes a gzip member with explicit `GZip_Metadata`. It sets
`FNAME`, `FCOMMENT`, `MTIME`, `OS`, and `FHCRC`, then writes the gzip payload
with the selected compression mode. Metadata is accepted only for gzip output;
zlib and raw Deflate tools continue to emit wrapper-specific output without
gzip metadata.


## Compression level option

`zlib_compress_file`, `gzip_file`, and `raw_deflate_file` accept either an exact
`--mode=stored|fixed|dynamic|auto` option or a broad `--level=0..9` option.
Level `0` maps to stored output, level `1` maps to fixed-Huffman output, and
levels `2..9` map to Auto in this release.

## Deterministic fuzzing tools

The release includes deterministic Ada-native fuzz drivers under `tools/fuzz/`. They
are built by `tools/tools.gpr` and accept optional positional arguments:

```text
<iterations> <seed>
```

Available drivers:

- `fuzz_xz`
- `fuzz_zstd_roundtrip`
- `fuzz_zstd_mutation`
- `fuzz_inflate`
- `fuzz_streaming_inflate`
- `fuzz_compress_roundtrip`
- `fuzz_compress_levels`
- `fuzz_wrapper_mix`
- `fuzz_dictionary`
- `fuzz_gzip_metadata`
- `fuzz_mutation`
- `fuzz_flush`
- `fuzz_lifecycle`
- `fuzz_tiny_buffers`

Each summary includes target, seed, iteration count, deterministic result counts,
crash count, digest, last input length, and a hex snippet for reproduction.
The drivers use target-aware exit policy: arbitrary/corrupted-input targets allow
deterministic decode failures, while roundtrip-style targets fail on any
deterministic failure or crash. `tools/bin/check_all` runs short deterministic
fuzz smoke passes; longer fuzzing is manual.

Fuzz driver coverage:

| Driver | Purpose |
| --- | --- |
| `fuzz_xz` | XZ levels, dictionaries, indexed ranges, mutations and truncation |
| `fuzz_zstd_roundtrip` | Zstandard level and incremental decode round trips |
| `fuzz_zstd_mutation` | coverage-guided mutation of Zstandard frames and seek tables |
| `fuzz_inflate` | arbitrary complete zlib/gzip/raw inflate inputs |
| `fuzz_streaming_inflate` | arbitrary streaming inflate inputs, chunking, and small outputs |
| `fuzz_compress_roundtrip` | generated payload roundtrips across wrappers and modes |
| `fuzz_compress_levels` | level 0..9 policy roundtrips across wrappers |
| `fuzz_wrapper_mix` | wrapper mismatch rejection and gzip multi-member input policy |
| `fuzz_dictionary` | preset-dictionary success and mismatch behavior |
| `fuzz_gzip_metadata` | gzip FEXTRA/FNAME/FCOMMENT/MTIME/OS/XFL/FHCRC output paths |
| `fuzz_mutation` | corrupted stream rejection for zlib, gzip, and raw Deflate |
| `fuzz_flush` | valid streaming compression flush sequences across wrappers and modes |
| `fuzz_lifecycle` | invalid inflate/compress lifecycle and flush sequencing |
| `fuzz_tiny_buffers` | one-byte/tiny-buffer decode paths for raw, zlib, gzip, and dictionary streams |

Detailed seed/reproducibility rules are in `docs/FUZZING.md`.

## Stack and heap usage

The [release stack audit](../docs/STACK_USAGE.md) covers compiler frame sizes and runtime high-water marks.
The [heap audit](../docs/HEAP_USAGE.md) measures peak live allocations and tests allocation failures.
Both GNAT-specific probes build separately from the regular tools.
