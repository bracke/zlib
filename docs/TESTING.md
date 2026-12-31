# Testing and release checklist

The test suite is organized by public contract, internal subsystem, malformed
input behavior, streaming behavior, interoperability fixtures, and release
boundary checks.

The external codec checks exercise Swap2 and Swap4 in both directions,
including partial words and solid streams. They compare executable modes and
timestamps for a nested tree archived by stock 7-Zip as ZIP and 7z, using
both file and image extraction.

The external codec checks read empty ZIP and 7z archives created by 7-Zip
and verify encrypted headers and data in both directions with a UTF-8
password containing a supplementary character. They also verify Deflate64
files written here and read stock solid Deflate64 folders with and without AES.

The archive regressions include prefixed ZIP32 and ZIP64 files, a 7z
signature crossing a read boundary, multi-folder encoded headers, rejected
stream count mismatches and invalid UTF-16LE. The interoperability driver
checks Japanese and supplementary characters in both directions with 7-Zip
and extracts a 7z archive after a stub larger than 1 MiB.

## Main commands

Validation must use the Alire GNAT 15 toolchain. The crate manifests require
`gnat_native = "^15"`, and `tools/bin/check_all` plus `check_zlib` fail if
`alr exec -- gnatls --version` does not report GNATLS 15.x. Do not run plain
system `gnat*`, `gnatprove`, or `gprbuild` for validation; they may resolve to
an older compiler outside Alire.

Build each crate to generate its Alire configuration, then run the aggregate checklist.

```sh
alr build
alr exec -- gnatls --version
(cd tests && alr build)
(cd examples && alr build)
(cd tools && alr build)
./tools/bin/check_all
```

For a focused proof run, use `alr exec -- gnatprove -P zlib.gpr --level=4`.
For the development tests alone, use `(cd tests && alr build && ./bin/tests)`.

The Ada smoke test must exercise `Deflate_Stored_File`, `Deflate_Fixed_File`,
and `Deflate_Dynamic_File` through `Inflate_File` so the command-line wrappers remain
wired into the release path.

`tools/bin/check_all` runs this checklist and fails fast. It calls
`check_zlib --contracts-only` for the manifest, source, documentation and example
checks. The aggregate driver runs the build, GNATprove, tests and smoke test
once. Standalone `check_zlib` without arguments still runs the full sequence.

## Test categories

The expected suite categories are:

- `zlib_ar_tests`
- `zlib_auto_block_selection_tests`
- `zlib_bit_writer_tests`
- `zlib_bits_tests`
- `zlib_block_chooser_tests`
- `zlib_cab_tests`
- `zlib_public_tests`
- `zlib_compression_conformance_tests`
- `zlib_compression_level_tests`
- `zlib_consumer_fixture_tests`
- `zlib_cpio_tests`
- `zlib_crc32_tests`
- `zlib_cross_api_equivalence_tests`
- `zlib_deflate_auto_tests`
- `zlib_deflate_dynamic_tests`
- `zlib_deflate_fixed_tests`
- `zlib_deflate_raw_auto_tests`
- `zlib_deflate_raw_bridge_tests`
- `zlib_deflate_raw_dynamic_tests`
- `zlib_deflate_raw_fixed_tests`
- `zlib_deflate_raw_stored_tests`
- `zlib_deflate_stored_tests`
- `zlib_dictionary_tests`
- `zlib_file_tests`
- `zlib_fuzz_smoke_tests`
- `zlib_git_fixture_tests`
- `zlib_gzip_broader_compat_tests`
- `zlib_gzip_metadata_tests`
- `zlib_gzip_multimember_tests`
- `zlib_gzip_output_tests`
- `zlib_huffman_builder_tests`
- `zlib_huffman_tests`
- `zlib_inflate_dynamic_tests`
- `zlib_insufficient_memory_tests`
- `zlib_inflate_fixed_tests`
- `zlib_inflate_raw_api_tests`
- `zlib_inflate_with_header_tests`
- `zlib_interop_fixture_tests`
- `zlib_iso_tests`
- `zlib_lazy_compression_tests`
- `zlib_lazy_matcher_tests`
- `zlib_long_path_tests`
- `zlib_lz77_matcher_tests`
- `zlib_malformed_conformance_tests`
- `zlib_malformed_tests`
- `zlib_one_shot_streaming_bridge_tests`
- `zlib_performance_regression_tests`
- `zlib_public_checksum_tests`
- `zlib_raw_compression_api_tests`
- `zlib_raw_cross_wrapper_conformance_tests`
- `zlib_raw_release_tests`
- `zlib_rar_tests`
- `zlib_release_contract_tests`
- `zlib_seven_zip_filter_tests`
- `zlib_seven_zip_lzma_interop_tests`
- `zlib_seven_zip_tests`
- `zlib_sliding_window_tests`
- `zlib_stream_bits_tests`
- `zlib_streaming_api_tests`
- `zlib_streaming_compress_auto_tests`
- `zlib_streaming_compress_bounds_tests`
- `zlib_streaming_compress_conformance_tests`
- `zlib_streaming_compress_dynamic_tests`
- `zlib_streaming_compress_finish_tests`
- `zlib_streaming_compress_fixed_tests`
- `zlib_streaming_compress_flush_tests`
- `zlib_streaming_compress_gzip_tests`
- `zlib_streaming_compress_level_tests`
- `zlib_streaming_compress_lifecycle_tests`
- `zlib_streaming_compress_raw_auto_tests`
- `zlib_streaming_compress_raw_dynamic_tests`
- `zlib_streaming_compress_raw_fixed_tests`
- `zlib_streaming_compress_raw_stored_tests`
- `zlib_streaming_compress_stored_tests`
- `zlib_streaming_compression_api_tests`
- `zlib_streaming_compression_release_tests`
- `zlib_streaming_dictionary_tests`
- `zlib_streaming_equivalence_tests`
- `zlib_streaming_file_tests`
- `zlib_streaming_finish_tests`
- `zlib_streaming_gzip_metadata_tests`
- `zlib_streaming_gzip_tests`
- `zlib_streaming_inflate_dynamic_tests`
- `zlib_streaming_inflate_fixed_tests`
- `zlib_streaming_inflate_stored_tests`
- `zlib_streaming_lifecycle_tests`
- `zlib_streaming_raw_deflate_tests`
- `zlib_wrapper_tests`
- `zlib_wrapper_mode_conformance_tests`
- `zlib_zip_aes_tests`
- `zlib_zip_external_codec_tests`
- `zlib_zip_entry_count_tests`

