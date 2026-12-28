# Agent instructions

Development version 0.1.0-dev.

This pure Ada crate implements zlib, gzip, raw Deflate and Zstandard
compression and decompression. It also provides bounded LZ4, Brotli and
LZMA-alone decoding, ZIP and 7z reading and writing, and other archive readers.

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
- Preserve Zstandard behavior across arrays, callbacks, resumable filters,
  prepared workspaces, caller-owned arenas, workers and seekable frames.
  Check the relevant limits, cancellation and ownership rules in
  [the Zstandard API](docs/API.md#zstandard-streaming).
- Keep ZIP support focused on listing, extraction and the `ZIP`, `ZIP_File`
  and `ZIP_Files` writers. Do not expand it into a general archive manager.
  ZIP and 7z directory extraction require a nonempty destination and validate
  all member paths before writing. Preserve staged output and cancellation
  cleanup. Streamed ZIP Deflate must end at the declared compressed size
  and pass decoded-size and CRC checks before commit.

## Build and validation

Use Alire GNAT 15. All five manifests require `gnat_native = "^15"`.
Run GNAT tools through `alr exec --` in the relevant crate. Plain system
`gnat*`, `gnatprove` and `gprbuild` may select an older compiler.
The development manifests use sibling checkouts of `../cryptolib` and
`../project_tools`. Run `alr build` in each crate to generate its configuration.

Run the full validation sequence from the repository root. Subshells keep
each crate's working directory local to its build.

```sh
set -e
alr build
alr exec -- gnatls --version
alr exec -- gprbuild -P zlib.gpr
(cd tests && alr build && ./bin/tests)
(cd examples && alr build)
(cd tools && alr build)
./tools/bin/smoke_test
(cd check_zlib && alr build && ./bin/check_zlib)
./tools/bin/check_all
```

Check that GNATLS reports 15.x. The aggregate checker also uses GNATprove.
For release validation, run `(cd tests && alr build --release && ./bin/tests)`.
Keep the test crate's stack checks enabled. If a tool is unavailable, state
which checks could not run and perform the available static checks.
See [testing](docs/TESTING.md) and [CI](.github/workflows/ci.yml).

### Zstandard validation

After building the tools, run the relevant compatibility and fuzz checks
from the repository root. The interoperability check uses the stock `zstd`
CLI. Retain failing seeds and add regression cases for fixes.

```sh
sh tools/check_zstd_interop.sh
sh tools/soak_zstd.sh 1000
```

For performance comparisons, build the tools and dependencies in release
mode. The tools manifest defaults dependencies to development builds.

```sh
(cd tools && alr build --profiles='*=release' -- zstd_file.adb zlib_bench_zstd.adb)
perl tools/compare_zstd.pl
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
