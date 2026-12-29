# Release heap measurements

On Linux x86-64 with GNAT 15.2, all 84 successful operations and all 1,053
allocation-failure cases ended with zero tracked live bytes. These figures
describe the current implementation. No comparable heap measurements were
available before the [stack changes](STACK_USAGE.md).

## Peak live requested bytes

Each column uses 1 MiB of plain six-bit pseudorandom data. The [full
measurements](heap_usage.csv) also cover 4 KiB and 64 KiB inputs, allocation
counts and live bytes just after workspace preparation.

| Operation | Encode | Decode |
|---|---:|---:|
| zlib one-shot | 3,167,696 | 4,290,284 |
| Stored zlib | 1,048,720 | 5,243,300 |
| gzip one-shot | 3,167,696 | 3,145,788 |
| Deflate and Inflate filters | 2,119,116 | 263,792 |
| Zstandard one-shot | 3,862,596 | 2,228,268 |
| Zstandard filter | 5,243,116 | 8,818,224 |
| Zstandard prepared workspace | 34,901,748 | 34,901,748 |
| Zstandard arena | 0 | 0 |
| ZIP | 3,480,112 | 3,145,788 |
| 7z bzip2 | 19,871,644 | 6,926,468 |
| 7z LZMA | 10,176,676 | 5,803,356 |
| 7z LZMA2 | 2,895,104 | 5,848,084 |
| LZMA-alone | 2,692,196 | 3,145,788 |
| PPMd7 | 2,907,568 | 2,907,508 |

The prepared workspace held 33.28 MiB immediately after preparation at
all three sizes. The arena uses caller-provided storage, including a 128 KiB
scratch buffer here. The arena decoder can also need up to 128 KiB of task
stack for regenerated literals. See the [frame review](DYNAMIC_FRAMES.md).

The CSV labels ZLIB_STREAM and GZIP_STREAM refer to one-shot calls producing
those formats. DEFLATE_STREAM uses the filters with whole buffers and Finish.
ZSTD_FILTERED drains output in 4 KiB slices. The 7z rows include container
work. PPMd7 exercises the internal codec with order six and a 1 MiB pool.

## Failure testing

A separate writer test refuses each measured GNAT allocation in stored ZIP,
stored 7z and Deflate 7z file creation. Each refusal must return
`Insufficient_Memory`, release all tracked allocations, preserve the existing
output and leave no partial file. These trials are separate from the CSV totals.

The same probe sweeps allocation failures in XZ workspace encoding and
indexed range decoding. It checks empty failure results, status codes and
zero tracked live bytes after scope exit. A separate XZ arena check runs
binary-tree encoding across four filtered blocks and decodes two concatenated
copies. It exercises all four checks and an unaligned
scratch slice. The step probe encodes four full-chunk parser blocks into
separate streams and decodes the concatenation. Both directions must make
zero tracked allocations with the fixed arena. The pool probe prepares two
workers before tracking, then encodes and decodes independent images in
caller-owned slices. Both batches must also have zero tracked allocations.
The same workers then encode and decode a single four-block XZ stream with
128-byte blocks and a 256-byte index cap. They repeat with a Delta filter and
a three-block stream limit and then use raw LZMA2 in both directions.
All six calls require zero tracked allocations and zero live bytes.
The probe repeats both framed decodes through `XZ_Verified_Into`
with exact temporary capacity and the same zero-allocation checks.

The 4 KiB run refused each of the 613 allocation attempts observed in the
successful runs, one per process. At 64 KiB the probe refused 440 allocations.
It tested every baseline position except for LZMA and LZMA2 encoding, where
it tested the first, middle and last positions out of 176 and 2,052.
The 1 MiB run measured successful operations only.

* 938 calls returned Insufficient_Memory with no output.
* 109 raised Storage_Error during filter, workspace or internal codec work.
  The CSV status is meaningful only when the outcome is RETURNED.
* Six Inflate calls recovered through the fallback and returned the expected bytes.

The standalone LZMA tests injected 73 allocation failures during encoding
and 37 during decoding. Every failure returned Insufficient_Memory with
empty output and zero live bytes.

The initial sweep exposed leaks during partial Inflate initialization, bzip2
block setup and PPMd7 allocation or result creation. They now release partially
acquired storage. Stored Deflate reports Insufficient_Memory on result allocation
failure and the bzip2 wrapper preserves that status.

## Worker batches