`tests/src/tests.adb` loads `All_Suites`, which loads `Zlib_Suite`.
`tests/src/zlib_suite.adb` must register every test package, including `zlib_raw_cross_wrapper_conformance_tests` and `zlib_raw_release_tests`.
`tools/bin/check_all` enforces that every `tests/src/zlib_*_tests.ads` package
has a matching body, registers at least one AUnit routine, is both withed and
added to `Zlib_Suite`, and is listed in this inventory. It also rejects orphan
`zlib_*_tests.adb` bodies without specs and stale inventory bullets for removed
or renamed test packages, so test coverage cannot silently disappear from the
release path or remain overstated in the docs.

`zlib_streaming_compression_api_tests` verifies compression filter lifecycle,
reset, open/closed state, out-parameter initialization, and unsupported
configuration errors. `zlib_streaming_compress_stored_tests`, `zlib_streaming_compress_fixed_tests`,
and `zlib_streaming_compress_dynamic_tests` verify the zlib streaming
compressors, including small buffers, byte-sized chunks, finalization, direct
Adler-32 footer validation, inflate roundtrips, large-block splitting,
No_Flush finalization rules, and unsupported header combinations.

## Release contract checks

The release contract tests simulate an external consumer using only:

```ada
with Zlib;
```

They exercise the one-shot API, streaming inflate API, streaming compression
API, public enums, public exceptions, and `Status_Image`. They must not depend on internal packages such as `Zlib.Bits`,
`Zlib.Bit_Writer`, `Zlib.Deflate_Tables`,
`Zlib.Dynamic_Compress`, `Zlib.Fixed_Compress`, `Zlib.Huffman`,
`Zlib.Huffman_Builder`, `Zlib.Raw_Inflate`, `Zlib.Sliding_Window`,
`Zlib.Stream_Bits`, `Zlib.Stream_Inflate`, or `Zlib.Wrapper`. The streaming compression release-hardening suite keeps an external-style compression contract so that public root visibility remains covered when streaming compression changes.

## Fixture policy

Regression and interoperability fixtures are fixed byte vectors stored in Ada
tests. The test suite must not generate fixtures with Python or require system
`zlib` at runtime. External tool comparisons may be added as optional manual
checks, but normal release tests must remain Ada-only and deterministic.

## Performance-regression tests

`Zlib_Performance_Regression_Tests` is intentionally correctness-oriented. It
uses large compressed fixtures, tiny streaming input/output buffers, and a stored
stream larger than the 32 KiB Deflate history window to catch behavior changes
from internal optimization work. These tests must not assert wall-clock timing.

Optional benchmark executables live under `tools/` and are built with
`(cd tools && alr build)`; they are for local smoke measurements only.

## Conformance suites

The release-hardening suites include:

- `zlib_fixture_data`: frozen hardcoded fixtures; no runtime generation and no
  dependency on system zlib;
- `zlib_wrapper_mode_conformance_tests`: one-shot default auto-detection and
  strict concrete wrapper-mode behavior;
- `zlib_cross_api_equivalence_tests`: one-shot, streaming, chunk matrix, and
  zlib file API equivalence;
- `zlib_malformed_conformance_tests`: malformed/truncated zlib, gzip, and raw
  Deflate matrix;
- `zlib_compression_conformance_tests`: deterministic zlib-wrapped compression
  output and Adler validation;
- `zlib_consumer_fixture_tests`: `version`- and `HttpClient`-shaped regression
  fixtures without importing those crates;
- `zlib_streaming_compression_release_tests`: final streaming compression
  release-hardening matrix for large payloads, one-byte buffers, repeated-run
  determinism, cross-API semantic equivalence, trailer endian/checksum checks,
  wrong-wrapper rejection, cleanup behavior, and public-root API use.


## Streaming compression conformance matrix

`zlib_streaming_compress_conformance_tests` is the cross-wrapper streaming compression matrix. It covers:

- `Zlib_Header`, `Default`, and `GZip`;
- `Stored`, `Fixed`, `Dynamic`, and `Auto`;
- empty, small text, Git-shaped, binary, repeated, and block-sized-or-larger payload fixtures;
- deterministic output for repeated runs with identical chunking;
- one-byte input/output buffers and full-buffer chunking;
- strict zlib-vs-gzip-vs-raw wrapper failure behavior;
- `Raw_Deflate` compression behavior for Stored, Fixed, Dynamic, and Auto.

The suite is Ada-only. Fixtures are constants in the test package or in `zlib_fixture_data`; there is no runtime Python generation and no dependency on a system zlib library.

## Final streaming compression suites

The completed streaming compression implementation is covered by these suites:

- `zlib_streaming_compression_api_tests`
- `zlib_streaming_compress_stored_tests`
- `zlib_streaming_compress_fixed_tests`
- `zlib_streaming_compress_dynamic_tests`
- `zlib_streaming_compress_gzip_tests`
- `zlib_streaming_compress_auto_tests`
- `zlib_streaming_compress_lifecycle_tests`
- `zlib_streaming_compress_finish_tests`
- `zlib_streaming_compress_bounds_tests`
- `zlib_streaming_compress_conformance_tests`
- `zlib_streaming_compression_release_tests`

Run the full test executable with:

