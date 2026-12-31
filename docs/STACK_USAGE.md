# Stack usage in the Ada Zlib crate

This library uses the task stack, GNAT's secondary stack and heap allocations.
The fast zlib decoder keeps the growing output on the heap. It copies the
verified bytes directly into the one-based return object. Stored Deflate
writes into the return object as well. A caller that declares a large local
array can still exhaust the task stack.

## Release measurements

Linux x86-64, GNAT 15.2, 0.1.0-dev, release library with `-O3 -gnatn -gnata`.
The [82 probe results](stack_usage.csv) include two main sizes, two data
patterns, an idle baseline, selected Zstandard levels and three extra
arena cases. Each row is a separate process.

All measurements below are high-water marks in **bytes**. The comparison
uses 1 MiB of plain data in both directions, pseudorandom six-bit bytes
unless marked repeating. Both runs include an idle baseline of 4,012 task
bytes and zero secondary bytes. The Zstandard level is 3 where applicable.

| Operation | Task before | Task after | Secondary before | Secondary after |
|---|---:|---:|---:|---:|
| Deflate | 170,612 | 17,748 | 3,147,584 | 820,672 |
| Inflate, zlib | 1,050,508 | 13,432 | 2,107,424 | 1,058,832 |
| Deflate_Stored (repeating) | 1,050,460 | 4,012 | 1,058,928 | 1,058,928 |
| Deflate filter | 162,020 | 9,156 | 2,098,992 | 0 |
| Inflate filter | 68,812 | 4,012 | 0 | 0 |
| Zstd compress | 245,708 | 44,212 | 796,896 | 796,896 |
| Zstd decompress | 200,684 | 69,820 | 1,058,832 | 1,058,832 |
| Zstd compress into workspace | 240,076 | 38,548 | 32 | 32 |
| Zstd decompress into workspace | 163,964 | 33,132 | 0 | 0 |
| Zstd decompress arena (repeating) | 201,996 | 70,988 | 0 | 0 |

On repeating data the 64 KiB and 1 MiB fast Inflate calls used **13,764**
and **13,852** task bytes respectively. Their secondary peaks rose with the
returned array. For incremental consumption use `Inflate_Init` and `Translate`
with bounded caller buffers. Both filters gave the same peaks with whole
buffers and 4 KiB input and output slices wherever both were tested.
The Inflate filter stayed within the idle watermark.

The LZMA-alone writer used 4,844 task bytes for both repeating input
sizes. Its 1 MiB case used 33,584 secondary bytes. The decoder used 15,756
task bytes and 1,058,832 secondary bytes for the same input.

## Memory ownership and limits

* Deflate filters own heap storage for the input block and pending bits.
  Installing a preset dictionary grows scratch by 32 KiB before input
  starts. Only the tail is retained. The matcher transfers its token allocation to the scorer and emitter.
  Closing a filter releases its buffers. Scope exit also releases them.
  One-shot wrappers borrow contiguous input as a read-only stream view.
* Zstandard encoders reuse a single backward writer across literals and
  sequences. Prepared workspaces reserve Huffman scratch before the first
  call. Other contexts can allocate scratch as needed. A lower task-stack
  peak can mean more heap storage retained by each active context.
* Arena decompression writes into the caller's output. A short destination
  uses checked copies. Regenerated literals borrow unused history space when
  possible. With insufficient free history the arena path can still use
  up to **128 KiB of task stack** for literals plus decoder state and callees.
  The `UNZSTD_ARENA_EXACT` cases decode normal Huffman-coded frames into
  exactly 65,536, 131,071 and 131,072 bytes. All three measured 69,308 task
  bytes and zero secondary bytes with a fresh 128 KiB history ring.
* ZIP file readers scan central records in a heap window of at most
  196,651 bytes. Returned catalogues, archive payloads and 7z coder tables
  can require substantial heap storage. Controlled holders release these
  buffers on normal and exceptional exits. Whole-member extraction still
  needs memory proportional to member size. Use streaming where available.
