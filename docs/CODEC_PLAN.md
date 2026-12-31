# Compression and archive implementation plan

This plan covers review items 1–9. The numbers below preserve the original
priority list. Delivery order follows dependencies. TAR already exists in
`../tarlib`. Item 7 covers compressed TAR integration. Cross-codec benchmarking
is out of scope. Closed boxes cover the entire task described on that line.

| Delivery | Review items | Start when |
| --- | --- | --- |
| A. Resource limits and streaming contract | 4, foundation for 2 | First |
| B. Deflate dictionaries | 3 | A defines history ownership |
| C. Incremental codecs | 2 | A defines buffer and error semantics |
| D. ZIP writing | 1 | C delivers each corresponding codec |
| E. LZ4 and Brotli encoding | 5, 6 | C delivers each decoder |
| F. Compressed TAR | 7 | A, using existing gzip and Zstandard filters |
| G. XZ coverage | 8 | C delivers LZMA2 and XZ streaming |
| H. Parallel compression | 9 | A and the serial path for each work unit |

## Implementation status

| Area | Implementation | Operational limits |
| --- | --- | --- |
| A | Codec_Limits, Codec_Usage and Archive_Limits | Reservations cover the configured batch and exclude caller buffers, runtime overhead and disk space |
| B | Deflate history seeded from the last 32 KiB of a preset dictionary | DICTID covers the full dictionary |
| C | Callback codecs, LZMA2 chunks, both PPMd variants, staged files and solid folder reuse | Image APIs retain their results. See the [inventory](CODEC_RESOURCES.md) for graph and encryption costs |
| D | Mixed ZIP64 methods 0–6, 8, 9, 12, 14, 20, 93, 95 and 98 with optional WinZip AES-256 | Split ZIP creation and windowed catalogue reads. PPMd8 reads restart and cut-off restoration |
| E | Linked and independent LZ4 with optional presets, Brotli literal contexts, backward copies and dictionary references | Brotli window logs 10–24, match search within the configured window |
| F | [Tarlib integration](../tar_streams/README.md) for gzip, Zstandard, XZ and BZip2 | The caller owns the underlying streams |
| G | XZ checks, concatenation, padding, multiple blocks and prefilters | The writer spools long indexes to disk |
| H | Ordered parallel ZIP, non-solid 7z, LZ4, XZ, BZip2 and raw Deflate | Up to 16 workers. Linked LZ4, Brotli and solid folders remain serial |

### XZ coverage