```sh
(cd tests && alr exec -- gprbuild -P tests.gpr && ./bin/tests)
```

The public examples and tools must compile, and the smoke test must exercise both zlib and gzip streaming compression output:

```sh
(cd examples && alr build)
(cd tools && alr build)
./tools/bin/check_all
```

## Raw cross-wrapper conformance tests

`zlib_raw_cross_wrapper_conformance_tests` is registered in the test suite. The suite covers the complete zlib/gzip/raw wrapper matrix across
`Stored`, `Fixed`, `Dynamic`, and `Auto`, using empty, short text, Git-shaped,
binary, repeated, and large multi-block payloads.

The suite asserts that:

- zlib output roundtrips only through `Inflate`/`Zlib_Header`;
- gzip output roundtrips only through `GZip`;
- raw Deflate output roundtrips only through `Raw_Deflate`;
- wrong-wrapper one-shot calls return a stable non-`Ok` status;
- wrong-wrapper streaming calls raise `Zlib_Error` and remain cleanup-safe;
- one-shot and streaming raw compression are byte-equivalent for matching input,
  mode, and chunking;
- raw `Stored`, `Fixed`, `Dynamic`, and `Auto` output remains deterministic under
  tiny input and output buffers.

## Raw release hardening tests

`zlib_raw_release_tests` proves that raw Deflate compression is release-ready without changing APIs, wrappers, algorithms, or lifecycle behavior. The suite covers large binary/repeated/Git-shaped payloads, payloads spanning many Deflate blocks, one-byte input and output buffers, alternating empty/non-empty input, many `Compress` and `Compress_Flush` calls before `Finish`, final-output draining, repeated-run determinism, one-shot versus streaming semantic equivalence, wrapper strictness, raw-output structure sanity, cleanup/failure lifecycle behavior, and external-style root-package use.

Raw release tests intentionally use deterministic Ada-generated payloads only. They do not shell out to Python or external compressors. The accepted equivalence contract for one-shot raw compression versus streaming raw compression is semantic equivalence: both outputs must inflate to the same payload, remain deterministic for fixed inputs/chunking, and remain wrapper-strict. Byte-identical output is not required unless a specific implementation path separately guarantees it.

## Raw Deflate compression test suites

Raw compression and wrapper separation are covered by these suites:

- `zlib_streaming_compress_raw_stored_tests`
- `zlib_streaming_compress_raw_fixed_tests`
- `zlib_streaming_compress_raw_dynamic_tests`
- `zlib_streaming_compress_raw_auto_tests`
- `zlib_deflate_raw_stored_tests`
- `zlib_deflate_raw_fixed_tests`
- `zlib_deflate_raw_dynamic_tests`
- `zlib_deflate_raw_auto_tests`
- `zlib_raw_cross_wrapper_conformance_tests`
- `zlib_raw_release_tests`
- `zlib_deflate_raw_bridge_tests`
- `zlib_zstd_tests`
- `zlib_bzip2_tests`
- `zlib_brotli_tests`

The Zstandard suite checks merged seek entries, full index verification,
parallel blocks, background worker reuse, training scores and borrowed history.
Regression cases cover array bounds ending at `Natural'Last` and the combined
cost of index verification. The backward writer tests compare each pair
of field widths from 0 to 32 against a bit-by-bit reference, including
the end mark, exact buffer capacity and reuse after reset.
Grouped writes cover widths 0 through 56 at every bit alignment.
Stream tests compare delayed history moves with fixed workspace output
across a repeated block, multiple history moves and a short final block.
A bit-by-bit oracle checks backward reads at
every width from 0 to 32, including all eight end-marker positions and
zero padding. It also checks three-field sequence reads at every bit position,
including zero-width fields, truncated groups and reads of 56 to 62 bits
across the 57-bit threshold for direct word loads. Consecutive sequence
reads cross several word boundaries before returning to cached reads for
the tail. Huffman tests cover all eight end-marker positions around the
57-bit cutoff, missing and trailing bits, output ending at `Natural'Last`
and a batch of five 11-bit codes. A four-block frame reuses a literal
tree, replaces it with a sparse tree and reuses the replacement. A
following frame must reject a request to reuse that tree.
Highest-bit tests cover powers of two and their neighbors through
`Natural'Last`. Long matches exercise dictionary, wrapped history and
overlapping output copies with both scalar and optimized decoding. Matches
of 4095, 4096 and 4097 bytes at distance 4096 cover the transition from
a single slice copy to a match that reads its own output. File tests
compare every decoded byte across multiple 32 KiB reads and verify that
an input limit one byte below the file size prevents any delivery.
XXH64 tests check reference digests at all eight byte alignments and with
a full 32-byte stripe ending at `Natural'Last`.
FSE tests cover symbol 255, state 511, zero-bit and nine-bit transitions,
and a truncated three-state update that must leave all states unchanged.
Encoder tests compare batched FSE state changes and output bytes against
three individual symbol writes for 4,096 combinations. A 60,001-byte
literal run followed by its copy exercises extra bits spanning two words.
The match finder tests vary the first differing bit at byte offsets 0 through
152, compare scalar and optimized frames across all six explicit strategies,
and check the decoded bytes. A two-block test compares scalar and optimized
binary-tree and optimal compression using unaligned 16-byte keys whose
first and last differing bytes imply opposite sort orders.
Dictionary inputs of 1 through 17 payload bytes compare all six search
strategies against scalar insertion across the three-byte hash, eight-byte
prefix and 16-byte key boundaries. A dictionary with successively longer
matches checks repeated lazy lookahead against the scalar implementation
and the path that polls for cancellation.
Greedy and lazy encoders also compare reused hash chains against a full
rebuild after window slides, repeated-byte blocks, and sync and full flushes
with 128 KiB and 512 KiB windows.
Fast and double-fast tests compare explicit and automatic strategies on
a shifted copy of pseudorandom input after an extended literal run. Both
also exercise window slides and flushes with scalar and optimized comparisons.
The workspace test switches between all six explicit strategies without
preparing new storage and compares each frame with a fresh encoder's output.
The level-18 regression case duplicates runs of 3 through 130 bytes. It
checks the encoded size and XXH64 digest against the original per-edge
cost calculation, then decodes and compares the full payload.

