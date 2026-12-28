# Release heap measurements

On Linux x86-64 with GNAT 15.2, all 78 successful operations and all 939
allocation-failure cases ended with zero tracked live bytes. These figures
describe the current implementation. No comparable heap measurements were
available before the [stack changes](STACK_USAGE.md).

## Peak live requested bytes

Each column uses 1 MiB of plain six-bit pseudorandom data. The [full
measurements](heap_usage.csv) also cover 4 KiB and 64 KiB inputs, allocation
counts and live bytes just after workspace preparation.

| Operation | Encode | Decode |
|---|---:|---:|
| zlib one-shot | 3,167,691 | 4,290,284 |
| Stored zlib | 1,048,720 | 5,243,300 |
| gzip one-shot | 3,167,691 | 3,145,788 |
| Deflate and Inflate filters | 2,119,111 | 263,792 |
| Zstandard one-shot | 3,862,596 | 2,228,268 |
| Zstandard filter | 5,243,116 | 8,818,224 |
| Zstandard prepared workspace | 34,901,748 | 34,901,748 |
| Zstandard arena | 0 | 0 |
| ZIP | 3,480,112 | 3,145,788 |
| 7z bzip2 | 19,871,644 | 8,859,076 |
| 7z LZMA | 10,176,676 | 5,803,744 |
| 7z LZMA2 | 2,895,104 | 5,848,472 |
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

The 4 KiB run refused each of the 563 allocation attempts observed in the
successful runs, one per process. At 64 KiB the probe refused 376 allocations.
It tested every baseline position except for LZMA and LZMA2 encoding, where
it tested the first, middle and last positions out of 177 and 2,053.
The 1 MiB run measured successful operations only.

* 824 calls returned Insufficient_Memory with no output.
* 109 raised Storage_Error during filter, workspace or internal codec work.
  The CSV status is meaningful only when the outcome is RETURNED.
* Six Inflate calls recovered through the fallback and returned the expected bytes.

The initial sweep exposed leaks during partial Inflate initialization, bzip2
block setup and PPMd7 allocation or result creation. They now release partially
acquired storage. Stored Deflate reports Insufficient_Memory on result allocation
failure and the bzip2 wrapper preserves that status.

## Reproduce from the repository root

```sh
alr exec -- sh -c '
  alr build --release -- --subdirs=stack_audit -j3 -cargs:Ada -fstack-usage -fcallgraph-info=su,da &&
  gprbuild -P tools/heap_audit/heap.gpr -p -j3 --subdirs=stack_audit -cargs:Ada -fstack-usage -fcallgraph-info=su,da
'
sh tools/heap_audit/run.sh 4096 sweep > /tmp/heap-small.csv
sh tools/heap_audit/run.sh 65536 sample > /tmp/heap-medium.csv
sh tools/heap_audit/run.sh 1048576 > /tmp/heap-large.csv
```

The sample mode tests three positions when an operation exceeds 100 calls.
The script exits unsuccessfully for a missed injection, a live allocation,
an unexpected result, an arena allocation or a failed round trip. To replay
one refusal, run e.g. `obj/heap_audit/stack_audit/measure_heap bzip2 encode 4096 6`.

The test executable uses GNU linker wrapping of GNAT malloc, realloc and free.
It measures one worker from API setup through cleanup, including secondary
stack chunks allocated through those hooks. It continues tracking frees
until the worker terminates. The fixed meter holds 16,384 live allocations.
Fixtures, caller buffers, verification, native library allocations outside
the hooks, allocator overhead and task stack reservations are excluded.
These are workload observations. They cannot establish process RSS, a maximum
memory requirement or leak freedom on untested paths.