* GNAT stores temporary values such as unconstrained array results on a
  separate secondary stack. This runtime can allocate extra chunks on the
  heap (`s-secsta.adb`, `new SS_Chunk`). Size the task stack separately.
  A zero secondary reading says nothing about direct heap allocations.
* Budget parallel workers separately. `src/zlib-zstd_frames.adb` requests
  2 MiB per decoder and 4 MiB per encoder. `src/zlib-zstd_jobs.adb` requests
  4 MiB per job worker. These are reservations. The [worker probe](HEAP_USAGE.md#worker-batches) measures
  task and secondary stack peaks across the batch. The ZIP, 7z, LZ4, XZ, Deflate and BZip2 batch workers use the runtime's
  default task stack size. Each batch has at most 16 jobs.

## Compiler survey

The GNAT 15 release library produced 12,241 records including generated code
and fuzz helpers. GCC classified 11,564 as static, 595 as dynamic with a
bound and 82 as dynamic without a reported bound. The [individual frame
review](DYNAMIC_FRAMES.md) covers all 52 from the preceding survey. See
[heap usage](HEAP_USAGE.md) for allocation measurements and failure tests.

Selected compiler frame sizes in bytes follow. Dynamic entries can omit
variable storage. Callers and callees may be active at the same time.

| Routine | Before | After | GCC classification after |
|---|---:|---:|---|
| Raw_Inflate.Decode | 199,664 | 400 | static |
| Zstd_Decompress_Arena | 167,520 | 36,480 | static |
| Compress_With_Header | 161,712 | 8,704 | static |
| BZip2_Decoder.Run | 154,640 | 3,664 | dynamic |
| Deflate_File_Streaming_Internal | 154,320 | 1,488 | static |
| Zstd_Encoder.Encode_Block | 131,168 | 176 | dynamic, bounded |
| Seven_Zip_Listing.List_From_Parts | 98,848 | 12,176 | dynamic, bounded |
| ZIP_Streaming_Extraction.Extract_Member | 66,000 | 912 | dynamic, bounded |
| Huffman.Clear | 65,568 | 8 | static |

## Reproduce from the repository root

Build the standalone audit and release tools from the repository root with
`alr exec -- gprbuild -P tools/drivers/drivers.gpr`.

Use a fresh audit object directory for a new survey to avoid stale compiler reports.
Confirm that the profile check prints `release` before building the probe.

```sh
alr build --release -- --subdirs=stack_audit -j3 -cargs:Ada -fstack-usage -fcallgraph-info=su,da
grep -E "Build_Profile.*:=.*release" config/zlib_config.gpr
alr exec -- gprbuild -P tools/stack_audit/audit.gpr -p -j3 --subdirs=stack_audit -cargs:Ada -fstack-usage -fcallgraph-info=su,da
./tools/bin/audit_driver frames > /tmp/frames.tsv
./tools/bin/audit_driver stack > /tmp/stack.csv 2> /tmp/stack.log
./tools/bin/audit_driver check-stack /tmp/stack.csv
obj/audit/stack_audit/measure_stack zstd_into 1048576 3 six_bit
```

The probe accepts an operation from the CSV, 1 to 1,048,576 plain bytes,
an optional Zstandard level and optional pattern. The level column records
the argument even when ignored, including non-Zstandard operations and frames
created by the arena encoder. The exact-size arena cases use the normal encoder.
Fixture creation, caller buffer allocation, workspace preparation and
round-trip assertions occur outside the measured 8 MiB task. Filter lifecycle
and result copying into preallocated buffers occur inside it.

The binder's `-u8` enables stack painting. `GNAT.Task_Stack_Usage` estimates
the deepest touched location and can miss untouched reservations.
`System.Secondary_Stack.SS_Get_Max` is GNAT-specific and generates a
portability warning. Neither measurement tracks total heap consumption.
These observations cannot establish safe minimum stack sizes. Allow headroom
for application frames, callbacks, compiler changes and untested inputs.