The ring fill, wrap and output buffer growth arithmetic has SPARK contracts.
GNATprove also checks bounds and termination for overlapping match expansion.
Run
`alr exec -- gnatprove -P zlib.gpr -u zlib-zstd_bounds.adb --level=1 --report=all`
to check those helpers independently.

The Zstandard suite includes one-byte filter buffers, flush and close
behavior, cumulative output budgets, cross-block history, raw and trained
dictionaries, ordered parallel frames, and seekable image and file reads.
The CPU-budget tests wait for the calling thread's CPU clock to advance
inside a probe that always returns False. This exercises budget exhaustion
even when a short decode would fit between Windows clock ticks. The seek
test deletes the file after one-shot reads, failed verification, reopening
and explicit index closure. Windows rejects deletion if a reader still holds the file open.

Standard test command:

```sh
(cd tests && alr exec -- gprbuild -P tests.gpr && ./bin/tests)
```

Release verification also builds examples and tools and runs the smoke tests:

```sh
(cd examples && alr build)
(cd tools && alr build)
./tools/bin/check_all
```

## Gzip metadata coverage

Gzip metadata output is covered by `zlib_gzip_metadata_tests`,
`zlib_streaming_gzip_metadata_tests`, `examples/gzip_with_metadata.adb`, and the
`gzip_metadata_file` path in `tools/bin/smoke_test`. These checks prove that the
legacy minimal gzip header remains unchanged, metadata fields are emitted only
when requested, invalid NUL-containing metadata is rejected, trailer CRC32/ISIZE
remain payload-only, and streaming metadata output makes progress with one-byte
output buffers.

Gzip *header* parsing (the read side: `Read_GZip_Header` plus the `Is_Valid` /
`Name` / `Comment` / `MTime` / `OS` / `XFL` / `Extra` accessors) is covered by
`zlib_gzip_broader_compat_tests`, which feeds headers carrying every optional
field combination and rejects malformed ones.

## Brotli

`zlib_brotli_tests` covers the `Brotli` decoder with streams written bit by
bit in the test: an empty stream, skipped metadata, uncompressed
meta-blocks, a complex prefix code built from chained zero runs and repeated
lengths, a copy that overlaps its own output, static dictionary words under
identity, uppercase, omit-first, omit-last and affix transforms, the
dictionary's length and CRC-32, and the truncation, large-window,
out-of-range transform and output-limit failures.

## Container format readers

`zlib_ar_tests` covers `List_Ar_File_Entries` / `Extract_Ar_File_Entry`: it
assembles a Unix "ar" archive on disk and checks the member catalogue (names,
uncompressed sizes, `Compression` 0), the preserved `ar.size` / `ar.mode` /
`ar.uid` / `ar.header_offset` metadata tokens, streamed payload round-trips
(including odd-length members that need even-byte padding), the
`Invalid_Header` fail-closed for an absent member, and rejection of a
non-`!<arch>` signature.

`zlib_cpio_tests` covers `List_Cpio_File_Entries` /
`Extract_Cpio_File_Entry`: it assembles a "new ASCII" (newc) cpio archive on
disk with a directory and a regular file terminated by the `TRAILER!!!`
sentinel, and checks the catalogue (names, the `Is_Directory` flag, sizes),
the preserved `cpio.mode` / `cpio.uid` / `cpio.header_offset` metadata,
streamed regular-file round-trips, the `Unsupported_Method` for a directory
(no payload), the `Invalid_Header` for an absent member, and rejection of a
non-`070701` signature.

`zlib_iso_tests` covers `List_Iso_File_Entries` / `Extract_Iso_File_Entry`:
it assembles a minimal ISO 9660 image (system area, a `CD001` primary volume
descriptor, a root directory with `.`/`..`/a file record, and the file
payload) and checks the catalogue (the `;version` suffix stripped, `.`/`..`
skipped, the `iso9660` metadata tag), streamed payload round-trips, the
`Invalid_Header` for an absent member, and rejection of a non-`CD001`
descriptor.

`zlib_rar_tests` covers `List_Rar_File_Entries` / `Extract_Rar_File_Entry`:
it assembles a single-file RAR 4.x archive (marker, a stored file header with
a real CryptoLib CRC-32, its data, and an End_Of_Archive block) and checks the
catalogue (name, `Compression` 0, size, CRC, the `rar.method=0x30` metadata),
a streamed payload that verifies its CRC, `Invalid_Checksum` on a corrupted
CRC, `Unsupported_Method` for a version 20 compressed member,
`Invalid_Header` for an absent member, and rejection of an unknown marker. RAR5 tests also
verify stored and Huffman-coded extraction, encrypted data, password
failure before delivery and header CRC failure.