The [API guide](API.md#resumable-buffers) covers prepared streaming workers,
portable version 2 checkpoints, disk-backed indexes, shared range batches,
measured filter selection, parallel chunks, verified temporary storage,
filtered fragment recovery and ordered parallel diagnostics. Push encoders
adjust batch width against measured throughput. Parallel raw LZMA2 supports
preset encoding and reset-based decoding. Parallel XZ callbacks can resume
inside a block. Paged sidecars and shared readers support remote access
with incremental snapshots. Recovery includes checked block header repair
and provisional decoding of truncated tails.

The [XZ format specification](https://tukaani.org/xz/xz-file-format.txt) version 1.2.1 defines
the stream header, blocks, index, footer and padding. Reading and writing
support checks 0, 1, 4 and 10 (none, CRC32, CRC64 and SHA-256). LZMA2
(0x21) is last. Up to three prefilters can precede it. Delta (3) uses a
distance of 1–256. The supported branch filters are x86, PowerPC, IA-64,
ARM, ARM-Thumb, SPARC, ARM64 and RISC-V (4–11) with aligned 32-bit origins. The reader accepts
optional block sizes and compares observed blocks to the index. The writer
emits one stream and spills long indexes to disk. The array encoder emits one block.
Readers accept zero-block streams, stream padding and concatenated streams.
Push and step writers accept stream padding. Push writers can include both optional sizes with `Store_Sizes`. Concatenation is
available by joining complete streams. The [push API](API.md#push-sessions)
does this by default. Set `Single_Stream` to share a final index across flushes. See
[encoder tuning](API.md#encoder-tuning) for match finders and context settings
and [inspection and recovery](API.md#inspection-and-recovery) for block tools.
The [fixed-buffer filter](API.md#resumable-buffers) handles partial input
and output. The [range APIs](API.md#reading-multiple-ranges) share verified
blocks across requests and parallel workers. Index rebuilding preserves compressed payloads
and file repair writes a fresh CRC64 stream from recovered data.

### Other archive readers

CAB extraction supports Store, MSZIP, Quantum and LZX in a single cabinet or an ordered set.
RAR extraction supports stored files, RAR 4.x LZ and PPMd and RAR5
compression versions 0 and 1. See the [API limits](API.md) for exclusions.
Separate comparisons against 7-Zip and UnRAR matched 14 CAB members,
six RAR 4.x members and 25 RAR5 members. Additional checks covered a
legacy filtered executable, 14 members from four multipart RAR sets,
three members from a five-part cabinet and 32 entries in eight RAR4 and RAR5 archives
with encryption. The samples came from the
[libarchive tests](https://github.com/libarchive/libarchive/tree/master/libarchive/test)
and [libmspack tests](https://github.com/kyz/libmspack/tree/master/libmspack/test/test_files/cabd).

### Original validation record

All 1,034 AUnit tests passed in both development and release builds
with GNAT 15.2. The release build used `-O3` and stack checks.
The release run includes the three-block XZ index check. A separate
67,108,865-byte input produced one XZ stream with 1,025 blocks. XZ Utils
listed the stream and decoded it byte for byte.
The full `tools/bin/check_all` checklist, including `check_zlib`, passed
in an isolated source copy. Level-4 GNATprove discharged
1,005 checks in its configured scope. All 13 deterministic fuzz drivers
from the release checklist ran with zero crashes. The separate Zstandard
interoperability checks passed. The soak test ran 4,000 round trips and
4,000 mutations across four seeds with zero crashes.
The [stack probe](STACK_USAGE.md) covers 78 cases. The [heap probe](HEAP_USAGE.md)
covers 78 successful calls and 909 allocation failures. The subsequent [worker audit](HEAP_USAGE.md#worker-batches) covers the parallel paths. Separate
tests exercise the worker gate, low budgets, consumer allocation failure,
slow callbacks, cancellation and staging rollback.

[Reference checks](TESTING.md#optional-codec-interoperability) ran against
XZ Utils 5.4.5 and 5.8.1, gzip 1.12, bzip2 1.0.8, Zstandard 1.5.5 and
7-Zip 23.01. With 5.8.1 all
820 prefilter orders passed with each of four checks in both directions
at default filter properties. With 5.4.5 all 585 orders excluding RISC-V
passed. Separate tests cover nonzero origins, invalid properties, reserved
flags, overlong integers, index count, backward size and footer errors.
7-Zip decoded each of the five parallel and three solid 7z outputs.
The native extractor also read solid Copy, Deflate, LZMA, LZMA2, BZip2 and
PPMd folders with and without AES, and LZMA2 folders with x86 BCJ and Delta. ZIP checks included
Deflate64, PPMd8 restart and cut-off, the LZMA end-marker flag and
Zstandard methods 20 and 93. The ZIP writer
selected classic records at 65,534 entries and ZIP64 at 65,535 and 65,536.
7-Zip verified the 65,536-entry archive.
The XZ test includes a compressed
chunk that references a preceding uncompressed chunk. The writer test
requires two independently encoded blocks in one stream. GNU tar 1.35 extracted
131,584 bytes from each of the four compressed TAR archives.
The host lacked the bsdtar, lz4 and brotli executables. Separate checks
with libarchive 3.7.2, liblz4 1.9.4 and libbrotlidec 1.1.0 verified ZIP method 93, linked and
independent LZ4, all 15 Brotli windows and transformed dictionary references. These libraries are optional test tools.

## A. Resource limits and streaming contract

- [x] [Inventory](CODEC_RESOURCES.md) every encoder, decoder and archive entry point in
  `src/zlib.ads`. Record input and output limits, retained memory, cancellation,
  error mapping and whether the implementation buffers an entire payload.
  Include auxiliary archive readers and existing Zstandard workspaces.
- [x] Add compatible overloads for limits on compressed input, decoded bytes,
  working memory, archive entry count, metadata, per-entry and total output.
  Use checked 64-bit counters. Validate sizes before narrowing or allocating.
  Charge history, tables, solid folders and queued worker buffers to the same
  operation. Track bytes processed separately from bytes currently allocated.
- [x] Preserve existing defaults, wrapper selection, one-shot status codes,
  streaming exceptions and explicit close rules. Preserve `Insufficient_Memory`
  through nested codecs. Define progress, input exhaustion, output exhaustion,
  cancellation and finalization using the existing filter APIs as models.
- [x] Test zero, exact and one-byte-over limits, oversized declared windows,
  malformed trailers at the exact limit, many small entries, cancellation and
  allocation failures. Verify cleanup and preservation of existing output files.

## B. Deflate preset dictionaries

- [x] Extend `Zlib.LZ77_Matcher` and block selection to search the last 32 KiB
  of dictionary history. Keep the identifier
  over the entire dictionary and the trailer checksum over input alone.
- [x] Use owned history in one-shot, file and streaming paths. Carry it across
  block boundaries and sync flushes. Discard history on full flush and reset it
  for a new session. Keep stored blocks literal and preserve wrapper restrictions.
- [x] Demonstrate a match that references bytes before the first input byte.
  Verify long and empty dictionaries, wrong and missing dictionaries, tiny
  buffers and round trips with an independent decoder. Check existing bounds.

## C. Incremental processing for every codec

- [x] Build a shared test harness for arbitrary input splits, one-byte output,
  empty calls, early stop, repeated finish, truncation and reset. Verify that
  long streams deliver output before end of input and that retained payload
  memory stays within the configured window and block budget as input grows.
- [x] Audit Deflate, gzip and Zstandard against the harness. Reuse working
  filters. Replace complete-image delivery in file helpers with bounded reads,
  resumable codec state and immediate output draining.
- [x] Convert BZip2 block processing, LZMA-alone range coding, LZMA2 chunks
  and XZ framing. Retain only required coding state between calls. Bound XZ
  index storage separately. Implement both directions where supported.
- [x] Convert LZ4 and Brotli decoding, then apply the same harness to the
  encoders in E. Cover PPMd variants and remaining archive-only codecs and
  filters from A, including ZIP-LZMA and 7z solid streams.
- [x] Connect archive readers and writers to these paths. Stream solid folders
  once across member boundaries. Document metadata seeking or bounded spooling
  where required. Keep file publication staged until size, end markers and
  checksums pass. Document that callback bytes can precede final validation.

## D. ZIP writer methods

- [x] Add a typed method choice to new overloads of `ZIP`, `ZIP_File` and
  `ZIP_Files`, including mixed methods per archive. Preserve existing
  Stored and Deflate calls and keep directory entries Stored.
- [x] Share codec logic with `Compress_ZIP_External_File`. Deliver Zstandard
  (93) first, then BZip2 (12), ZIP-LZMA (14) and PPMd (98). Offer legacy
  Zstandard (20) by explicit request. Emit method-specific framing, flags and version
  fields consistently in local headers and the central directory.
- [x] Stream file payloads, track CRC and sizes, and handle ZIP64 transitions.
  Test empty, mixed, forced ZIP64 and large entries, cancellation and damaged
  metadata. Verify both directions with independent tools supporting each method.

## E. LZ4 and Brotli compression

- [x] LZ4 first. Add framed compression with a bounded match finder, raw block
  fallback, independent and linked blocks, optional content size and checksums.
- [x] Brotli next. Add meta-block construction, literal and copy commands,
  distance coding, prefix codes, context modelling and static dictionary
  selection. Include an uncompressed fallback and explicit window limits.
- [x] Expose array, file and incremental APIs for each. Test actual compressed
  blocks on repetitive data, incompressible fallback, boundary distances,
  split headers, checksums where applicable and independent decoding.

## F. Compressed TAR through Tarlib

- [x] Put adapters in a separate integration crate using public APIs from
  both projects. Keep the core crates independent. Leave TAR headers, path
  handling, metadata and extraction policy with Tarlib.
- [x] Implement `Tarlib.Outputs.Output_Sink.Write` over a compression filter
  and `Tarlib.Inputs.Input_Source.Read` over a decompression filter. Start
  with `.tar.zst` and `.tar.gz`. Add `.tar.xz` and `.tar.bz2` after C.
- [x] Call `Tarlib.Writers.Finish` before finishing compression. On read,
  drain and validate the outer stream after TAR terminators. Return EOF only
  at actual end of input. Map adapter failures to Tarlib statuses while
  retaining the codec error and leaving caller-owned streams open.
- [x] Round-trip empty archives, long names, directories and large files
  without an intermediate TAR file. Check short reads, interrupted writes,
  truncated trailers and interoperability with independent archive tools.

## G. XZ format coverage

- [x] Record the target XZ specification revision and enumerate its defined
  checks, filters, legal chains and stream layouts. Track read and write
  coverage separately against that list.
- [x] Extend the current LZMA2 subset to concatenated streams, stream padding,
  empty streams, multiple blocks, optional block sizes and SHA-256 checks
  alongside none, CRC32 and CRC64. Reuse CryptoLib for SHA-256.
- [x] Implement Delta and architecture-specific BCJ filters with XZ-specific
  properties and alignment. Reuse compatible 7z transforms. Validate filter
  order, variable-length integers, index records, backward sizes and footers.
- [x] Exercise every supported combination against reference XZ tools in
  both directions. Reject corrupt and reserved encodings deterministically.
  Close this item only when every defined case in the coverage list passes.

## H. Parallel compression beyond Zstandard

- [x] Reuse the Zstandard worker lifecycle where practical. Add opt-in worker
  counts, a bounded queue, ordered output and shared memory accounting.
  Preserve serial defaults and deterministic output for a fixed configuration.
- [x] Start with independent ZIP members and non-solid 7z folders. Then add
  BZip2 blocks, XZ blocks, independent LZ4 blocks and parallel Deflate block
  preparation with ordered bit assembly. Preserve history and flush boundaries.
  Keep dependent coding steps serial within each work unit.
- [x] Compare decoded output and metadata with serial operation. Force
  out-of-order completion, worker failure, cancellation, slow consumers and
  low memory. Verify all tasks join and staged files and buffers are released.

## Completion checks for every delivery

- [x] Add regression tests and deterministic fuzz seeds. Record reference tool
  versions and skipped interoperability cases separately from passing cases.
  Keep runtime codecs pure Ada and external tools optional for consumers.
- [x] Update public GNATdoc, API and format guides, examples and discovery
  documents following the [documentation checks](TESTING.md#documentation-completeness-checks).
  Mark support only after tests pass.
- [x] Run the [validation sequence](TESTING.md#main-commands) with
  GNAT 15, including level-4 GNATprove and the release suite with stack checks.
  Follow [stack](STACK_USAGE.md) and [heap](HEAP_USAGE.md) checks for memory
  changes. Record the results and remaining restrictions before closing a phase.
