# Agent instructions

Development version 0.1.0-dev. RISC-V development and validation are out of
scope for this release. See the [roadmap](docs/ROADMAP.md).

This pure Ada crate implements zlib, gzip, raw Deflate and Zstandard
compression and decompression. It also provides LZ4, Brotli, XZ and BZip2
encoders and decoders, LZMA-alone encoding and bounded decoding, ZIP and 7z
reading and writing, and other archive readers.

## Public contract

- Consumers access this crate through `with Zlib;`. `src/zlib.ads` defines
  the public API. Child packages under `src/zlib-*.ads` are internal.
  `Zlib.Fuzzing` is for repository tests and fuzz tools.
- Preserve deterministic status codes for one-shot APIs and exception-based
  lifecycle and data errors for streaming APIs. Preserve `Insufficient_Memory`
  through codec and archive layers. See [error handling](docs/ERRORS.md).
- `Inflate` and `Inflate_Auto` detect zlib, gzip or raw Deflate. So do
  `Inflate_With_Header`, `Inflate_Limited` and streaming `Inflate_Init` with
  `Header => Default`. Concrete headers are strict. Gzip decoding accepts
  concatenated members by default. Keep other formats explicit.
- For streaming compression, `Default` selects `Zlib_Header`. Use `GZip` or
  `Raw_Deflate` for the other formats. One-shot `Deflate_Raw` and its file
  helpers emit raw blocks without a wrapper or trailer.
- Preserve both LZMA-alone formats. `LZMA_Alone_Compress` writes a known size
  without an end marker. `LZMA_Alone_Compress_Stream` writes an unknown size
  with an end marker. Decoders must accept both and enforce the caller's limits.