The [52 worker observations](worker_usage.csv) include seven encoders at
widths 1, 2 and 16. The following maxima are bytes measured at width 16.
Worker columns report the highest individual watermark. The heap column
covers the entire batch, including the coordinator. Scheduling affects
how many allocations overlap.

| Encoder | Worker stack | Worker secondary | Peak heap |
| --- | ---: | ---: | ---: |
| Raw Deflate | 13,940 | 0 | 28,336,520 |
| Independent LZ4 | 5,356 | 75,808 | 4,158,128 |
| BZip2 | 29,236 | 0 | 13,523,912 |
| XZ | 4,076 | 5,792 | 11,436,028 |
| Zstandard | 36,980 | 32 | 44,734,536 |
| ZIP Deflate | 15,268 | 96 | 2,194,324 |
| Non-solid 7z Deflate | 15,348 | 96 | 1,737,792 |

Each BINARY_V1 stream uses 65,536 bytes per configured worker plus 13 bytes. Raw
Deflate uses 32 KiB jobs, so its 16-worker run created 32 tasks in two
batches. ZIP and 7z use one extra member beyond the configured width,
starting at 4 KiB and decreasing by one byte per member. Each source file
has a distinct first byte. The probe checks catalogue order, names and sizes,
then extracts each member and checks its length, contents and EOF. File
output leaves the callback byte count at zero. The CSV records task count
over the whole operation and separate caller watermarks. The Zstandard
caller retained its array result on the secondary stack, peaking at
685,856 bytes. Serial calls create no child tasks.

Five additional two-worker cases give the first job a full block of
pseudorandom data and the second just 13 bytes. All five produced the
original bytes in order. The XZ worker secondary stack fell from 151,728 to
75,840 bytes in this case with the new encoder. Workers borrow the input
block directly and keep the match and probability tables on the heap. The width-16 results above use a different input
and cannot serve as upper bounds for other data.

The probe uses a synchronized GNAT allocation table and a dependent-task
termination handler. The binder prints individual task watermarks on stderr.
Seven setup failures refuse allocation one. Seven execution failures
refuse the first request of at least 32 KiB from a child thread. Four
consumer failures raise Storage_Error on delivery after reading starts.
All 18 returned Insufficient_Memory. Four slow consumers completed and four
cancellations returned Cancelled. Every run finished with zero tracked
live bytes. The script checks archive rollback and temporary file cleanup.
The [reservation inventory](CODEC_RESOURCES.md) describes the separate
accounting rules. A measured peak cannot establish a safe reservation.

## Reproduce from the repository root

```sh
alr exec -- sh -c '
  alr build --release -- --subdirs=stack_audit -j3 -cargs:Ada -fstack-usage -fcallgraph-info=su,da &&
  grep -E "Build_Profile.*:=.*release" config/zlib_config.gpr &&
  gprbuild -P tools/heap_audit/heap.gpr -p -j3 --subdirs=stack_audit -cargs:Ada -fstack-usage -fcallgraph-info=su,da
'
probe=$PWD/obj/heap_audit/stack_audit/check_failures
work=$(mktemp -d)
(cd "$work" && timeout 30 "$probe")
rmdir "$work"
sh tools/heap_audit/matrix.sh workers > /tmp/workers.csv 2> /tmp/tasks.log
sh tools/heap_audit/run.sh 4096 sweep > /tmp/heap-small.csv
sh tools/heap_audit/run.sh 65536 sample > /tmp/heap-medium.csv
sh tools/heap_audit/run.sh 1048576 > /tmp/heap-large.csv
```

The sample mode tests three positions when an operation exceeds 100 calls.
The script exits unsuccessfully for a missed injection, a live allocation,
an unexpected result, an arena allocation or a failed round trip. To replay
one refusal, run e.g. `obj/heap_audit/stack_audit/measure_heap bzip2 encode 4096 6`.

The test executable uses GNU linker wrapping of GNAT malloc, realloc and free.
The serial probe measures one task from API setup through cleanup, including secondary
stack chunks allocated through those hooks. It continues tracking frees
until the worker terminates. The fixed meter reserves one of 16,384 slots before
each allocation or resize. The capacity check fills the table, verifies
refusal, then frees all entries and starts another measurement. Overflow
invalidates a run. GNAT can allocate the exception object without recursively
entering the full table. The same probe injects failures
during ZIP split setup and 7z stored and Deflate writer initialization.
Fixtures, caller buffers, verification, native library allocations outside
the hooks, allocator overhead and task stack reservations are excluded.
These are workload observations. They cannot establish process RSS, a maximum
memory requirement or leak freedom on untested paths.
