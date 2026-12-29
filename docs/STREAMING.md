# Streaming API contract

This document is the consumer-facing contract for `Filter_Type`,
`Inflate_Init`, `Translate`, `Flush`, `Stream_End`, and `Close`.

For LZ4, Brotli, BZip2 and XZ read callbacks, fill only the supplied slice.
Return zero at EOF. Counts above the slice length return `Input_File_Error`.
LZ4 counts delivered bytes only after a block passes the frame size check.

Zstandard stream compression uses lazy search at levels 6 through 12 with
the default strategy. See the [level table](API.md#levels-dictionaries-and-limits).
For Zstandard decoding use `Zstd_Decompress_Stream` or `Zstd_File_To_Consumer_64`.
For caller-owned buffers initialize a `Zstd_Filter` in `Zstd_Decode` mode.
Initialization reserves the configured history and block buffers.
For synchronous array decoding with an existing history buffer use
`Zstd_Decompress_Arena`. Set `Max_Output_Bytes` for the whole stream and `Max_Window_Bytes` for
history. Use `Zstd_Options` to limit frame count, block count and decoder
CPU time. Set `Magicless` explicitly when the source omits frame magic.
Use `Stream_Workers` for bounded read-ahead and parallel frame decoding.
Callback and file decoding can buffer up to 32 MiB of input and 128 MiB of
decoded frames per batch. With four or more workers, decoding of large
independent frames can overlap reads of later frames. Delivery stays in
frame order. A single worker minimizes read-ahead.
When opening a seek index with `Verify_Index`, include decoder scratch and
cached entries in the same `Max_Memory_Bytes` budget.
Pass a prepared `Zstd_Workspace` as the first argument of the callback
decoder for serial, allocation-free reuse. Earlier blocks may be delivered before the last checksum is known.
See [Zstandard streaming](API.md#zstandard-streaming).

For known-size legacy .lzma output, pass the complete input to
[`LZMA_Alone_Compress`](API.md#standalone-lzma).
For unknown input sizes, use `LZMA_Alone_Compress_Stream (Read, Write, Status)`.
Return a zero count at EOF. The encoder emits an end marker. Discard partial output on failure.

For LZ4, Brotli, BZip2, XZ and LZMA-alone see [callback codecs](API.md#callback-codecs).
For backpressure use the [resumable XZ filter](API.md#resumable-buffers).
Keep the arena stable, resubmit unconsumed bytes on `Need_Output` and
continue with Finish set until `Stream_Done`. For managed decode storage
reuse an `XZ_Decoder_Workspace` between operations. Raw LZMA2 delivers
per chunk. XZ verifies blocks before delivery by default. Early_Output
bounds history by the dictionary and delivers provisional chunks. Discard
them on failure. To pause, save a trusted version 2 snapshot with
`XZ_Save_State` and resume with `XZ_Restore_State` in a disjoint arena. Use `End_Stream` to drain
a padded stream while leaving the filter open. Raw step filters take a
Preset on the first call. For complete validation before the first callback
use `XZ_Verified_Stream` with a decoded temporary file limit. For allocation-free verification use
`XZ_Verified_Into` with a caller-owned result buffer and early decoder arena.

Use [XZ push sessions](API.md#push-sessions) for incremental input with
explicit flush, finish and close. By default each flushed encoder block forms a
complete stream. Set `Single_Stream => True` to share a final index and
call `XZ_Set_Filters` or `XZ_Set_Tuning` between blocks. Use Observe for
per-block encoding statistics. For one allocation-free callback stream
use `XZ_Parallel_Stream` after preparing the pool and arena. Reserve
Filtered space for explicit chains. Blocks_Per_Stream controls splitting.
Save the parallel checkpoint after a stream, seek both callbacks to the
recorded counts and pass Resume to continue. For a position inside a
block pass Pause_At and a separate buffer sized by `XZ_Parallel_Checkpoint_Size`.
Retain that buffer when the callback returns a partial checkpoint.
Prepared raw LZMA2 workers use the same arena query. Size each worker
for a whole dictionary reset group. Push encoders can share a preset
and retained history across workers. Raw push decoders drain independent
resets before a dependent chunk. For framed rate tuning, Adaptive_Workers
varies batch width within the prepared pool. Push decoding
retains a decoded block for verification. Raw LZMA2 sessions deliver chunks.
Return False from `Progress` to cancel. Parallel sessions queue blocks
across updates. `XZ_End_Stream` drains an XZ encoder and writes its padding. `Spill_Threshold` bounds in-memory index batches
for decoding or single-stream encoding. Use `XZ_Decode_Stream_64` for
automatic worker selection and 64-bit cumulative output limits.
For repeated ranges, open an `XZ_Checkpoint_Reader` with immutable local
or remote data. Concurrent calls use private decoders and serialized reads.
Close only after all calls have returned.

For an XZ file or array, [indexed reads](API.md#xz-encoding-and-indexed-reads)
can skip unrelated blocks or decode independent blocks in parallel. On nonseekable
input, `XZ_Decompress_Stream` with multiple workers stages complete blocks
and returns verified batches in order. The default one-worker path delivers
data incrementally. Both accept `Cancel` and `Max_Memory_Bytes`.
A short read supplies more data. Only a zero count signals EOF. A consumer
can stop early by clearing `Continue`. Check the final status before trusting
bytes that arrived ahead of a checksum or end marker. Use `Process_Stream`
to combine 64-bit cumulative transfer limits, workspace reservations and cancellation. The
read and consumer callbacks always run on the calling task.

## Task safety

Keep XZ sessions, filters, workspaces and indexes private to one active
caller except for shared `XZ_Read_Ranges`, `XZ_Read_Shared` and `XZ_Prefetch_Request`
operations on one open index. Wait for all requests before closing it.
Use a distinct arena per filter. Do not reenter a session or change
an index from its callback. Worker batches join before ordered delivery.

Streaming inflate is safe for parallel callers when each Ada task uses its own
`Filter_Type` object and caller-owned input/output buffers. A `Filter_Type` is
mutable session state and is not internally synchronized; protect it externally
if it is shared between tasks.

## Supported wrappers and payloads

Supported:

- `Header => Default`: lightweight wrapper auto-detection for zlib, gzip, or raw Deflate input
- `Header => Zlib_Header`: zlib wrapper, Deflate payload, Adler-32 trailer
- `Header => GZip`: gzip member input containing a Deflate payload, CRC32 trailer, and ISIZE trailer;
  multi-member mode is the default, and explicit single-member mode is available through the overload
  that takes `GZip_Member_Mode`
- `Header => Raw_Deflate`: Deflate payload only, with no wrapper and no trailer checksum

Supported Deflate payloads:

- stored blocks (`BTYPE = 00`)
- fixed-Huffman blocks (`BTYPE = 01`)
- dynamic-Huffman blocks (`BTYPE = 10`)

Unsupported:

- implicit wrapper switching after the first stream has been detected in an already-open streaming filter

Unsupported wrappers or malformed block types fail deterministically with
`Zlib_Error`.

## Relationship to one-shot inflate

`Inflate`, `Inflate_Auto`, one-shot `Inflate_With_Header` with
`Header => Default`, and streaming `Inflate_Init` with `Header => Default` use
lightweight wrapper auto-detection for zlib, gzip, or raw Deflate input. Gzip
one-shot and streaming paths accept concatenated members by default; pass
`GZip_Mode => Single_Member` when strict single-member boundaries are required.
Streaming callers can still use concrete `Header_Type` values when wrapper
strictness is required.

## State model

`Filter_Type` is limited private. Externally observable states are:

| State | Observable behavior |
| --- | --- |
| Closed | Default state and state after `Close`; `Is_Open` is `False`. |
| Open | State after `Inflate_Init`; `Is_Open` is `True`. |
| Failed | State after fatal `Zlib_Error`; `Is_Open` remains `True` until `Close`. |
| Ended | State after full wrapper-validated stream end; `Is_Open` remains `True` until `Close`. |

`Inflate_Init` may be called on a closed, open, failed, or ended filter. It
resets all previous state and starts a fresh session.

## `Inflate_Init`

```ada
Zlib.Inflate_Init (Filter, Header => Zlib.Zlib_Header);
```

Effects:

- opens the filter;
- records the selected wrapper mode;
- resets bitstream, output-window, Deflate, wrapper, and checksum state;
- clears previous failure status.

## `Translate`

`Translate` feeds input and writes decoded output into a caller-supplied output
buffer.

It always initializes `In_Last` and `Out_Last` before raising any exception.
It consumes as much input as useful, writes at most `Out_Data'Length` bytes, and
may return with no progress when it needs more input or more output capacity.

With `Flush => No_Flush`, missing additional input is not an error. With
`Flush => Finish`, the call must reach wrapper-validated stream completion or
raise `Zlib_Error`.

`Translate` raises:

- `Status_Error` for lifecycle misuse, such as use before `Inflate_Init` or
  after `Close`;
- `Zlib_Error` for malformed headers, invalid stored-block lengths, invalid
  Huffman trees/codes, invalid LZ77 distances, invalid checksums, invalid
  block types, invalid raw Deflate payloads, or truncation under `Finish`.

## `Flush`

`Flush` drains pending decoded output without adding new input.

- `Flush => No_Flush`: returns normally when no output is pending.
- `Flush => Finish`: requires `Stream_End = True`; otherwise it marks the
  filter failed and raises `Zlib_Error`.

`Flush` also initializes `Out_Last` before any exception.

## `Stream_End`

`Stream_End` returns `True` only after all required stream-end conditions have
been satisfied.

For zlib streams:

- the Deflate final block has ended;
- the Adler-32 footer has been fully read;
- the computed Adler-32 matches the footer.

For gzip streams:

- the Deflate final block for the active member has ended;
- the CRC32 trailer has been fully read and validated;
- the ISIZE trailer has been fully read and validated;
- in explicit multi-member mode, every concatenated member has completed the same validation.

For raw Deflate streams:

- the Deflate final block has ended;
- all pending decoded output has been drained.

Seeing the Deflate end-of-block symbol alone is not enough for wrapped streams,
and `Stream_End` is not true for any mode while decoded output remains pending.

## `Close`

`Close` releases/reset owned internal state.

| Call | Result |
| --- | --- |
| `Close` before init, `Ignore_Error = False` | raises `Status_Error` |
| `Close` before init, `Ignore_Error = True` | no-op |
| `Close` after incomplete open stream, `Ignore_Error = False` | clears state and raises `Zlib_Error` |
| `Close` after incomplete open stream, `Ignore_Error = True` | closes silently |
| `Close` after Failed state, `Ignore_Error = False` | clears state and raises `Zlib_Error` |
| `Close` after Failed state, `Ignore_Error = True` | closes silently |
| `Close` after `Stream_End` | closes normally |

`Close (Ignore_Error => True)` is appropriate in exception cleanup paths.

## Failed-state behavior

After `Zlib_Error`, the filter enters Failed state.

- `Is_Open` returns `True`.
- Further `Translate` calls raise `Zlib_Error`.
- Further `Flush` calls raise `Zlib_Error`.
- `Close (Ignore_Error => True)` closes silently.
- `Close (Ignore_Error => False)` clears state and raises `Zlib_Error`.

## `In_Last` and `Out_Last`

Ada stream arrays may have arbitrary bounds. The API uses this convention:

- for non-null input, `In_Last` is the last consumed index;
- if no input was consumed, `In_Last = In_Data'First - 1`;
- for null input arrays, `In_Last = In_Data'First`;
- for non-null output, `Out_Last` is the last written index;
- if no output was written, `Out_Last = Out_Data'First - 1`;
- for null output arrays, `Out_Last = Out_Data'First`.

With a null output buffer and `No_Flush`, `Translate` and `Flush` return after
lifecycle validation without consuming input or decoding additional bytes. With
a null output buffer and `Finish`, the completion check still applies.

## zlib vs gzip header behavior

`Default` waits until two prefix bytes are available, then selects gzip for
`1F 8B`, zlib for a syntactically valid zlib CMF/FLG pair, and raw Deflate
otherwise. The selected wrapper stays fixed for the life of that filter.

`Zlib_Header` parses a zlib wrapper: CMF/FLG header, Deflate payload, and
Adler-32 trailer.

`GZip` parses a gzip wrapper: gzip header, optional FEXTRA/FNAME/FCOMMENT/FHCRC
fields, Deflate payload, and CRC32/ISIZE trailer.

The gzip implementation accepts concatenated members by default. Extra bytes
after the first completed member are rejected only when
`GZip_Mode => Single_Member` is selected.

## One-shot bridge

The public one-shot `Inflate` function uses the same streaming engine
internally. It maps streaming `Zlib_Error` failures to deterministic
`Status_Code` values and preserves the status-code based one-shot contract.

## Conformance notes

The streaming API is covered by a chunk matrix using input chunk sizes `1`, `2`,
`3`, `5`, and full input, and output buffer sizes `1`, `2`, `7`, and full
expected output. `In_Last` and `Out_Last` must always remain inside their
respective buffers or use the documented no-consumption/no-output marker.

`Stream_End` becomes true only after the active wrapper has been fully validated:
Adler-32 for zlib, CRC32/ISIZE for gzip, and Deflate final-block completion for
raw Deflate. `Close` succeeds after valid `Stream_End`. Malformed or truncated
input raises `Zlib_Error`; lifecycle misuse raises `Status_Error`. After a
failure, `Close (Ignore_Error => True)` is valid cleanup.

## Streaming gzip member boundaries

`Inflate_Init (Filter, Header => GZip)` and detected gzip streams from
`Inflate_Init (Filter, Header => Default)` default to
`GZip_Mode => Multi_Member`. A validated member boundary is not necessarily
`Stream_End`: the decoder resets its per-member gzip and Deflate state and
continues when buffered input or caller input contains the next member.
`Stream_End` becomes true only after `Finish` confirms that the logical
concatenated gzip stream is complete and all pending output has been drained.

`GZip_Mode => Single_Member` is the strict override. In this mode a gzip stream
is complete after exactly one validated member; extra input supplied with
`Flush => Finish` is rejected.

In `Multi_Member` mode, completing one member under `No_Flush` returns control
to the caller and does not imply `Stream_End`. A later `Translate` call may
provide the next member. A later `Flush (Finish)` finalizes the logical gzip
stream when no next-member bytes are pending.

## Streaming inflate dictionaries

A preset dictionary must be supplied after `Inflate_Init` and before Deflate
payload decoding starts:

```ada
Inflate_Init (Filter, Header => Zlib_Header);
Inflate_Set_Dictionary (Filter, Dictionary);
Translate (...);
```

Only the last 32 KiB of the dictionary seeds LZ77 history. Dictionary bytes are
history only and are never emitted as output. If the zlib header does not set
`FDICT`, any proactively supplied dictionary is ignored for that stream.

## Streaming file APIs

File-to-file Deflate, gzip and Inflate helpers stage output beside the
destination. They replace it only on success. Gzip header metadata and
multiple gzip members use the same bounded buffers. The following
helpers also expose explicit streaming modes.

```ada
Inflate_File_Streaming
Inflate_File_With_Dictionary_Streaming
Deflate_File_Streaming
Deflate_File_With_Dictionary_Streaming
GZip_File_Streaming
Deflate_Raw_File_Streaming
```

The one-shot convenience file APIs remain available. The `*_File_Streaming` APIs open input and output files, process fixed-size internal chunks, preserve binary data including NUL and high-byte values, and close files on both success and failure. They support the same wrapper separation used elsewhere: zlib, gzip, and raw Deflate are selected explicitly where applicable.

Dictionary-aware zlib file streaming is available through `Inflate_File_With_Dictionary_Streaming` and `Deflate_File_With_Dictionary_Streaming`. These helpers are zlib-header-only because gzip and raw Deflate do not use the zlib FDICT wrapper mechanism.