- Preserve Zstandard behavior across arrays, callbacks, resumable filters,
  prepared workspaces, caller-owned arenas, workers and seekable frames.
  Check the relevant limits, cancellation and ownership rules in
  [the Zstandard API](docs/API.md#zstandard-streaming).
- Keep XZ history across LZMA2 chunks within each independent block. Preserve
  ordered callbacks and the combined memory limits for parallel decoding.
  Indexed reads verify stream metadata and selected blocks. Default loading of
  v3–v5 sidecars and saved checkpoint range reads fingerprint the full source.
  Version 5 also checks each accessed page of block records on demand.
  Keep trusted loading restricted to immutable sources. Version 2 checkpoints contain private
  decoder state. Preserve their wire format across builds. Version 3 checkpoint
  directories store sparse snapshots and source fingerprints. Keep unchecked
  fragment recovery separate from verified decoding.
- Keep worker batches bounded and publish results in input order. Preserve
  `Process_Stream` transfer counts separately from workspace reservations.
  See [resource inventory](docs/CODEC_RESOURCES.md) for staging and limits.
- ZIP method 98 writes PPMd8 with restart and reads restart or cut-off. Keep it
  separate from the PPMd7 coder used in 7z folders. Use method 93 for Zstandard
  by default and preserve explicit legacy method 20 support.
- Keep ZIP support focused on listing, extraction and the `ZIP`, `ZIP_File`
  and `ZIP_Files` writers. Do not expand it into a general archive manager.
- ZIP and 7z directory extraction require a nonempty destination. Validate
  every member path before creating output. File-list writers and directory
  extractors must reject duplicate destinations after `Entry_Path_Name`
  conversion and files used as parents, regardless of entry order. Preserve
  ASCII case folding on Windows. Reject trailing directory separators on
  regular 7z files, including empty files.
- Preserve staged output and cancellation cleanup. Streamed ZIP Deflate must
  end at the declared compressed size and pass decoded-size and CRC checks
  before commit.

## Build and validation

Build the standalone audit and release tools from the repository root with
`alr exec -- gprbuild -P tools/drivers/drivers.gpr`.

Use Alire GNAT 15. All manifests require `gnat_native = "^15"`.
Run GNAT tools through `alr exec --` in the relevant crate. Plain system
`gnat*`, `gnatprove` and `gprbuild` may select an older compiler.
The development manifests use sibling checkouts of `../cryptolib` and
`../project_tools`. Run `alr build` in each crate to generate its configuration.

Keep local Alire state and generated crate configurations out of version control.
If local Alire settings disable automatic dependency updates, run `alr update`
in each fresh crate before building.

The optional `tar_streams` crate also uses sibling `../tarlib` and `../hostkit`.
See [TAR checks](tar_streams/README.md) when changing its adapters.

### Routine development

Run commands from the repository root. Check that GNATLS reports 15.x.
Keep stack checks enabled in the test crate.

```sh
set -e
alr build
alr exec -- gnatls --version
(cd tests && alr build && ./bin/tests)
```

### Release validation

On a fresh checkout, run `alr build` in the root, `tests` and `examples` to
generate their configurations. Build the tools before invoking the checker.

```sh
set -e
(cd tools && alr build)
./tools/bin/check_all
(cd tests && alr build --release && ./bin/tests)
./tools/bin/release_driver consumer candidate
```

`check_all` already runs GNATprove, development tests, example builds,
smoke tests, fuzz checks and `check_zlib`. **Skip standalone `check_zlib`
when running `check_all`.** The release-profile tests are a separate check.
The candidate consumer uses the sibling CryptoLib checkout. To verify an
index containing both releases without pins, run
`./tools/bin/release_driver consumer index`.

For Linux release checks, install the reference tools and put HWZip on
`PATH` as described in [CI](.github/workflows/ci.yml). With the tools built,
run `./tools/bin/archive_attributes` and
`./tools/bin/codec_interop --required`. Run `./tools/bin/audit_driver resources` in a
separate Linux checkout to isolate the release probes from development builds.
If a tool is unavailable, report the skipped checks and perform the available
static checks. See [testing](docs/TESTING.md).

Build the source distribution from a clean tree with `./tools/bin/release_driver package`.
Run `./tools/bin/release_driver verify` to verify reproducibility and test the
extracted archive. Update the source file selection when adding a new layout.
See [release packaging](docs/TESTING.md#release-source-archive).

### Zstandard validation

After building the tools, run the relevant compatibility and fuzz checks
from the repository root. The interoperability check uses the stock `zstd`
CLI. Retain failing seeds and add regression cases for fixes.

```sh
./tools/bin/zstd_interop
./tools/bin/soak_zstd 1000
```

For performance comparisons, build the tools and dependencies in release
mode. The tools manifest defaults dependencies to development builds.

```sh
(cd tools && alr build --profiles='*=release' -- zstd_file.adb zlib_bench_zstd.adb)
./tools/bin/benchmark_driver zstd
```

Use [benchmarks](docs/BENCHMARKS.md) for streaming and decode comparisons.
Record the corpus, levels, mode, run count and build profile. Report faster
cases out of the same total for comparable runs. Keep compression and
decompression results separate and flag noisy measurements on busy hosts.

## Memory and resource ownership

- Keep payload-sized buffers off the task stack. Prefer existing controlled
  holders such as `Zlib.Heap_Bytes` and `Zlib.Heap_Objects`. Borrow slices when
  their source outlives the view. Review temporary copies after inlining.
- Cover partial initialization, exceptions and cancellation in cleanup paths.
  Respect each filter's explicit close contract. Preserve allocation-free
  arena operations and workspace reuse.
- For archive writer allocation changes, extend the failure sweep in
  `tools/heap_audit/check_failures.adb`. Inject failures at each measured
  allocation and check for `Insufficient_Memory`, zero tracked live bytes,
  unchanged destination contents and no leftover `.zlib-partial-*` files.
- Check decoded limits before retaining excess bytes. Preserve validation at
  the exact limit, including trailers, frame boundaries and checksums.
- For changes to allocation or stack usage, follow the release build and
  reproduction commands in [stack usage](docs/STACK_USAGE.md),
  [dynamic frames](docs/DYNAMIC_FRAMES.md) and [heap usage](docs/HEAP_USAGE.md).
  The probes build separately from the normal tools. Check stack watermarks,
  compiler allocation sites, peak live bytes and cleanup after injected
  failures. Distinguish task stack, GNAT secondary stack and heap measurements.

## Coding rules

- Use Ada 2022 and keep lines at or below 120 characters.
- Do not use Ada reserved words as identifiers, regardless of case.
- Do not add `goto`.
- Do not introduce dependencies on system compression libraries,
  Python-generated fixtures, Git, `version` or `HttpClient`. External reference
  tools may be used for interoperability checks and benchmarks.

## Documentation and examples

For public behavior changes, update the GNATdoc comments in `src/zlib.ads`,
`docs/API.md`, `docs/API_CHEATSHEET.md`, relevant format and streaming guides,
`README.md` lists, `examples/README.md` and affected examples. Update
`docs/QUICKSTART.md` for first-use changes and `llms.txt` when high-level
entry points or validation commands change.

Examples must use only the public root package for crate APIs, check
`Status_Code` results and exit with a nonzero status on failure. Register
each example in `examples/alire.toml`, `examples/examples.gpr`,
`examples/README.md` and `README.md`.

## Ada automation

Use Ada 2022 for automation, including builds, tests, fixture generators,
benchmarks, release checks and CI helpers. Do not create, generate, restore
or run scripts. This includes temporary wrappers and inline interpreter
commands. Use the existing compiled tools and pass arguments directly.
If a tool is missing, implement it in Ada and document how to build and
test it. Keep test inputs as data and use compiled helpers for executable
fixtures.

Run `alr test` from the repository root. Keep the build and test commands
as separate Alire actions in `alire.toml`.
