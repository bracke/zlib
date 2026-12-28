# Stack usage in the Ada Zlib crate

This library uses the task stack, GNAT's secondary stack and heap allocations.
The fast zlib decoder keeps the growing output on the heap. It copies the
verified bytes directly into the one-based return object. Stored Deflate
writes into the return object as well. A caller that declares a large local
array can still exhaust the task stack.

## Release measurements

Linux x86-64, GNAT 15.2, 0.1.0-dev, release library with `-O3 -gnatn -gnata`.
The [78 probe results](stack_usage.csv) include two main sizes, two data
patterns, an idle baseline, selected Zstandard levels and three extra
arena cases. Each row is a separate process.

All measurements below are high-water marks in **bytes**. The comparison
uses 1 MiB of plain data in both directions, pseudorandom six-bit bytes
unless marked repeating. Both runs include an idle baseline of 4,012 task
bytes and zero secondary bytes. The Zstandard level is 3 where applicable.

| Operation | Task before | Task after | Secondary before | Secondary after |
|---|---:|---:|---:|---:|
| Deflate | 170,612 | 17,652 | 3,147,584 | 820,672 |
| Inflate, zlib | 1,050,508 | 13,384 | 2,107,424 | 1,058,832 |
| Deflate_Stored (repeating) | 1,050,460 | 4,012 | 1,058,928 | 1,058,928 |
| Deflate filter | 162,020 | 9,060 | 2,098,992 | 0 |
| Inflate filter | 68,812 | 4,012 | 0 | 0 |
| Zstd compress | 245,708 | 44,164 | 796,896 | 796,896 |
| Zstd decompress | 200,684 | 69,804 | 1,058,832 | 1,058,832 |
| Zstd compress into workspace | 240,076 | 38,500 | 32 | 32 |
| Zstd decompress into workspace | 163,964 | 33,068 | 0 | 0 |
| Zstd decompress arena (repeating) | 201,996 | 70,956 | 0 | 0 |

On repeating data the 64 KiB and 1 MiB fast Inflate calls used **13,716**
and **13,804** task bytes respectively. Their secondary peaks rose with the
returned array. For incremental consumption use `Inflate_Init` and `Translate`
with bounded caller buffers. Both filters gave the same peaks with whole
buffers and 4 KiB input and output slices wherever both were tested.
The Inflate filter stayed within the idle watermark.

## Memory ownership and limits

* Deflate filters own heap storage for the input block and pending bits.
  The matcher transfers its token allocation to the scorer and emitter.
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
  exactly 65,536, 131,071 and 131,072 bytes. All three measured 69,276 task
  bytes and zero secondary bytes with a fresh 128 KiB history ring.
* Archive payloads, central directories, file lists and 7z coder tables
  can require substantial heap storage. Controlled holders release these
  buffers on normal and exceptional exits. Whole-member extraction still
  needs memory proportional to member size. Use streaming where available.
* GNAT stores temporary values such as unconstrained array results on a
  separate secondary stack. This runtime can allocate extra chunks on the
  heap (`s-secsta.adb`, `new SS_Chunk`). Size the task stack separately.
  A zero secondary reading says nothing about direct heap allocations.
* Budget parallel workers separately. `src/zlib-zstd_frames.adb` requests
  2 MiB per decoder and 4 MiB per encoder. `src/zlib-zstd_jobs.adb` requests
  4 MiB per job worker. These are reservations. The probe measures its own
  task only.

## Compiler survey

The GNAT 15 release library produced 6,815 records including generated code
and fuzz helpers. GCC classified 6,414 as static, 356 as dynamic with a
bound and 45 as dynamic without a reported bound. The [individual frame
review](DYNAMIC_FRAMES.md) covers all 52 from the preceding survey. See
[heap usage](HEAP_USAGE.md) for allocation measurements and failure tests.

Selected compiler frame sizes in bytes follow. Dynamic entries can omit
variable storage. Callers and callees may be active at the same time.

| Routine | Before | After | GCC classification after |
|---|---:|---:|---|
| Raw_Inflate.Decode | 199,664 | 400 | static |
| Zstd_Decompress_Arena | 167,520 | 36,480 | static |
| Compress_With_Header | 161,712 | 8,704 | static |
| BZip2_Decoder.Run | 154,640 | 3,648 | dynamic |
| Deflate_File_Streaming_Internal | 154,320 | 1,312 | static |
| Zstd_Encoder.Encode_Block | 131,168 | 176 | dynamic, bounded |
| Seven_Zip_Listing.List_From_Parts | 98,848 | 18,176 | dynamic, bounded |
| ZIP_Streaming_Extraction.Extract_Member | 66,000 | 784 | dynamic, bounded |
| Huffman.Clear | 65,568 | 8 | static |

## Reproduce from the repository root

Use a fresh audit object directory for a new survey to avoid stale compiler reports.
The nested build selects release inside the Alire GNAT 15 environment.

```sh
alr exec -- sh -c '
  alr build --release -- --subdirs=stack_audit -j3 -cargs:Ada -fstack-usage -fcallgraph-info=su,da &&
  gprbuild -P tools/stack_audit/audit.gpr -p -j3 --subdirs=stack_audit -cargs:Ada -fstack-usage -fcallgraph-info=su,da
'
sh tools/stack_audit/frames.sh > /tmp/frames.tsv
sh tools/stack_audit/run.sh > /tmp/stack.csv 2> /tmp/stack.log
sh tools/stack_audit/check.sh /tmp/stack.csv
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