`zlib_long_path_tests` covers archive files more than 300 characters deep,
past the 260-character limit GNAT's Windows runtime enforces before Windows is
asked. It builds a work tree from short directories renamed to 150-character
names, then round-trips a ZIP (`ZIP_Files`, `Extract_Archive_File_To_Directory`)
and a 7z (`Seven_Zip_Deflate_Files`, `List_Archive_File_Entries`,
`Extract_Archive_File_To_Directory`) there, on every host. It also pins the
pure `\\?\` long-form rules the Windows file layer applies.

`zlib_cab_tests` covers `List_CAB_Entries` / `Extract_CAB`: the Microsoft
Cabinet header and file records, multi-block Store and mixed Store/MSZIP
folders, MSZIP, Quantum and LZX decoding and rejection of invalid LZX
blocks and overlapping tables.

`zlib_zip_aes_tests` covers WinZip-AES reading (method 99): parsing the 0x9901
extra field, PBKDF2-HMAC-SHA1 key derivation, the two-byte password verifier,
the 10-byte truncated HMAC-SHA1 authentication tag, and AES-CTR decryption for
the AES-128/192/256 strengths, including `Invalid_Password` and
`Password_Required` status handling.

## Streaming file APIs

Bounded-memory file helpers are available for consumers that must process files without buffering the complete input or output in memory:

```ada
Inflate_File_Streaming
Deflate_File_Streaming
GZip_File_Streaming
Deflate_Raw_File_Streaming
```

The one-shot convenience file APIs remain available. The `*_File_Streaming` APIs open input and output files, process fixed-size internal chunks, preserve binary data including NUL and high-byte values, and close files on both success and failure. They support the same wrapper separation used elsewhere: zlib, gzip, and raw Deflate are selected explicitly where applicable.

Dictionary-aware zlib file streaming is covered by tests for `Inflate_File_With_Dictionary_Streaming` and `Deflate_File_With_Dictionary_Streaming`, including wrong-dictionary failure behavior. These helpers are zlib-header-only because gzip and raw Deflate do not use the zlib FDICT wrapper mechanism.

## Benchmark tools

Ada-only benchmark/profiling tools live under `tools/`:

- `zlib_bench_inflate.adb`
- `zlib_bench_deflate.adb`
- `zlib_bench_gzip.adb`
- `zlib_bench_raw.adb`
- `zlib_bench_matrix.adb`

They are optional command-line tools, not AUnit correctness tests. The release
checklist builds them through `tools/tools.gpr`, but `tools/bin/check_all`
does not make timing assertions. Compression benchmarks verify roundtrips by
default unless `--no-verify` is supplied.

Compression benchmarks support file input, deterministic synthetic input,
wrapper selection, exact mode or broad level selection, input/output chunk sizes,
and repeat counts. Supplying both `--mode` and `--level` is a usage error.
Inflate benchmarks require `--input FILE`, support explicit wrapper selection,
input/output chunk sizes, repeat counts, and optional `--expect-size` validation.

## Optional stock-7z interop check

`tools/bin/seven_zip_interop_check` is an optional interoperability lane. When
`7z` is on `PATH`, it creates a deterministic payload corpus, verifies native
Copy, Deflate, Deflate64, BZip2, LZMA, LZMA2, PPMd, BCJ+LZMA and Delta+LZMA
archives with stock `7z`. It verifies matching
stock-created archives with the native extractor, and also covers file-list
archives with directory entries, BCJ2, solid LZMA/LZMA2/PPMd archives,
AES-encrypted payloads, encrypted headers, and multi-volume archives both
directions. The encrypted cases also verify listing and wrong-password
rejection. It fails on any byte mismatch. When `7z` is missing, it prints a
skip message and exits successfully. RISC-V is not a supported platform:
RISCV+LZMA archives are checked only with `ZLIB_CHECK_RISCV=1` and a `7z`
that knows the method. The final line reports executed check count and skip count so optional coverage is visible in logs. It is built by
`tools/tools.gpr` but is not part of the mandatory pure-Ada release checklist.

## Deterministic fuzz smoke tests

The release includes `zlib_fuzz_smoke_tests` as bounded, deterministic
smoke/integration tests. They verify that deterministic fuzz helpers reproduce
identical summaries for identical target/seed/iteration inputs, that corrupted
streams fail predictably, and that small roundtrip, wrapper, metadata, dictionary,
compression-level, mutation, flush, tiny-buffer, and lifecycle fuzz passes do
not raise unexpected exceptions. They also verify the target-aware acceptance
policy used by the CLI fuzz drivers so semantic failures in roundtrip-style
targets fail CI. The suite also replays the small ASCII-hex fixtures under
`tests/fuzz_corpus/` through the public wrapper APIs.

Heavy fuzzing remains manual and tool-driven. `tools/bin/check_all` only runs
short deterministic smoke passes after the ordinary build, test, example, and
Ada smoke-test checklist has already passed. Use `(cd tools && alr build)`
to build the `tools/fuzz/` drivers for manual hardening passes, including
`fuzz_compress_levels`, `fuzz_mutation`, `fuzz_flush`, `fuzz_lifecycle`, and
`fuzz_tiny_buffers`.

## Documentation completeness checks

Documentation is part of the release surface. `check_zlib` verifies the required docs/API support-level contract, and a completeness pass should verify:

- every Markdown link points to an existing file or heading;
- `README.md` lists every document in `docs/` that is part of the maintained user-facing set;
- `examples/README.md` lists every example built by `examples/examples.gpr`;
- `tools/README.md` and `docs/FUZZING.md` list every executable built by `tools/tools.gpr`;
- fuzz driver names are consistent across `tools/tools.gpr`, `tools/bin/check_all`, `tools/README.md`,
  and `docs/FUZZING.md`;
- public API changes in `src/zlib.ads` are reflected in `docs/API.md` and the topic-specific document;
- public functions and procedures in `src/zlib.ads` have GNATdoc `@param` tags for every formal parameter
  and `@return` tags for function results;
- new test suites or release gates are reflected in this file and, when relevant, in `docs/MAINTENANCE.md`.

`tools/bin/check_all` enforces root public-spec GNATdoc tag completeness. GNATdoc covers declaration-level
reference text; the Markdown files explain release policy, wrapper behavior, workflows, and maintenance rules.


## AI discoverability checks

A release/completeness pass should verify that:

- `README.md` lists all maintained documents under `docs/`;
- `llms.txt` names the current public API families and validation commands;
- `AGENTS.md` matches the current repository maintenance rules;
- `docs/AI_GUIDE.md` and `docs/API_CHEATSHEET.md` do not recommend child
  packages for consumer use;
- examples referenced by AI-facing docs exist and are listed in
  `examples/examples.gpr`;
- wrapper rules in AI-facing docs match `src/zlib.ads` and wrapper-specific
  documentation.

## Optional Zstandard interoperability check

After building the tools, run `./tools/bin/zstd_interop` from the
repository root with the reference `zstd` CLI installed. The driver prints
a fresh temporary directory and retains its files on failure. The library
and normal test suite run independently of this optional executable.

The driver compares restored bytes in both directions. It covers negative
and high levels, checksums disabled by the reference writer, raw and trained
dictionaries, independent frames, single-frame parallel compression,
fixed-memory encoding, exact block boundaries and mixed concatenated frames.
It checks both orders of a narrow alphabet and random bytes within an
odd-sized block at maximum acceleration. It also switches between custom
and predefined sequence tables inside one frame. A stock level-19 log
with an 8 MiB window exercises queued copies. The driver compares both
decoders on late mutations and checks that rejected inputs leave no file.
It also encodes the log at levels 10 and 12 with a 4 MiB window and uses
the reference decoder to check the resulting distant matches.
A stock frame larger than the circular history exercises matches
around the 16-, 32- and 64-byte copy boundaries in both file decoders.
The driver also permutes 1,024 records after a block with identical
32-byte prefixes and different suffixes. AUnit limits the size added
by the permuted block at levels 10–12 and verifies its decoded bytes. A separate eight-worker
test checks output order across six frames of different sizes. A repeated prefix
with a period of 1,000,003 bytes exercises history wraparound at five
window sizes. AUnit checks that an exception in the read callback reaches
the caller even when another frame is already running on a worker.
Both serial and parallel file decoding also reproduce all 256 byte values
across two full blocks and a three-byte tail. The stock CLI decodes files
encoded from inputs one byte below, exactly at and one byte above 32 KiB.
AUnit separately tests cached seek tables, checksums, resource limits,
scalar and vector equivalence, magicless frames and long-distance matches.
It also exercises transitions from random input to shifted copies,
run-length blocks, exact periods and interrupted periods. The
[streaming benchmark](BENCHMARKS.md#zstandard) verifies each round trip
across callbacks, prepared workspaces and filters.

The driver independently checks seek tables. It builds
a checksum-free table over stock frames, requests a decoded range crossing
frame boundaries and checks parallel decoding. In the reverse direction it
parses native entries, checks their sizes and hash words and decodes each
frame separately with the stock CLI. Both decoders must reject malformed
headers, a block larger than its window, a short payload, unused sequence bytes and a bad checksum.

The Linux and Apple silicon CI jobs run the interoperability check. The
extended workflow runs the longer [fuzz campaign](FUZZING.md) weekly.
The scheduled Zstandard workflow also measures release binaries against
stock Zstandard on Ada source, the Bash executable and an American English
word list. It runs the suite with the portable codec paths and compiles
the portable Zstandard bodies to 32-bit x86 object files with GNAT 15.
This compile check needs no 32-bit runtime. The optional native job
below covers linking and execution. The Apple
silicon job and optional big-endian and 32-bit jobs compare release
throughput at levels 6, 10, 11 and 12. Each decoder reads both encoders’
frames and checks all output bytes.
On Linux x86-64, use `ZLIB_ZSTD_PORTABLE=true` to compile those paths
without the x86-specific implementations. This also selects the portable XZ
match comparison and CRC paths. The build still uses the host ABI.

```sh
(cd tests && ZLIB_ZSTD_PORTABLE=true alr exec -- gprbuild -P tests.gpr --subdirs=portable && ./bin/portable/tests)
```

To exercise a big-endian target, provision an isolated runner labeled
`zstd-big-endian-gnat15` with Alire, GNAT 15, GPRbuild, Perl and the stock
CLI. Dispatch the extended workflow from the default branch and enable
`big_endian`. The job checks host byte order before building and running
the test suite and interoperability checks. The `word_32` input similarly
targets a `zstd-32bit-gnat15` runner and checks its native pointer width.
Both jobs and the Apple silicon job use `file` to verify the architecture
or byte order of the release executable before benchmarking it.

## Required Linux interoperability checks

After building tools, run `./tools/bin/codec_interop --required`. This checks
for the CI reference binaries, verifies codec output including .lzma and
runs the bidirectional 7z corpus. The separate [TAR job](../tar_streams/README.md)
builds the optional adapter against Tarlib and Hostkit and runs all four wrappers.
Failures from native tools, reference commands or byte comparisons fail the job.

## Optional codec interoperability

After building the tools, run `./tools/bin/codec_interop` from the root.
The driver uses GNU coreutils, gzip, xz, bzip2 and 7z. It reports skipped checks for missing
bsdtar, lz4 or brotli executables. Supply a file as an argument to change
the input. The driver checks the zlib header, DICTID and trailer independently
using awk. A stored prefix supplies dictionary history to gzip for an independent
check of the raw Deflate blocks. A two-worker XZ test checks the number of blocks and streams with
`xz --robot --list`. Both a native two-block image and a stock SHA-256
image with 32 KiB blocks pass through array and file range reads and a
three-worker callback decoder. The native writer uses two workers, level 7,
a 1 MiB dictionary and 96 KiB blocks. Stock XZ also decodes a repeated
64 KiB input segment to exercise history across LZMA2 chunks.
The AUnit XZ cases cover all nine levels, workspace growth, repeated file
index reads, cross-stream ranges, cancellation, memory budgets, exact
limits, corrupt blocks and damaged indexes. They also cover single-index
push sessions, raw chunks, filtered arenas, verification, progress cancellation
and file recovery across multiple reads. The tests exercise fragmented
input with three-byte output slices, zero-capacity backpressure, cached
overlaps, block diagnostics, raw resets, index spilling and repair.
Additional cases exercise fragmented worker batches, explicit padding,
raw steps, short remote reads, borrowed tables, LRU prefetch, sidecar
validation, multiple block errors and strict staged repair.
The external driver checks an extreme profile with a 96 KiB dictionary. See [XZ errors](ERRORS.md#xz-decoding-and-indexed-reads).
The program checks XZ filters in both directions with zero and nonzero branch offsets, decodes
LZMA-alone with a 4 KiB dictionary and compares extracted bytes for each
supported ZIP method. Stock 7-Zip supplies Stored, Deflate, Deflate64, BZip2,
LZMA with an end marker and PPMd8. When available, the zstd CLI supplies
independent frames for methods 93 and 20. The `--zip-count` check verifies
automatic ZIP64 selection at 65,534, 65,535 and 65,536 entries. 7-Zip
also tests the resulting 65,536-entry archive. The driver tests two BZip2
blocks in one stream and compares two files from a stock solid 7z folder
for Copy, LZMA, LZMA2, PPMd, BZip2, Deflate and Deflate64, both with and without AES.
Additional solid LZMA2 cases apply x86 BCJ and Delta. Four-input BCJ2
cases cover raw, compressed and AES-encrypted streams. The ZIP checks
include AE-2 output, two parallel workers and forced ZIP64. Stock 7-Zip reads each native parallel and
solid output. The callback tests use
one-byte reads, exact and insufficient quotas, early stop, cancellation,
truncation and worker failures with a pre-existing destination. A gate
forces the second worker to signal completion before the first can exit.
The ZIP checks also extract 7-Zip archives protected by ZipCrypto or
AES-256 for each of Store, Deflate, Deflate64, BZip2, LZMA and PPMd.

AUnit verifies image and file listing for five encoded 7z header codecs,
both header CRC failures, two BCJ2 merges with seven packed streams and
a disconnected cycle. ZIP cases include shifted classic and ZIP64 offsets,
a 65,542-byte ZIP64 extension, and cleanup when end records exceed a disk.

AUnit covers reversed ZIP catalogues split into 256-byte parts, oversized
header cleanup, sparse 7z checksums, external folder and name streams,
a Copy stage following BCJ2 and explicit unverified RAR delivery. The RAR
test verifies that opting in still enforces a stored CRC.

After building tools, run `./tools/bin/archive_attributes` on Linux,
macOS or FreeBSD with Info-ZIP installed. Linux also needs `7z`, `acl` and
`attr` and a filesystem supporting ACLs and user attributes. The driver
checks link order, link timestamps, parent replacement during extraction
and Linux hard links, read-only files, ACLs and binary xattrs.
The native 7z writer creates a three-link chain for both file and in-memory
extraction. The driver repeats the test with `7zz` when available, falling
back to `7z` outside macOS. Some macOS p7zip builds follow the links despite
`-snl`, which leaves regular files in the test archive.

Build with `alr exec -- gprbuild -P tools/drivers/drivers.gpr windows_attributes.adb`.
Run `./tools/bin/windows_attributes.exe` from PowerShell on Windows with link
creation enabled. It tests native links and rejects junction traversal.

The interop driver uses 7-Zip and Info-ZIP to check executable permissions,
timestamps and relative symlinks, including dangling links, escaping targets
and existing links in output paths. It checks byte-segmented ZIP, native split ZIP output,
a nine-coder 7z chain and a 4,100-entry multipart 7z. The 65,536-entry ZIP
listing exercises repeated catalogue window refills. With `zip` and `zipnote`,
the driver extracts a ZIP with over 4 MB of central records under a 3 MB
memory budget. Info-ZIP rejoins the 100-disk version for a byte comparison.
7-Zip 23.01 rejected this layout from both Info-ZIP and Zlib in local testing.
With HWZip on PATH,
the driver checks Shrink, Reduce and Implode in both directions, including
all four native Reduce factors. Set `LARGE_RAR=1` with UnRAR 7 or newer
to check a 5 GiB dictionary and a match more than 4 GiB back. Allow about
8 GiB of RAM for dictionary growth. The decoded output is checked in chunks.
Info-ZIP `zip` adds disk-relative ZIP checks. With `rar` on PATH it creates
an encrypted, compressed multipart set. Set `LARGE_ARCHIVES=1` for a 7z file
with a second member beyond 2 GiB. Allow at least 2.1 GiB of free space.
Set `LEGACY_ZIP_FIXTURES_DIR` to a directory containing `SHRUNK.ZIP`,
`imploding-4Kdict-2trees.zip`, `imploding-8Kdict-3trees.zip` and
`lorem-ipsum-implode.zip` from the
[Commons Compress fixtures](https://github.com/apache/commons-compress/tree/master/src/test/resources).
The driver compares both ZIP extraction paths with Info-ZIP `unzip`.

Set `VOLUME_FIXTURES_DIR` to a directory with the five
[libmspack multi_basic_pt cabinets](https://github.com/kyz/libmspack/tree/master/libmspack/test/test_files/cabd)
and decoded [libarchive RAR samples](https://github.com/libarchive/libarchive/tree/master/libarchive/test).
Include all parts of `test_rar_multivolume_single_file`,
`test_rar_multivolume_multiple_files`, `test_read_format_rar5_multiarchive`
and `test_read_format_rar5_multiarchive_solid`, plus
`test_read_format_rar5_hardlink.rar` and `test_read_format_rar5_symlink.rar`.
The driver compares the files with UnRAR and checks the cabinet contents.

Set `RAR_FIXTURES_DIR` to a directory of decoded
[libarchive test archives](https://github.com/libarchive/libarchive/tree/master/libarchive/test)
and install UnRAR to compare the RAR filter and encrypted samples. The driver
uses `test_read_format_rar_filter.rar` and the RAR4 and RAR5 variants of
`encrypted`, `encrypted_filenames`, `solid_encrypted` and
`solid_encrypted_filenames`. It also checks that a wrong password delivers
no bytes.

The standalone codec test stalls the consumer, cancels after a batch and
injects Storage_Error during delivery.

Run `./tools/bin/fuzz_xz 1000 76` to compare serial and indexed decoding,
including concatenated streams, mutations, exact ranges and truncation.
The aggregate checker runs 64 iterations. The reference driver checks
native levels 1, 3, 7, 8 and 9 with the stock XZ decoder. It also checks
a tuned binary-tree stream with a 32 MiB dictionary and exchanges raw LZMA2
with XZ Utils in both directions. XZ regressions cover trusted local and remote reloads,
shared reads during prefetch, ordered failure stages, reset recovery, stream layout,
raw presets, checkpoint relocation and filtered early output with SHA-256.
The XZ streaming test checks measured tuning, parallel chunks inside a
single block, filtered worker streams, preset arenas, verified replay,
saved ranges, disk indexes, prefetch cancellation, same-size source changes,
header reconstruction, filtered resynchronization and detection offsets.
Additional cases cover exhaustive filter trials, online retuning, independent
raw workers, stream-boundary restart, source fingerprints, direct remote
sidecars, missing stream metadata, Delta reconstruction and JSON records.
The XZ tests exercise a 1 GiB dictionary property on a small block,
adaptive worker growth, parallel preset history, raw prepared workers,
mid-block restart in both directions and corrupt checkpoint rejection.
They also cover concurrent short-read remote requests across incremental
anchors, lazy page CRC failures, lost compressed controls, damaged header
sizes, truncated compressed and stored chunks and decoder byte totals.
The suite also covers one-byte fragments, flush and finish, caller buffers,
block inspection and recovery after corrupting a block check.

The GNAT 15.2 development and release builds on Linux x86-64 each wrote
and read the other build's checkpoint directory. With 235,002 bytes cycling
through values 0–250, XZ Utils 5.4.5, SHA-256, Delta distance four, a 64 KiB
dictionary and 72,000-byte spacing, both files were byte-identical.
The sparse directory occupied 1,617,148 bytes, compared with 17,828,372
for the previous fixed-width directory. Sizes depend on the input.

A separate scale check used one million zero bytes compressed by
`xz -0 --block-size=1`. The release build created a disk index, saved a
40,000,096-byte version 4 sidecar and reopened it under a 2,000,000-byte
index budget. The last four decoded bytes matched before and after reopening.

Run `XZ_MATRIX=1 ./tools/bin/codec_interop` to test every ordered sequence
of zero to three prefilters, including repetitions, followed by LZMA2.
The driver tests each order with all four checks in both directions. It uses
default filter properties for this sweep. The sweep covers 585 orders.

See also [TAR integration](../tar_streams/README.md).

## Release source archive

Build the standalone audit and release tools from the repository root with
`alr exec -- gprbuild -P tools/drivers/drivers.gpr`.

Start in a clean source checkout on Linux with GNU tar, GNU coreutils, gzip
and the GNAT 15 Alire toolchain. The verification step uses the sibling
`../cryptolib` checkout. It needs AUnit from the configured Alire index.

```sh
./tools/bin/release_driver package
(cd obj/packages && sha256sum -c SHA256SUMS)
./tools/bin/release_driver verify
```

Both drivers take an optional output directory. The default `obj/packages`
is separate from earlier validation snapshots. The builder reads the stable
version from `alire.release.toml`, installs it as the pin-free root `alire.toml`
and writes `zlib-<version>.tar.gz` and `SHA256SUMS`. It includes sources,
examples, tests, fixtures, tools, adapters and guides from the working tree.
The archive uses `tests/alire.release.toml` as its test manifest. Its only
path pin points to the packaged library. The release test actions run Alire
update, build and the test executable directly from the tests directory.
Use a clean checkout because matching untracked source files are included.
The builder normalizes entry order, timestamps, modes and ownership and
omits the original name and timestamp from the gzip header.

The verifier rebuilds in a temporary directory, compares both files byte for
byte, checks SHA-256, extracts the archive and checks for local build state.
It runs the packaged tests and a fresh consumer with temporary local pins.
The root release manifest stays unchanged. After publication, also run the
index-only consumer check below.

The [release workflow][yml] accepts manual runs and tags matching `v*`.
A tag must match the manifest version exactly, for example `v0.1.0`.
After verification the workflow uploads the archive and
checksum together as a GitHub Actions artifact named `zlib-source-<commit>`.
Creating a GitHub release and submitting to Alire remain manual steps.

## Release consumer and regression checks

Run `./tools/bin/release_driver consumer candidate` from the root to build
a fresh example with the release manifest and the local CryptoLib checkout.
Run the same driver with `dependency` to resolve CryptoLib via Alire before
publication, then `index` to fetch both releases by version after publication.
An incomplete dependency solution fails the check.

In an extracted release, run `alr test` from the package root. The release
action runs the full stack-checked AUnit suite in a temporary directory.
It pins only the package under test and resolves AUnit and CryptoLib from
the configured index. Development builds retain the local CryptoLib pin.

Linux CI builds HWZip 2.4 from the checksum-pinned upstream source with
`./tools/bin/release_driver hwzip "$destination"`. Put that directory on PATH
for `./tools/bin/codec_interop --required`. The legacy ZIP check verifies
the method number before decoding each reference archive.

In a separate Linux GNAT 15 checkout, `./tools/bin/audit_driver resources`
checks all 82 stack cases, the 4 KiB heap sweep and all 52 worker cases.
The failure probe also checks staged file cleanup for ZIP and 7z writers
after each injected allocation failure.
It also tests meter capacity recovery and early ZIP and 7z allocation failures.
Worker ceilings are 128 KiB caller stack, 1 MiB caller secondary stack,
64 KiB child stack, 256 KiB child secondary stack (192 KiB for XZ) and 64 MiB tracked heap.
The checker rejects missing scenarios, changed statuses and retained allocations.
These thresholds apply only to the measured fixtures.

[yml]: https://github.com/bracke/zlib/blob/af6365e343f87bf10601ba719c89fd11c171e6e5/.github/workflows/release.yml
