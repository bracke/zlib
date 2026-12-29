# Roadmap

The [compression and archive implementation plan](CODEC_PLAN.md) records
the previous nine improvements and their validation results.

## Plan for 0.1.0

The six milestones below cover the 0.1.0 release candidate. RISC-V development and validation
are outside this plan. No release decision depends on RISC-V results.

See the [release validation record](RELEASE_VALIDATION.md),
the [worker measurements](HEAP_USAGE.md#worker-batches), [standalone LZMA API](API.md#standalone-lzma),
[7z reader architecture](SEVEN_ZIP_PLAN.md#shared-reader-architecture) and
[benchmark results](BENCHMARKS.md#cross-codec-matrix).

### 1. Measure parallel worker memory

- [x] Extend the separate [stack](STACK_USAGE.md) and [heap](HEAP_USAGE.md)
  probes to cover raw Deflate, independent LZ4, XZ, BZip2, ZIP and non-solid
  7z. Include Zstandard worker batches with their own limits.
- [x] Compare one worker, two workers and the supported maximum. Exercise a
  partial final batch, a slow first job, a slow consumer and cancellation.
  Check ordered delivery, exact workspace limits and one byte below the limit.
  Keep transfer counts separate from reservations.
- [x] Inject allocation failures during setup, execution and result delivery.
  Verify that workers terminate, staged output is cleaned up, live allocations
  return to baseline and memory failures preserve `Insufficient_Memory`.

**Done when** the release probes reproduce per-task stack watermarks,
GNAT secondary stack use and peak live heap separately. Update both CSVs,
review [dynamic frames](DYNAMIC_FRAMES.md) and reconcile measurements with
the [resource inventory](CODEC_RESOURCES.md).

### 2. Run external compatibility and compressed TAR checks in CI

- [x] Extend the Linux
  [workflow](https://github.com/bracke/zlib/blob/af6365e343f87bf10601ba719c89fd11c171e6e5/.github/workflows/ci.yml)
  with the reference tools used by the codec scripts, including 7-Zip, XZ Utils,
  LZ4, Brotli and bsdtar. Print versions and fail if a required tool is
  missing. Run the following after building the tools, with out-of-scope
  cases excluded from the CI selection.

  ```sh
  sh tools/check_reference_tools.sh
  ```

- [x] Ensure the optional TAR job checks out the sibling dependencies in
  [the adapter guide](../tar_streams/README.md), including Tarlib and Hostkit.
  Build the adapter separately and use a fresh temporary directory.

  ```sh
  set -e
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  (cd tar_streams && alr build && ./bin/check_tar_streams "$work/sample.tar.")
  ```

**Done when** CI logs show actual reference comparisons, including both 7z
directions, and all four TAR wrappers pass round trips and error tests.
Confirm a failed comparison fails the job. Keep reference tools out of
runtime dependencies.

### 3. Add standalone LZMA encoding

- [x] Start with a known-size one-shot writer in [Zlib](../src/zlib.ads).
  Preserve the existing `LZMA_Alone` decoder. Reuse the internal
  [LZMA encoder](../src/zlib-lzma_encoder.ads) and emit the 13-byte
  standalone header with matching properties, dictionary size and input size.
- [x] Test empty, single-byte, repetitive and incompressible data, nonzero
  array bounds, dictionary boundaries and allocation failures. Verify
  deterministic status codes and bounded workspace. Check ZIP and 7z for
  regressions if the shared encoder changes.
- [x] Add a registered public example and update GNATdoc, the API guides,
  README files, quickstart and `llms.txt`. Document the known-size requirement.
  The follow-up callback encoder writes an explicit
  end marker while ZIP retains its existing framing.

**Done when** both existing Ada decoders and `xz --format=lzma -dc` recover
the original bytes from the writer's output, and Ada still decodes
end-marker streams produced by XZ Utils.

### 4. Simplify native 7z reading

- [x] Add characterization tests for listing and extraction before moving
  code. Cover malformed section order, truncated headers, unsupported methods,
  solid folders, encrypted headers, split volumes and cancellation.
- [x] Move StreamsInfo section ordering and shared folder metadata parsing
  out of `src/zlib.adb`. Reuse the parsed representation in listing and
  extraction. Consolidate codec callback dispatch where descriptors fit.
  Follow the [7z architecture notes](SEVEN_ZIP_PLAN.md#shared-reader-architecture).

**Done when** public signatures, entry metadata, extracted bytes, failure
codes and staged cleanup match the baseline. Rerun the bidirectional 7z
checks and compare resource use on large solid archives.

### 5. Establish cross-codec benchmarks

- [x] Extend the [benchmark matrix](../tools/zlib_bench_matrix.adb) or its
  shared harness for Deflate wrappers, Zstandard, LZ4, Brotli, XZ, BZip2
  and standalone LZMA. Use the same deterministic text, repeated and
  random-like inputs plus a versioned binary sample. Verify every round trip.
- [x] Build tools and dependencies with `(cd tools && alr build --profiles='*=release')`.
  Record host, compiler, corpus sizes, codec settings, chunk sizes, mode,
  worker count and repetitions. Compare serial and parallel paths separately.

**Done when** [benchmarks](BENCHMARKS.md) includes reproducible commands,
compressed sizes, ratios, separate encode and decode throughput, and peak
memory. Report medians and spread over at least three runs. Flag busy-host
noise and count faster cases over the same comparable total. Mark new
features without an earlier baseline explicitly.

### 6. Validate the release candidate

- [x] Reconcile the release manifest, public format list, examples and 7z
  milestone descriptions with shipped behavior. Review untracked sources,
  tests and adapters for inclusion. Exclude local build products.
- [x] Build from a clean source snapshot with GNAT 15 and the documented
  sibling crates. Run the validation sequence below, then the release tests
  with stack checks enabled, Zstandard checks and milestone 2 jobs.

  ```sh
  set -e
  (cd tests && alr build --release && ./bin/tests)
  sh tools/check_zstd_interop.sh
  sh tools/soak_zstd.sh 1000
  ```

**Done when** a fresh consumer builds against the release manifest, the
required checks pass, and the release record lists tool versions, test and
proof results, fuzz seeds, resource measurements and any optional skips.
Retain failing seeds and add regression cases before closing a failure.

`Zlib` is at version `0.1.0-dev`. The intended initial stable surface is the
public root-package API in `src/zlib.ads`, plus the documented examples, tools,
tests, and deterministic fuzzing infrastructure shipped in this repository.

## Intended stable baseline

The stable consumer surface includes:

- root package `Zlib` as the public API boundary;
- one-shot zlib inflate through `Inflate`;
- explicit one-shot zlib, gzip, and raw Deflate inflate through
  `Inflate_With_Header`;
- raw Deflate convenience inflate through `Inflate_Raw`;
- streaming zlib, gzip, and raw Deflate inflate through `Header_Type`;
- stored, fixed-Huffman, and dynamic-Huffman Deflate decode;
- zlib Adler-32 validation and gzip CRC32/ISIZE validation;
- zlib, gzip, and raw Deflate compression through stored, fixed-Huffman,
  dynamic-Huffman, Auto, and level-selected output paths;
- compression levels 0 through 9 as deterministic broad effort policies;
- explicit gzip metadata output through `GZip_Metadata`, including FEXTRA,
  FNAME, FCOMMENT, MTIME, OS, XFL, and FHCRC;
- implicit multi-member gzip input and explicit strict single-member gzip input
  through `GZip_Member_Mode => Single_Member`;
- zlib preset dictionary compression and inflate APIs;
- one-shot and streaming file helpers, including zlib preset-dictionary file helpers;
- internal Adler-32 and CRC32 wrapper/archive validation through CryptoLib.Checksums;
- examples, command-line tools, bounded deterministic fuzz drivers, and
  AI-facing discoverability documents.

Wrapper behavior is explicit for concrete modes, with inflate auto-detection on
the default path. `Inflate`, `Inflate_Auto`, `Inflate_With_Header` with
`Header => Default`, and streaming `Inflate_Init` with `Header => Default`
discriminate zlib, gzip, and raw Deflate. Gzip input accepts concatenated
members unless `GZip_Mode => Single_Member` is requested. `Inflate_Raw` is
raw-only, concrete `Inflate_With_Header` and `Inflate_Init` modes remain
wrapper-strict, and streaming compression `Default` means `Zlib_Header`.
`Deflate` and `Deflate_File` emit zlib-wrapped streams, `GZip*` APIs emit gzip-wrapped
streams, and `Deflate_Raw*` APIs emit raw Deflate bytes only.

## Maintenance policy

Maintenance should be conservative. Public profiles, enum values,
exception names, status names, and wrapper semantics should remain stable unless
a later major version deliberately changes the contract.

Internal implementation changes should prefer behavioral tests over byte-exact
fixture rewrites. Byte identity should only be asserted where the public API or a
fixture explicitly promises it. Follow the [validation commands](TESTING.md#main-commands)
to build the crates and run the aggregate checklist. It includes the smoke test
and the `check_zlib` contract checks.

```sh
set -e
alr build
alr exec -- gnatls --version
(cd tests && alr build)
(cd examples && alr build)
(cd tools && alr build)
./tools/bin/check_all
```

## Primary goal: full 7z encode and decode

The headline goal of the crate is **complete, pure-Ada 7z support**: decode any
standard `.7z` archive that `7z`/p7zip can produce, and produce archives they
can read back, with no external codec libraries (AES uses the sibling
`../cryptolib` Ada crate). This goal is **substantially met** — per-milestone
status lives in `docs/SEVEN_ZIP_PLAN.md`.

Delivered and validated against stock 7-Zip in both directions:

- general PPMd7 (variant H) encoder and decoder, bit-exact, including the
  memory-pressure glue path;
- AES-256 payload encryption, encrypted headers (`mhe=on`) read **and** write,
  and password handling (SHA-256 key derivation) via `../cryptolib`;
- solid compression (one shared compressed stream across entries), including
  encrypted solid archives for LZMA / LZMA2 / PPMd;
- the branch-filter family on decode and encode — x86 masked BCJ, ARM, ARM64,
  ARMT, PPC, SPARC, IA-64, RISC-V JAL, plus Delta;
- a competitive LZMA/LZMA2 encoder with optimal (price-based) parsing;
- multi-volume (split) archives, read and write.

The BCJ2 encoder (`Seven_Zip_BCJ2`) is also done — the last decode-only codec —
producing stored `-m0=BCJ2` archives stock 7z reads.
`Seven_Zip_Filtered` writes public non-encrypted compressed filtered archives
with one branch, Delta, Swap2 or Swap4 pre-filter plus Deflate, Deflate64, BZip2, LZMA, LZMA2, or PPMd
as the terminal codec.
`Seven_Zip_Compress_Graph` executes connected graphs on plain input.
`Seven_Zip_Method_Graph` writes low-level single-entry non-encrypted method
graph containers from caller-supplied packed stream bytes, coders, bind pairs,
packed stream indexes, sizes, and the final unpacked CRC.

Milestone 4 consolidated the native reader’s shared StreamsInfo and folder parsing.

## Other future work

Possible future work must preserve the explicit-wrapper design unless a new
major version intentionally changes it. The current polish pass added optional
interop summary accounting, broader benchmark matrix reporting, replayed
deterministic fuzz corpus fixtures, and additional bounded compression-quality
tuning behind the existing level/mode APIs.

The following require explicit replanning as new public features:

- additional gzip member-policy changes;
- cryptographic hashes as a public general-purpose API (note: SHA-256 and AES
  are still implemented internally as required for 7z encryption — see
  `docs/SEVEN_ZIP_PLAN.md`);
- external runtime dependencies on system zlib, Python fixture generation, or C
  compression libraries (the full 7z goal is met in pure Ada, without them).
