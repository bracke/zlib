# Public API

The root package `Zlib` is the public API entry point. Implementation
child packages are internal details and are not part of the consumer contract.

## Standalone LZMA

`LZMA_Alone_Compress (Input, Status)` returns a complete legacy `.lzma` image.
Its 13-byte header carries properties 0x5D, a 65,536-byte dictionary and the
known little-endian 64-bit input length. There is no end marker or checksum.
Empty input still produces a stream. On allocation failure the result is
empty and the status is `Insufficient_Memory`. Check the status before
decoding with `LZMA_Alone` or `LZMA_Alone_Decompress_Stream`. Both decoders
also accept streams terminated by an end marker.

`LZMA_Alone_Compress_Stream (Read, Write, Status)` uses the same properties
with eight 0xFF size bytes and a final LZMA end marker. Read fills the supplied
slice and returns a count, with zero at EOF. Excess counts give `Input_File_Error`.
Write consumes each nonempty slice synchronously. A `Storage_Error` gives
`Insufficient_Memory`. Other callback exceptions propagate. Discard partial
output on any failure. The [example](../examples/lzma_alone_roundtrip.adb)
exercises both paths.

## Callback codecs

For LZ4, Brotli, BZip2 and XZ stream decoding, a read count larger than the supplied
slice returns `Input_File_Error`. The LZ4 delivery count excludes a block rejected
for exceeding the declared frame size.

`Compress_Stream (Format, Read, Write, Status, Workers => 1)` accepts
`LZ4_Frame`, `Brotli_Stream`, `XZ_Stream` or `BZip2_Stream`. Supply a prefix of
the requested byte array in `Read` and return its count. Zero signals EOF.
`Write` must consume each output slice before returning. Both callbacks
run on the calling task. Use `Compress_File (Format, Input_Path, Output_Path,
Max_Input_Bytes, Status, Workers => 1)` for staged file output.

Use `Process_Stream (Format, Encoding, Read, Consumer, Limits, Usage, Status)`
for a budgeted callback operation. Set Encoding to True for compression.
`Codec_Limits` bounds input, output and reserved memory in bytes. The cumulative
input and output limits are 64-bit for all four codecs. Individual callback
slices and the XZ block and index limits use Natural. Set both
XZ block and index caps for a tight decoder budget. The reservation includes
all workers and uses the configured maximum sizes before reading. An
overrun returns `Insufficient_Memory`. At an exact input limit the reader
can be asked for one byte to distinguish more data from EOF.
`Codec_Usage` reports accepted and delivered bytes, peak reserved bytes
and the outstanding reservation, zero on return. A true `Cancel` predicate
stops at a callback boundary with `Cancelled`. Start another call to reset.

`Deflate_Raw_Stream` takes Read and Write callbacks, Status, optional
Workers, Mode, Max_Memory_Bytes and Cancel. Reserve 8 MiB per configured
worker. The caller task polls cancellation before reading or writing. Jobs inherit the preceding 32 KiB and use byte-aligned
flush boundaries. Only the last job finishes the raw stream.

By default the compressor batches 64 KiB of input per worker. Up to 16 workers encode
independent LZ4 blocks, XZ blocks or BZip2 blocks in parallel. BZip2 combines
block checksums and writes one stream.
The XZ writer emits one stream with a final index. For `Compress_Stream`,
`Compress_File` and encoding with `Process_Stream`, set `XZ_Settings` to an
`XZ_Options` record. Set `XZ_Block_Bytes` from 1 to 268,435,456 to change
the independent block size. The writer still reads at most 64 KiB per call. Batches of 4 KiB
of index records spill to a temporary file. The payload streams directly
to the consumer. Temporary storage failures return `Output_File_Error`.
Brotli uses one bit stream with literal contexts, backward copies, static
dictionary words and uncompressed fallback. The encoder searches dictionary
entries with matching prefixes and suffixes, including ASCII initial and
whole-word capitalization. Set
`Brotli_Window` from 10 through 24 on array, stream or file calls. The default
is 16. The match finder uses the selected window (2**log minus 16 bytes). LZ4 emits independent blocks
with block checksums and stores incompressible blocks directly. Pass
`Options` of type `LZ4_Options` to the array, stream or file compressor
to link blocks, disable block checksums, enable a content checksum or supply
the exact content size. A size mismatch yields `Input_File_Error`. The
default size sentinel `Interfaces.Unsigned_64'Last` omits the field.
Linked blocks use one worker. Other formats ignore these options.

For LZ4, pass `Preset => Bytes, Dictionary_ID => ID` to both ends of a
transfer. This works with `LZ4_Compress`, `LZ4`, `Compress_Stream`,
`Process_Stream`, `Compress_File`, `LZ4_Decompress_Stream` and
`LZ4_File_To_Consumer`. The ID is an application-defined unsigned 32-bit
number. A nonempty preset writes the ID even when it is zero. A missing
preset or mismatched ID returns `Unsupported_Preset_Dictionary`. For
externally agreed history on a frame without an ID, supply a preset with
ID zero. Independent blocks restart from the last 65,535 preset bytes.
Linked blocks carry history forward. Enable content checksums to detect a
wrong dictionary with the same ID. Other codecs reject LZ4 presets.
`LZ4_Compress` and `Brotli_Compress` take an input array and an output status.

`ZIP_Member_Decompress_Stream` decodes the BZip2, LZMA, Zstandard or PPMd8
content of one ZIP member with bounded memory. Use it when the caller reads
the ZIP container itself. Pass the method, flags and uncompressed size from
the directory, decrypt the content first and check the CRC-32 afterwards.
An LZMA member without an end marker stops at a declared size that is too
small, and only the CRC-32 shows that error.

`LZ4_Decompress_Stream`, `Brotli_Decompress_Stream`, `BZip2_Decompress_Stream`,
`LZMA_Alone_Decompress_Stream` and `XZ_Decompress_Stream` take `Read, Consumer, Max_Output_Bytes, Decoded_Size,
Status`. Each consumer receives bytes and a Boolean `Continue`. Clearing it
stops processing successfully without validating the unread remainder.
A later trailer, index or checksum error may follow delivered bytes.
Wait for final success before publishing output. Brotli keeps a window of
history. LZMA-alone grows a history ring up to the smaller of the output
bound and the effective dictionary size. Its optional `Max_Window_Bytes`
rejects a larger required ring before decoding. LZ4 and BZip2 retain block data. XZ retains
a compressed LZMA2 chunk, dictionary history, filter state and index records.
Output can precede even the current block checksum. Its optional `Max_Block_Bytes` and
`Max_Index_Bytes` cap decoded block size and index bytes respectively.
The decoder checks a declared output size against the block and remaining
output limits before decoding the payload. The per-stream index limit
includes the indicator, record count, records, padding and CRC32. Even an
empty stream needs eight index bytes. Records are checked against the
incoming index without buffering a second copy.

With `Workers > 1`, `XZ_Decompress_Stream` and XZ decoding in `Process_Stream`
stage a batch of complete blocks. The caller reads ahead and delivers
verified blocks in order. A later index or footer can still fail. Parallel
staging limits packed bytes per block to twice the smaller of the total
and block output caps plus 64 KiB, capped at Natural'Last. Use one worker
for incremental delivery or unusually large packed blocks.
Set `Max_Memory_Bytes` together with both caps as described in
[codec resources](CODEC_RESOURCES.md). The optional `Cancel` predicate
runs on the caller. A running batch joins before cancellation returns.

`XZ (Input, Max_Output_Bytes, Status)` also limits concatenated streams.
`BZip2_File_To_Consumer` and `XZ_File_To_Consumer` accept an output limit
after the input limit. `XZ_LZMA2 (Input, Filters, Check, Status)` accepts
up to three prefilters from `XZ_Filter_Kind`. Set `Start_Offset` to the
32-bit address of the first byte for branch filters. The default is zero.
x86 accepts any address. Thumb and RISC-V require two-byte alignment, IA64 requires
16-byte alignment and the other supported branch filters require four-byte
alignment. Delta uses a zero offset and a distance from 1 to 256.
An invalid offset returns `Unsupported_Method`. Omit Filters for plain LZMA2. Checks are
`XZ_None`, `XZ_CRC32` (default), `XZ_CRC64` and `XZ_SHA256`.
See [compressed TAR adapters](../tar_streams/README.md) for use with Tarlib.

### XZ encoding and indexed reads

`XZ_LZMA2 (Input, Workspace, Status, Options, Filters, Check)` compresses a single
block. Declare one `XZ_Workspace` per concurrent encoder. The first call
allocates match tables and model storage. Later calls reuse or grow them.
Each call resets history and probabilities. Scope exit releases the storage.
For a large single block pass `Workers` to the workspace overload. Each
worker encodes a contiguous portion using preceding dictionary bytes and
its own models. The writer merges the chunks in order under one block check.
The width is capped at one worker per 64 KiB of input, rounded up. The workspace
retains a set of match tables and models per worker for later calls.
Each parallel call stages compressed results until ordered assembly.

`XZ_Optimize` measures levels 1, 3, 5 and 7 on the first 64 KiB of a nonempty
sample. Trials include unfiltered input, Delta, branch filters and combinations.
Budget covers trial scratch and compressed output. The smallest result meeting
Target_Bytes_Per_Second wins. If none meets it the fastest trial wins.
Check Status before passing Options, Tuning and
`Chain.Filters (1 .. Chain.Filter_Count)` to the workspace overload. For push
encoding repeat the measurement on representative samples between blocks
and apply the settings with `XZ_Set_Tuning` and `XZ_Set_Filters`. Measured_Rate
is a sample estimate and can vary with CPU load. Set `Exhaustive => True`
to try all 585 ordered filter-kind chains of length zero through three,
including repeated kinds. This search uses zero branch origins and Delta
distance one. Both search modes also rank Delta distances up to 256 by
residual size over a common suffix and measure the winner alongside
distances 1–4. Branch trials include zero, 4 KiB, 4 MiB and the negated
sample size rounded to a 16-byte boundary. The encoded sizes include the
extra bytes needed to signal a nonzero offset.
It can take substantially longer than a single encode.

For automatic adjustment during framed push encoding, pass a positive
`Target_Rate` in bytes per second to `XZ_Start`. The encoder samples the
first nonempty block and repeats every Trial_Interval blocks (default 16).
It adjusts the per-worker target from actual encoding times, excluding
callbacks. Trial_Budget covers the trial workspace and output. It does
not limit the active workers. Exhaustive search is optional. Start without
explicit filters. Calling `XZ_Set_Tuning` or `XZ_Set_Filters` takes manual
control for the rest of the session. With `Adaptive_Workers => True`, a
positive target starts the prepared pool at a batch width of one. After
each batch the width can grow or shrink by one up to Workers. Query
`XZ_Active_Workers` before finish. All tasks remain reserved. Explicit
settings restore the original width.

After success, `XZ_Last_Block (Workspace)` reports literal, normal match,
repeated match and short repetition counts. Stored chunks contribute only
to Stored_Bytes. Matched_Bytes includes every kind of match. Ratio is framed
size divided by plain size, or zero for empty input. `XZ_Analyze_Block`
performs a second encode with prefilters disabled. Subtract Encoded_Bytes
from Unfiltered_Bytes to measure savings including framing.

`XZ_Options.Level` ranges from 1 to 9 and defaults to 3. Level 1 indexes
token starts. Higher levels index the entire match and search progressively
longer hash chains. Levels 4–6 compare short matches with the next
position. Levels 7–9 price literal, repeat and match paths over 64, 96 or
128 bytes and take long matches directly. All levels track four repeat
distances. These settings are specific to this library. A higher level can
cost more time without reducing the output. `Dictionary_Log` ranges from
12 to 30 and defaults to 16. The dictionary has `2 ** Dictionary_Log` bytes,
up to 1 GiB. Encoder blocks can be up to 512 MiB. Check the 64-bit size
query before converting to an array bound. Large workspaces can exceed
the maximum size of a single Ada byte array.
Dictionary history spans compressed and stored chunks inside a block.
Each independent block starts fresh. A dictionary larger than the block
cannot extend the match distance beyond the available data.

`XZ (Input, Max_Output_Bytes, Status, Workers)` checks the combined decoded
size before allocating the result and decodes all blocks in batches of up
to 16 workers. `XZ_Read_Range (Input, Offset, Length, Status, Workers,
Max_Block_Bytes)` reads exactly Length bytes at a zero-based decoded offset.
It defaults to one worker and a 64 MiB limit per selected block. The input
must contain the entire compressed image. Both calls support concatenated
streams and four-byte padding. Each call scans the indexes afresh.

For a file, use `XZ_Read_File_Range (Path, Offset, Length, Status)`. To
read repeatedly, declare a limited `XZ_Seek_Index` and call
`XZ_Open_Index (Index, Path, Status, Max_Memory_Bytes)` once. Check for
`Ok` before using `XZ_Indexed_Size (Index)` and
`XZ_Read_Indexed (Index, Offset, Length, Status, Workers)`. The reader
uses a binary search and reuses per-worker history. Each read must fit
the open-time budget including index storage and the result. Keep the
file unchanged. Shared reads, shared batches and background prefetch may overlap. Reopening
releases previous state even if the new open fails. `XZ_Close_Index` is
idempotent and scope exit closes the file automatically. Closed indexes
report zero size and reads return `Invalid_Header`. A polling `Cancel`
predicate can interrupt indexing or stop between batches. A cancelled
read returns an empty result and leaves an open index available for reuse.

The array overload of `XZ_Open_Index` owns a snapshot of the supplied
image. Include its size in the memory budget. The `Read_At` overload takes a
stable remote object and its size. Reads use zero-based offsets. Return the
number of bytes copied into the slice. Short reads are retried and zero is
an input error. Calls are serialized and may run on worker tasks.

All three overloads accept `Storage` with one-based block and stream tables.
Keep both tables alive and exclusive until close. Insufficient capacity fails
with `Insufficient_Memory`. Omit both to let the library grow them.
`XZ_Open_Disk_Index` scans a file into a temporary directory of 40-byte
records. It keeps stream descriptors in memory, reads individual block
records on demand and deletes the temporary file on close. The Read_At
overload does the same for remote sources.

For a reusable disk index set `Disk_Backed => True` on both `XZ_Save_Index`
and `XZ_Load_Index`. Version 4 stores absolute block offsets and lengths.
Version 4 opening checks the sidecar sequentially and retains only stream descriptors.
Random reads seek to the selected 40-byte records in the original sidecar.
Keep both files unchanged and available through close. By default loading
also checks the SHA-256 of the entire local or remote source. Trusted loading
skips source reads and requires a separately established immutable version.

For lazy validation, save with both `Disk_Backed => True` and `Paged => True`.
Load with `Disk_Backed => True`. Version 5 checks stream descriptors and
the fingerprint field at open and checks the CRC32 of each accessed page
of up to 64 block rows. A damaged page can therefore be detected during
a later lookup. Binary searches may touch pages outside the requested
range. Default opening still hashes the entire source. Trusted opening
requires a separately established binding to the same immutable source.

By default `XZ_Save_Index` stages a version 3 binary sidecar. Use a distinct path.
For file sources, saving an index or building checkpoints over the source returns
`Invalid_Header` and preserves the source. When using callbacks, keep the metadata
destination separate from the object supplying the compressed bytes.
Saving and default v3 loading each read the full source for SHA-256.
A changed payload with unchanged metadata returns `Invalid_Checksum`.
Older sidecars have no source fingerprint.
`XZ_Load_Index (Index, Path, Sidecar, Status)` reserves exact table sizes and
validates stream offsets, padding, checks and block sizes against a fresh
metadata scan. It rejects mismatched directories. Matching metadata alone
does not authenticate payloads.

The remote overload takes the same Read_At callback and object size as
`XZ_Open_Index`. Both overloads accept `Trusted => True` for version 2 through 4
sidecars saved against a known immutable source. That mode checks the
sidecar CRC32, record counts, offsets and total source size without reading
source metadata or recomputing the fingerprint. Bind the sidecar to an immutable object version yourself.
Replacing the source with a different object of equal size can go undetected.
Version 1 sidecars require the default scan. Selected blocks are still checked.

By default, range reads validate stream headers, indexes and footers, then decompress
and verify each overlapping block in full. Corruption in a skipped block
can go undetected. A zero-length range at EOF is valid. An out-of-bounds
range gives `Invalid_Header`. A selected block over the limit gives
`Insufficient_Memory`. On failure the result is empty. See the
[example](../examples/codec_writers.adb) and [measurements](BENCHMARKS.md#xz-encoder-and-indexed-decoder).

#### Reading multiple ranges

`XZ_Read_Into (Index, Offset, Output, Written, Status)` requests exactly
`Output'Length` bytes. Check for `Ok` before using the buffer. With
`XZ_Read_Ranges`, pass an array of 64-bit offset and length pairs and a
consumer. All intervals are validated before delivery. A block shared by
several requests is decoded once. The consumer sees the original request
subscript, absolute decoded offset, bytes and a continuation flag. Delivery
follows file order, then request order within each block. Copy any data
needed beyond the callback. Clearing Continue ends the operation with
`Ok`. Earlier verified slices remain delivered if a later block fails.

`XZ_Set_Cache (Index, Bytes)` clears the cache and sets its byte limit.
Zero disables caching, the default. Direct-buffer, batch and indexed reads
share up to 16 verified blocks across worker counts. Select `FIFO` (default)
or `Least_Recently_Used`. Optional caller-owned `Storage` is divided into
`Slots` equal slices. Larger blocks bypass the cache. Keep that buffer
exclusive until reconfiguration or close. The index budget takes precedence.
`XZ_Prefetch` warms the cache with consecutive one-based block numbers.
It verifies cache misses and reports errors just like an explicit read.
Pass `Workers` to process independent misses in parallel. Range callbacks
remain ordered on the caller task. The reader reduces batch width under
memory pressure.
`XZ_Verify_Block` bypasses the cache and checks even an empty block.

For concurrent reads declare an aliased index and use `XZ_Read_Shared` with
a separate output buffer per caller. Declare an `XZ_Prefetch_Request` with
`Index'Access`. Enable caching, call its Start entry with a first block and
count, then call Wait to collect the status before starting another request.
Pass a thread-safe Cancel predicate to Start and keep it valid through Wait.
An interrupted request reports `Cancelled`. Set `Read_Ahead` on
`XZ_Read_Shared` to warm additional blocks synchronously after a successful
read. Use `Read_Ahead => XZ_Auto_Read_Ahead` for a window that grows
by one block per contiguous read up to the cache slot count and resets
on seeks. Speculative failures leave the requested result intact. Set
`Shared => True` in each concurrent `XZ_Read_Ranges` call.
The index serializes source access and cache updates. Decoders can overlap
within the combined memory budget. Remote callbacks can run on worker tasks
and must not reenter the index. Finish all requests before other operations,
including cache changes, inspection and close. See [codec_writers](../examples/codec_writers.adb).

`XZ_Index_Usage` reports cumulative input and output, decoded blocks, worker
batches, cache hits and the peak payload buffer capacity for range visits.
A reopened index starts with an empty cache and counters.

#### Encoder tuning

The workspace overload, `Compress_Stream`, `Compress_File`, `XZ_LZMA2_File`
and `Process_Stream` accept `Tuning`, `Filters` and `Check`. Stream and file
writers apply the same check to every block. Each block starts the supplied
filter chain at its configured offsets. Up to three prefilters can precede
LZMA2. With no explicit chain, `Auto_Filter => True` samples up to 8 KiB per
block. It recognizes little-endian ELF machine IDs for x86, ARM and ARM64,
PE and Mach-O binaries, relative x86 calls and jumps, PCM WAVE, uncompressed
24/32-bit BMP and small numeric differences at selected strides up to 256. The heuristic can increase the output size.

```ada
Zlib.Compress_File
  (Zlib.XZ_Stream, Source, Target, Max_Input_Bytes, Status,
   Workers => 2, XZ_Settings => (Level => 9, Dictionary_Log => 25),
   XZ_Block_Bytes => 33_554_432, Check => Zlib.XZ_CRC64,
   Tuning => (Finder => Zlib.Binary_Tree, Auto_Filter => True, others => <>));
```

Check `Status` before using the target. For tight memory limits use
`Process_Stream` and its [preflight reservation](CODEC_RESOURCES.md).

| XZ_Tuning field | Default | Meaning |
|---|---:|---|
| LC | 3 | High bits of the previous byte used for literal coding |
| LP | 0 | Low position bits used for literal coding |
| PB | 2 | Low position bits used for match and length coding |
| Finder | Hash_Chain | Binary_Tree uses two child links per position and longer lookahead |
| Nice_Length | 128 | Stop searching after a sufficiently long new match, 3–273 bytes |
| Search_Depth | 0 | Zero selects 2 raised to level minus one, or specify 1–4096 candidates |
| Auto_Filter | False | Select a prefilter per block when the explicit chain is empty |

LC, LP and PB each range from 0 to 4. LC plus LP must be at most 4.
The tree parser at levels 7–9 compares paths over 128, 192 and 256 bytes,
respectively. It prices matches shorter than Nice_Length before choosing
the next path. The default hash chain uses the shorter horizons above.

`Hash_Chain_4` and `Binary_Tree_4` hash four bytes. Tree and four-byte
searches keep multiple improving candidates so the parser can price shorter
matches at closer distances. `Adaptive` samples up to 8 KiB per block to
choose a finder and limit search on high-entropy input. Filter selection
is independent. Pass `Store_Sizes => True` to the workspace, stream, file or
push writer to include compressed and decoded sizes in each block header.

#### Profiles and parsing

The workspace writer, file and callback encoders, `Process_Stream` and
push encoder accept `Profile`. Its default keeps the existing settings.
`XZ_Select_Settings` exposes the choices for a supplied sample.

| Goal | Search policy |
|---|---|
| `Manual` | Keep the requested level and finder |
| `Favor_Speed` | Four-byte chains at level 1, 3 or 4 |
| `Favor_Ratio` | Binary trees at level 5, 7 or 9 |
| `Extreme` | Full-chunk parsing with depth 512 |
| `Extreme_Max` | Full-chunk parsing with depth 4096 |

`Full_Optimal` prices paths across each complete 64 KiB coding chunk.
The parser keeps the cheapest path to each position using a fixed snapshot
of the current prices. This increases CPU and memory use and cannot guarantee
the smallest possible file. Native word comparisons and leading or trailing
zero counts speed up long match comparisons on supported targets.

Set `Adaptive_Properties` to choose LC, LP and PB from text density,
alphabet size and repeats at power-of-two strides. `Adaptive_Blocks`
lets streaming writers sample the first 8 KiB and shorten blocks up to the
configured maximum. `XZ_Select_Block` exposes the boundary decision.
For a conservative fixed-block output bound use the smaller of the configured
maximum and 64 KiB. Manual flushes can add overhead.

A nonzero `Dictionary_Bytes` overrides `Dictionary_Log`. The match finder
limits distances to the requested size with a 4 KiB minimum. The header uses
the next representable XZ size, including intermediate sizes such as 96 KiB.
The match table uses the enclosing power of two. Apply dictionary ceilings
to the advertised size.

#### Memory planning

`XZ_Compress_Bound (Input_Bytes, Block_Bytes)` returns a conservative 64-bit
capacity for fixed block boundaries. Extra manual flushes can add overhead.
`XZ_Plan_Encoding (Budget, Plan, Status, Options, Block_Bytes, Workers, Finder, Profile)`
shrinks the block if needed, caps the dictionary and selects up to the
requested number of workers. On `Ok`, pass `Plan.Settings`, `Plan.Block_Bytes`
and `Plan.Workers` to `Process_Stream` with the same profile and manual finder.
The plan reports the workspace reservation and separate arena requirement.
It selects the profile's finder and rounds a custom dictionary up to the
enclosing power of two for storage. Keep the requested byte count in Profile
so the encoder writes the correct dictionary property. For callback
decoding, use `XZ_Decode_Memory (Block_Bytes, Index_Bytes, Workers)`.
`XZ_Plan_Decoding` selects the largest affordable worker count up to the
request and returns the reservation. `XZ_Decode_Stream_64` applies this
selection automatically. The existing `XZ_Decompress_Stream` requires
the entire requested batch to fit. `XZ_File_To_Consumer_64` accepts
64-bit input and output limits. Use `Compress_File` and `Process_Stream`
for 64-bit encoding limits. Individual buffers and block limits must still
fit their declared Ada subtypes. Use `Max_Dictionary_Bytes` on wide decode,
verification and decoding sessions to reject oversized advertised dictionaries.
See [resource limits](CODEC_RESOURCES.md).

#### Raw streams and caller-owned storage

`LZMA2_Raw_Compress (Input, Status, Options, Tuning)` writes chunks and a
zero terminator. `LZMA2_Raw_Decompress (Input, Max_Output_Bytes, Status,
Dictionary_Log)` requires that terminator at the end of the input. Supply
the same dictionary log (default 16). Raw LZMA2 carries neither the XZ
integrity check nor prefilter or dictionary metadata. Automatic filtering
is rejected here. Standalone .lzma files use a different header and codec.

Use `XZ_Arena_Size (Encoding, Input'Length, Options, Tuning.Finder)` for the
required scratch bytes. The result is 64-bit. Check that it fits before
converting to an array bound. Allocate the arena off the task stack.
Pass disjoint input, output and arena arrays to `XZ_Code_Into`. This path
supports raw LZMA2 with `Raw => True` or XZ with all four checks.
For XZ encoding set `Block_Bytes` to split large inputs. Size the arena
for the largest plain block and set `Filtered => True` in the size query
for explicit filters or automatic selection. Raw encoding needs the full
input length. XZ decoding reads the dictionary and filters from the headers
and accepts multiple blocks, optional sizes, padding and concatenation.

`Written` counts bytes starting at `Output'First`. On failure it is zero
and the buffers can contain partial data. Insufficient scratch or output
space returns `Insufficient_Memory`. No address is retained between calls.
The caller can reuse both buffers immediately.

#### Prepared parallel batches

Call `XZ_Prepare (Pool, Workers, Status)` once. Each `XZ_Run_Batch` job is
an independent image. Concatenate inputs in job order. Provide disjoint
output and arena arrays sized to the sum of Output_Capacity values and the
sum of the corresponding `XZ_Arena_Size` results. Match the options, finder
and automatic filter setting. Each output starts after the preceding
capacities, including unused space. Check overall success before taking
Written bytes from each slice. Batches reuse the tasks without heap allocation.
Use one caller per pool. `XZ_Release` or scope exit shuts the workers down.

Use `XZ_Parallel_Stream` with the prepared pool. For explicit encoder Filters
set `Filtered => True` in the size query. A positive Blocks_Per_Stream starts
a new stream after that many blocks when more input is available. Zero
writes one stream.
Allocate the arena using `XZ_Parallel_Size` with the same direction, pool
width, block size, index cap and settings. The caller task reads and writes
in order. Return a zero read count at EOF. Workers use disjoint slices and
reuse them on each batch without heap allocation. Decode accepts concatenated streams
and four-byte padding groups. A block exceeding the plain or packed staging
capacity returns `Insufficient_Memory`. Check the final status before
committing output. A later index or footer failure can follow delivered blocks.

For parallel restart, supply a Checkpoint callback. It receives cumulative
input and output byte counts, direction and completed stream count after
each stream has drained. Set Continue to False to pause with `Cancelled`.
Seek the input to Input_Bytes and the output to Output_Bytes, discarding
any later output. The reader can have fetched part of the next stream.
Pass the saved `XZ_Parallel_Checkpoint` as Resume with the original total
output limit. A different prepared pool may take over. Choose a positive
Blocks_Per_Stream to create restart points within a parallel encode.
For a pause inside a block, supply an absolute input byte count in `Pause_At`
and a separate `Checkpoint_Data` buffer of `XZ_Parallel_Checkpoint_Size`
bytes. The callback receives `Partial => True` after earlier jobs drain.
Clear Continue and keep the buffer private. Resume with the same settings,
buffer and recorded positions. The decoder replays the saved block prefix
internally. Choose a position in block data, outside stream headers and trailers.

For prepared raw LZMA2, pass `Raw => True` and omit filters, stream
splitting and checkpoints. Encoding resets history for each worker block
and writes one terminator. On decode every group from one dictionary reset
to the next must fit in a worker's plain and packed slices.

For validation before delivery, `XZ_Verified_Stream` spools decoded bytes
to a temporary file up to Max_Temporary_Bytes. No output callback runs if
stream validation or the size limit fails. Cancellation during replay can
leave a verified prefix with the receiver. The scratch file is closed on exit.

`XZ_Verified_Into` uses caller storage without codec allocations. Provide
a disjoint Temporary buffer large enough for all decoded bytes and an Arena
sized by `XZ_Filter_Size (False, Block_Bytes, Max_Index_Bytes, Options,
Early_Output => True)`. Choose Options.Dictionary_Log to cover the required
history. The receiver runs once for nonempty verified output. Temporary
can contain provisional bytes after a failure. Discard those bytes.

#### Resumable buffers

Initialize an `XZ_Filter_State` with `XZ_Filter_Start`. Use the same
settings with `XZ_Filter_Size` to allocate a disjoint arena off the task
stack. Pass it unchanged to every `XZ_Step` until completion. Each call
returns counts relative to the supplied slices. Advance input by Consumed,
process the first Written output bytes and handle the result.

| Result | Next action |
|---|---|
| `Need_Input` | Supply more compressed or plain data |
| `Need_Output` | Supply more output space and resubmit the unconsumed input tail |
| `Stream_Done` | All streams ended cleanly and pending output has drained |
| `Step_Error` | Check Status and restart before reuse |

Set `Finish => True` on the final fragment and keep it set while draining.
An empty output slice is allowed. XZ decoding stages one LZMA2 chunk at a
time and by default withholds each decoded block until its check passes. Concatenation
and padding are accepted. Set `Raw => True` on both sides for terminated
raw LZMA2 with matching dictionary logs and chunk-level delivery.
Supply external history as Preset on the first `XZ_Step` or
`XZ_Decode_Step` only. Pass its length as Preset_Bytes to `XZ_Filter_Size`.
For one-shot raw buffers match Preset_Bytes in `XZ_Arena_Size` to Preset
in `XZ_Code_Into`. A reset discards the seed.

For XZ decoding set `Early_Output => True` in both the size query and
initialization to deliver chunks before the block check. These bytes are
provisional. Discard them on failure. Set Options.Dictionary_Log to cover
the smaller of the required dictionary and the configured block limit.
Block, dictionary and output limits still apply. The normal mode retains a
full block so failures can withhold it.

Between successful steps, allocate `XZ_Checkpoint_Size (State)` bytes and
call `XZ_Save_State` with the original arena. Pass the written slice to
`XZ_Restore_State` with a separate arena sized for the same settings.
Resume at the returned cumulative input and output positions. Snapshots
can contain plaintext, dictionary history and probability tables. Version 2
stores fixed-width little-endian fields and enum positions. Restoring rebuilds
alignment and runtime pointers. Use builds with matching version 2 fields and
compatible CryptoLib SHA-256 streaming representations. Regenerate older
snapshots. Use trusted private storage. The CRC detects
accidental changes. Never accept a snapshot from an untrusted source.

`XZ_Build_Checkpoints` writes a private checkpoint file at decoded position
zero and every Spacing bytes. Choose Dictionary_Log to cover the source
dictionary. Version 3 directories compress zero-filled regions of each
version 2 snapshot and store an offset table for direct lookup. Regenerate
older directories. Max_Directory_Bytes limits the resulting file, including
the offset table and footer. The file is committed only after validation.
`XZ_Read_Saved_Range` verifies the source size and SHA-256, the footer and
the selected snapshot CRC, then resumes from the closest preceding snapshot.
The path overload costs one full compressed source read per request.
Keep the source immutable and the checkpoint file private.

Use `Incremental => True` for version 4 directories. Every eighth snapshot
starts a new group. The intervening entries store changed 64-byte groups
of the decoder state, including history and models. For remote generation
supply Source_Read and Source_Size, and use Directory_Write for staged
delivery after validation. Publish only after a successful return.

For repeated or concurrent requests call `XZ_Open_Checkpoints` once. Pass
empty paths for callbacks and specify the corresponding Source_Size or
Directory_Size. The reader hashes the source once, serializes I/O and
optionally caches the last expanded snapshot. Call `XZ_Read_Saved_Range`
with the reader and separate output buffers. Decoders share the memory
budget. Wait for all calls before `XZ_Close_Checkpoints` or reopening.

For partial reads, save decoder checkpoints during a sequential pass. Pick
the latest one whose output position is at or before the desired offset.
`XZ_Read_Checkpoint` uses Read_At to resume from that compressed position
and fills the supplied output slice at the absolute decoded offset.
An early checkpoint can stop inside a block. Treat its output as provisional
until the corresponding block has passed verification.

The XZ encoder accepts `Filters`, `Profile` and `Single_Stream`. Set
`Filtered => True` in the size query for explicit filters. By default each
block has its own stream. `Padding_Bytes` must be a multiple of four.
For an explicit XZ boundary use `End_Stream => True` in place of Finish,
repeat while draining, then begin the next stream after `Stream_Done`.
For managed decoding use `XZ_Decode_Step` with an `XZ_Decoder_Workspace`.
The workspace grows as needed and can serve successive independent decodes.
Use one workspace per active decoder. See the [example](../examples/codec_writers.adb).

#### Push sessions

`XZ_Start` initializes a limited `XZ_Session`. Call `XZ_Update` with
arbitrary fragments and a synchronous output procedure, then `XZ_Finish`.
By default the encoder emits one complete XZ stream per full block. `XZ_Flush` emits
a pending partial block. The resulting streams can be concatenated. Finishing
empty input emits one valid empty stream. For a single final index over
many blocks set `Single_Stream => True` at start. After flushing or at
another block boundary, `XZ_Set_Filters (Session, Filters)` sets the next
chain and disables automatic selection.
At the same boundary `XZ_Set_Tuning` changes the level, dictionary,
search parameters and profile for subsequent blocks. Queued blocks retain
their settings. Parallel sessions retain their workers across updates and
stream boundaries. Pass an `Observe` callback to the XZ encoder for ordered,
one-based block numbers and `XZ_Block_Statistics` after publication. Keep the
callback alive throughout the session.

For parallel processing, set `Workers` to 2 through 16. The session
queues blocks across fragmented updates and calls the consumer on the
caller task in order. Flush and finish drain partial batches. For padded
XZ streams set `Padding_Bytes` to a multiple of four. `XZ_End_Stream` closes
the current stream and leaves the encoder ready for another update. With a single shared index, or on decode,
set `Spill_Threshold` to a positive record byte count to spool index batches
to temporary files. `Max_Index_Bytes` still limits the complete index.
`XZ_Usage` retains transfer totals, blocks, parallel batches, spilled record
bytes and peak input/history capacity after finish.

For raw LZMA2 set `Raw => True` on both sessions and agree on the dictionary
log. Omit prefilters, single-stream framing and size fields. Finish writes
the terminator. Raw workers can encode with an external preset and retained
history by taking the preceding dictionary suffix for each queued block.
The encoder publishes chunks in order with one final terminator. Parallel
raw decode batches independent reset chunks and drains before decoding
dependent chunks with the last worker's state. Use one decoder worker
when supplying a preset. The default `Reset_Dictionary`
starts independent blocks. `Reset_Models` retains dictionary history and
reuses previously signaled properties. `Reset_Models_And_Properties` also
retains history and resends properties on compressed block starts.
The raw decoder delivers each chunk without an integrity check.
Supply the same `Preset` on both raw sessions or both one-shot raw LZMA2
calls. Only the dictionary-sized suffix seeds the initial history. The
preset is external and has no embedded identifier or checksum. A wrong
preset can yield incorrect output. A dictionary reset drops that history.

The XZ decoder consumes one LZMA2 chunk at a time, stages the decoded
block until its check passes and
compares the final index and footer to the observed blocks. It accepts
concatenation and four-byte padding. Earlier blocks may have been published
when a later trailer fails. A decoder flush retains incomplete input.
`Block_Bytes` defaults to 64 KiB and bounds the plain block in either
direction for XZ. `Max_Index_Bytes` defaults to 4 MiB.
`Max_Output_Bytes` limits cumulative output. Call `XZ_Close` to abandon
an operation. See [the push example](../examples/codec_writers.adb).

#### Inspection and recovery

`XZ_Verify` and `XZ_Verify_File` decode every block and validate stream
metadata without delivering output. Supply a 64-bit output limit and use
`Decoded_Size` on success. A stream with no block check provides no payload
checksum.

Long-running XZ calls accept a `Progress` function on the calling task.
It receives cumulative 64-bit input and output byte counts for the call or
push session. Input can include read-ahead. Indexed reads count selected
blocks and requested output. Return False for `Cancelled`. Push operations
close the session and raise `Zlib_Error` on cancellation.

After `XZ_Open_Index`, query `XZ_Stream_Count` and `XZ_Block_Count`.
`XZ_Inspect_Block (Index, Number, Info, Status)` uses one-based block and
stream numbers. It validates the selected header and reports zero-based file
and plain offsets, unpadded and decoded sizes, dictionary bytes, check
type and `Info.Filters (1 .. Info.Filter_Count)`. It does not read the
payload. `XZ_Inspect_Stream` reports the offsets, packed size excluding
padding, padding length, decoded size, check, first block number (zero for
an empty stream) and block count. A closed index reports zero counts.

`XZ_Recover (Input, Max_Output_Bytes, Consumer, Recovered, Status,
Max_Block_Bytes)` scans four-byte boundaries even if the index is lost.
It stages one candidate at a time and calls the consumer with its
zero-based compressed offset and decoded bytes only after verifying a
CRC32, CRC64 or SHA-256 check. By default unchecked blocks are skipped. The default
block limit is 64 MiB. Clearing Continue stops after that block.
`Recovered` counts delivered blocks. A successful salvage can have gaps.
`XZ_Recover_File` scans a path with a rolling buffer and 64-bit offsets.
Keep offsets and use the ordinary decoder when completeness matters.

`XZ_Rebuild_Index` copies verified compressed blocks into a new image and
reconstructs stream headers, indexes and footers. A change of check starts
a new stream. `XZ_Repair_File` rescans a file, recompresses recovered data
with CRC64 and commits staged output only after success.
`XZ_Rebuild_Index_File` instead copies each accepted compressed block
into its own stream with fresh metadata. Both file writers support
`Strict => True`, which requires intact metadata and complete recovery.
The default policy for array and file recovery skips unchecked blocks. `Reject_Unchecked` fails on them
and `Include_Unchecked` explicitly permits data without an integrity check.

For either file writer or `XZ_Recover_File`, pass `Report` to receive
compressed spans, recovered byte offsets, sizes and reasons. An intact
directory gives exact skipped block extents. During fallback scanning,
damaged regions describe unclassified gaps including lost metadata.
Check `Recovered` for the number of blocks accepted. To enumerate errors
with a readable directory, `XZ_Verify_All` bypasses cached blocks, calls
Report for every failed block and returns the first failure and total count.
Set Workers for parallel verification. The optional Detail callback receives
the same ordered failures with the failing stage, covering source reads,
block headers, filter properties, payload, sizes, padding and integrity checks.

Pass Observe to `XZ_Verify_All` or `XZ_Read_Ranges` for one ordered record
per decoded block, including elapsed time, unpadded size, expected and produced
bytes, stage and status. Cache hits skip decoding. Detection_Offset identifies
the observed failure byte, including the first differing check byte.
The Counters record and JSON include literals, new matches, repetitions
(including short repetitions), short repetitions, matched bytes, stored
bytes, dictionary resets, maximum backward distance and peak history.
On success, literals plus stored and matched bytes equal the decoded size.

Use `Preserve_Layout => True` with `XZ_Rebuild_Index_File` to group retained
blocks by source stream and preserve identifiable stream padding. A damaged
directory can leave some original boundaries unknown. When the stream header
is damaged, non-strict recovery with layout preservation or reporting can
reconstruct boundaries using a surviving footer and index. When both
the stream header and index are lost, `XZ_Recover_File` with
`Byte_Scan => True` checks block header CRCs at every byte alignment and
tries supported integrity checks. It can recover intact checked blocks
after insertions or deletions. The normal scan uses four-byte alignment.

`XZ_Recover_Fragments` is an explicit opt-in to unchecked data from an
indexed block. A bounded search after lost framing looks for a dictionary
reset followed by complete chunks ending at the indexed terminator. For
Delta streams with surviving payloads and lengths, the decoder can
rebuild stored controls or infer a missing compressed control from the
indexed size and following chunks. Header repair can restore the size byte,
a flipped bit, a damaged CRC or a simple unfiltered LZMA2 header. It accepts a repair
only after the full block check passes. For other gaps supply Known_Prefix
from the start of the decoded block through the gap. If the necessary
history is unavailable the dependent extent is missing.
BCJ conversion adjusts branch origins. Instructions across gaps can be wrong.
The consumer receives original compressed and absolute decoded offsets.
Report receives available and missing extents in order. Confidence is
`Verified` after a successful whole-block check, `Reconstructed` for
unchecked output using supplied history, `Provisional` for other unchecked
output or `Missing` for gaps. These are evidence categories.
`XZ_JSON` returns one JSON object per fragment, recovery event or decoded
block observation. Write one object per line for a streaming report.
Recovered counts bytes. Even an Ok result can represent partial recovery
and provides no block integrity guarantee.

For a truncated final block, pass bytes starting at its block header to
`XZ_Recover_Tail`. Supply output space for the declared compressed chunks'
decoded sizes. The decoder can return a prefix from a partial chunk.
All Written bytes are provisional, including any incomplete BCJ instruction
at the end. No footer, index or block integrity check is required.

Pass an aliased `XZ_Diagnostic` via `Diagnostic => Location'Access` to
verification, wide decoding or batched reads. Stream and block numbers are
one-based, with zero for unknown or metadata outside a block. Byte offsets
are zero-based. Serial verification reports the scan position at detection.
Selected-block reads and failed worker jobs identify the block start.
A checksum failure cannot identify the original byte that changed.

## Binary data types

```ada
type Byte is mod 2 ** 8;
type Byte_Array is array (Natural range <>) of Byte;
```

The API is binary-safe. It does not treat input as text, require NUL
termination, or modify payload bytes through character conversion.

## Reentrancy and task safety

Independent operations are reentrant. Multiple Ada tasks may call one-shot
buffer APIs, file helpers, archive helpers, or streaming APIs at the same time
when each task uses its own buffers, streaming filter objects, and output paths.

The package does not internally synchronize caller-owned mutable objects.
Do not share a live `Filter_Type`, `Compression_Filter_Type`, mutable buffer,
or overlapping filesystem destination between tasks unless the caller protects
that access externally. File and archive helpers also assume that concurrent
callers choose distinct output files or directories.

## One-shot API

```ada
type Status_Code is
  (Ok,
   Invalid_Header,
   Unsupported_Method,
   Unsupported_Preset_Dictionary,
   Invalid_Checksum,
   Invalid_Block_Type,
   Invalid_Stored_Block,
   Invalid_Huffman_Code,
   Invalid_Distance,
   Unexpected_End_Of_Input,
   Input_File_Error,
   Output_File_Error,
   Insufficient_Memory,
   Password_Required,
   Invalid_Password,
   Cancelled);

function Status_Image (Status : Status_Code) return String;
function Looks_Like_Zlib_Header (Input : Byte_Array) return Boolean;
function Looks_Like_GZip_Header (Input : Byte_Array) return Boolean;
function Inflate (Input : Byte_Array; Status : out Status_Code) return Byte_Array;
function Inflate_With_Header
  (Input  : Byte_Array;
   Header : Header_Type;
   Status : out Status_Code)
   return Byte_Array;
function Inflate_Raw
  (Input  : Byte_Array;
   Status : out Status_Code)
   return Byte_Array;
function LZ4
  (Input            : Byte_Array;
   Status           : out Status_Code;
   Max_Output_Bytes : Natural := Natural'Last)
   return Byte_Array;
function Brotli
  (Input            : Byte_Array;
   Status           : out Status_Code;
   Max_Output_Bytes : Natural := Natural'Last)
   return Byte_Array;
procedure LZ4_File_To_Consumer
  (Input_Path       : String;
   Max_Input_Bytes  : Natural;
   Max_Output_Bytes : Natural;
   Consumer         : not null access procedure
     (Bytes : Byte_Array; Continue : in out Boolean);
   Decoded_Size     : out Interfaces.Unsigned_64;
   Status           : out Status_Code);
function LZMA_Alone_Compress (Input : Byte_Array; Status : out Status_Code) return Byte_Array;
function LZMA_Alone
  (Input            : Byte_Array;
   Status           : out Status_Code;
   Max_Output_Bytes : Natural := Natural'Last)
   return Byte_Array;
procedure LZMA_Alone_File_To_Consumer
  (Input_Path       : String;
   Max_Input_Bytes  : Natural;
   Max_Output_Bytes : Natural;
   Consumer         : not null access procedure
     (Bytes : Byte_Array; Continue : in out Boolean);
   Decoded_Size     : out Interfaces.Unsigned_64;
   Status           : out Status_Code);
procedure Inflate_File (Input_Path, Output_Path : String; Status : out Status_Code);
procedure Inflate_Raw_File (Input_Path, Output_Path : String; Status : out Status_Code);
function Deflate_Stored (Input : Byte_Array; Status : out Status_Code) return Byte_Array;
procedure Deflate_Stored_File (Input_Path, Output_Path : String; Status : out Status_Code);
function Deflate_Fixed (Input : Byte_Array; Status : out Status_Code) return Byte_Array;
procedure Deflate_Fixed_File (Input_Path, Output_Path : String; Status : out Status_Code);
function Deflate_Dynamic (Input : Byte_Array; Status : out Status_Code) return Byte_Array;
procedure Deflate_Dynamic_File (Input_Path, Output_Path : String; Status : out Status_Code);

type Compression_Mode is (Stored, Fixed, Dynamic, Auto);
function GZip
  (Input  : Byte_Array;
   Mode   : Compression_Mode := Auto;
   Status : out Status_Code)
   return Byte_Array;
procedure GZip_File
  (Input_Path, Output_Path : String;
   Mode   : Compression_Mode := Auto;
   Status : out Status_Code);

function Deflate
  (Input  : Byte_Array;
   Mode   : Compression_Mode := Auto;
   Status : out Status_Code)
   return Byte_Array;
procedure Deflate_File
  (Input_Path, Output_Path : String;
   Mode   : Compression_Mode := Auto;
   Status : out Status_Code);

function Deflate_Raw
  (Input  : Byte_Array;
   Mode   : Compression_Mode := Auto;
   Status : out Status_Code)
   return Byte_Array;
procedure Deflate_Raw_File
  (Input_Path, Output_Path : String;
   Mode   : Compression_Mode := Auto;
   Status : out Status_Code);
function ZIP
  (Input      : Byte_Array;
   Entry_Name : String;
   Mode       : Compression_Mode := Auto;
   Status     : out Status_Code)
   return Byte_Array;
procedure ZIP_File
  (Input_Path, Output_Path, Entry_Name : String;
   Mode   : Compression_Mode := Auto;
   Status : out Status_Code);
procedure ZIP_Files
  (Input_Paths : Text_Array;
   Output_Path : String;
   Entry_Names : Text_Array;
   Mode        : Compression_Mode := Auto;
   Force_ZIP64 : Boolean := False;
   Status      : out Status_Code);
procedure ZIP_Files
  (Input_Paths     : Text_Array;
   Output_Path     : String;
   Entry_Names     : Text_Array;
   Directory_Names : Text_Array;
   Mode            : Compression_Mode := Auto;
   Force_ZIP64     : Boolean := False;
   Status          : out Status_Code);
function Seven_Zip_Stored
  (Input      : Byte_Array;
   Entry_Name : String;
   Status     : out Status_Code)
   return Byte_Array;
function Seven_Zip_Stored
  (Input      : Byte_Array;
   Entry_Name : String;
   Metadata   : Seven_Zip_Entry_Metadata;
   Status     : out Status_Code)
   return Byte_Array;
function Seven_Zip_Deflate
  (Input      : Byte_Array;
   Entry_Name : String;
   Mode       : Compression_Mode := Auto;
   Status     : out Status_Code)
   return Byte_Array;
function Seven_Zip_Deflate
  (Input      : Byte_Array;
   Entry_Name : String;
   Mode       : Compression_Mode;
   Metadata   : Seven_Zip_Entry_Metadata;
   Status     : out Status_Code)
   return Byte_Array;
function Seven_Zip_Deflate
  (Input      : Byte_Array;
   Entry_Name : String;
   Level      : Compression_Level;
   Status     : out Status_Code)
   return Byte_Array;
function Seven_Zip_Deflate
  (Input      : Byte_Array;
   Entry_Name : String;
   Level      : Compression_Level;
   Metadata   : Seven_Zip_Entry_Metadata;
   Status     : out Status_Code)
   return Byte_Array;
function Seven_Zip_Deflate
  (Input      : Byte_Array;
   Entry_Name : String;
   Metadata   : Seven_Zip_Entry_Metadata;
   Status     : out Status_Code)
   return Byte_Array;
type Seven_Zip_Filter_Method is
  (Seven_Zip_Filter_X86_BCJ, Seven_Zip_Filter_ARM_BCJ,
   Seven_Zip_Filter_ARMT_BCJ, Seven_Zip_Filter_ARM64_BCJ,
   Seven_Zip_Filter_PPC_BCJ, Seven_Zip_Filter_SPARC_BCJ,
   Seven_Zip_Filter_IA64_BCJ, Seven_Zip_Filter_RISCV_BCJ,
   Seven_Zip_Filter_Delta, Seven_Zip_Filter_Swap2, Seven_Zip_Filter_Swap4);
type Seven_Zip_Codec_Method is
  (Seven_Zip_Codec_Deflate, Seven_Zip_Codec_BZip2, Seven_Zip_Codec_LZMA,
   Seven_Zip_Codec_LZMA2, Seven_Zip_Codec_PPMd, Seven_Zip_Codec_Deflate64);
type Seven_Zip_Graph_Method is
  (Seven_Zip_Graph_Copy, Seven_Zip_Graph_Deflate, Seven_Zip_Graph_BZip2,
   Seven_Zip_Graph_LZMA, Seven_Zip_Graph_LZMA2, Seven_Zip_Graph_PPMd,
   Seven_Zip_Graph_Delta, Seven_Zip_Graph_X86_BCJ,
   Seven_Zip_Graph_ARM_BCJ, Seven_Zip_Graph_ARMT_BCJ,
   Seven_Zip_Graph_ARM64_BCJ, Seven_Zip_Graph_PPC_BCJ,
   Seven_Zip_Graph_SPARC_BCJ, Seven_Zip_Graph_IA64_BCJ,
   Seven_Zip_Graph_RISCV_BCJ, Seven_Zip_Graph_BCJ2, Seven_Zip_Graph_Deflate64,
   Seven_Zip_Graph_Swap2, Seven_Zip_Graph_Swap4);
type Seven_Zip_Graph_Coder is record
   Method         : Seven_Zip_Graph_Method;
   Delta_Distance : Positive;
end record;
type Seven_Zip_Graph_Coder_Array is
  array (Positive range <>) of Seven_Zip_Graph_Coder;
type Seven_Zip_Bind_Pair is record
   In_Index  : Natural;
   Out_Index : Natural;
end record;
--  In_Index and Out_Index are zero-based 7z stream indices.
type Seven_Zip_Bind_Pair_Array is
  array (Positive range <>) of Seven_Zip_Bind_Pair;
type Seven_Zip_Stream_Index_Array is array (Positive range <>) of Natural;
--  Packed stream indices are zero-based 7z stream indices.
type Seven_Zip_Size_Array is
  array (Positive range <>) of Interfaces.Unsigned_64;
function Seven_Zip_Filtered
  (Input      : Byte_Array;
   Entry_Name : String;
   Filter     : Seven_Zip_Filter_Method;
   Codec      : Seven_Zip_Codec_Method := Seven_Zip_Codec_LZMA;
   Status     : out Status_Code)
   return Byte_Array;
function Seven_Zip_Filtered
  (Input          : Byte_Array;
   Entry_Name     : String;
   Filter         : Seven_Zip_Filter_Method;
   Codec          : Seven_Zip_Codec_Method;
   Delta_Distance : Positive;
   Metadata       : Seven_Zip_Entry_Metadata;
   Status         : out Status_Code)
   return Byte_Array;
function Seven_Zip_Method_Graph
  (Packed_Data    : Byte_Array;
   Entry_Name     : String;
   Coders         : Seven_Zip_Graph_Coder_Array;
   Bind_Pairs     : Seven_Zip_Bind_Pair_Array;
   Packed_Streams : Seven_Zip_Stream_Index_Array;
   Pack_Sizes     : Seven_Zip_Size_Array;
   Unpack_Sizes   : Seven_Zip_Size_Array;
   Unpacked_CRC   : Interfaces.Unsigned_32;
   Metadata       : Seven_Zip_Entry_Metadata;
   Status         : out Status_Code)
   return Byte_Array;
procedure Seven_Zip_Stored_File
  (Input_Path, Output_Path, Entry_Name : String;
   Status : out Status_Code);
procedure Seven_Zip_Deflate_File
  (Input_Path, Output_Path, Entry_Name : String;
   Mode   : Compression_Mode := Auto;
   Status : out Status_Code);
procedure Seven_Zip_Deflate_File
  (Input_Path, Output_Path, Entry_Name : String;
   Level  : Compression_Level;
   Status : out Status_Code);
procedure Seven_Zip_Stored_Files
  (Input_Paths : Text_Array;
   Output_Path : String;
   Entry_Names : Text_Array;
   Status      : out Status_Code);
procedure Seven_Zip_Deflate_Files
  (Input_Paths : Text_Array;
   Output_Path : String;
   Entry_Names : Text_Array;
   Mode        : Compression_Mode := Auto;
   Status      : out Status_Code);
procedure Seven_Zip_Deflate_Files
  (Input_Paths : Text_Array;
   Output_Path : String;
   Entry_Names : Text_Array;
   Level       : Compression_Level;
   Status      : out Status_Code);
procedure Seven_Zip_BZip2_Files
  (Input_Paths : Text_Array;
   Output_Path : String;
   Entry_Names : Text_Array;
   Status      : out Status_Code);
procedure Seven_Zip_LZMA_Files
  (Input_Paths : Text_Array;
   Output_Path : String;
   Entry_Names : Text_Array;
   Status      : out Status_Code);
procedure Seven_Zip_LZMA2_Files
  (Input_Paths : Text_Array;
   Output_Path : String;
   Entry_Names : Text_Array;
   Status      : out Status_Code);
procedure Seven_Zip_PPMd_Files
  (Input_Paths : Text_Array;
   Output_Path : String;
   Entry_Names : Text_Array;
   Status      : out Status_Code);
function Seven_Zip_BZip2
  (Input      : Byte_Array;
   Entry_Name : String;
   Status     : out Status_Code) return Byte_Array;
function Seven_Zip_BZip2
  (Input      : Byte_Array;
   Entry_Name : String;
   Metadata   : Seven_Zip_Entry_Metadata;
   Status     : out Status_Code) return Byte_Array;
function Seven_Zip_LZMA
  (Input      : Byte_Array;
   Entry_Name : String;
   Status     : out Status_Code) return Byte_Array;
function Seven_Zip_LZMA
  (Input      : Byte_Array;
   Entry_Name : String;
   Metadata   : Seven_Zip_Entry_Metadata;
   Status     : out Status_Code) return Byte_Array;
function Seven_Zip_LZMA2
  (Input      : Byte_Array;
   Entry_Name : String;
   Status     : out Status_Code) return Byte_Array;
function Seven_Zip_LZMA2
  (Input      : Byte_Array;
   Entry_Name : String;
   Metadata   : Seven_Zip_Entry_Metadata;
   Status     : out Status_Code) return Byte_Array;
function Seven_Zip_PPMd
  (Input      : Byte_Array;
   Entry_Name : String;
   Status     : out Status_Code) return Byte_Array;
function Seven_Zip_PPMd
  (Input      : Byte_Array;
   Entry_Name : String;
   Metadata   : Seven_Zip_Entry_Metadata;
   Status     : out Status_Code) return Byte_Array;
procedure Seven_Zip_PPMd_File
  (Input_Path  : String;
   Output_Path : String;
   Status      : out Status_Code);
procedure Seven_Zip_PPMd_File
  (Input_Path, Output_Path, Entry_Name : String;
   Status : out Status_Code);
function ZIP_External_Method_Name
  (Method : Interfaces.Unsigned_16) return String;
function Is_ZIP_External_Method
  (Method : Interfaces.Unsigned_16) return Boolean;
function Compress_ZIP_External_File
  (Input_Path        : String;
   Method_Name       : String;
   Method            : out Interfaces.Unsigned_16;
   Crc32             : out Interfaces.Unsigned_32;
   Uncompressed_Size : out Interfaces.Unsigned_64;
   Status            : out Status_Code) return Byte_Array;
function Extract_ZIP_External_Entry
  (Archive_Image : Byte_Array;
   Entry_Name    : String;
   Password      : String;
   Status        : out Status_Code) return Byte_Array;
procedure ZIP_Member_Decompress_Stream
  (Read     : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
   Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
   Method            : Interfaces.Unsigned_16;
   Uncompressed_Size : Interfaces.Unsigned_64;
   Decoded_Size      : out Interfaces.Unsigned_64;
   Status            : out Status_Code;
   Flags             : Interfaces.Unsigned_16 := 0;
   Max_Window_Bytes  : Positive := Positive'Last);
function Extract_Seven_Zip_Stored
  (Archive_Image : Byte_Array;
   Entry_Name    : String;
   Status        : out Status_Code)
   return Byte_Array;
function Extract_Seven_Zip
  (Archive_Image : Byte_Array;
   Entry_Name    : String;
   Status        : out Status_Code)
   return Byte_Array;
function Extract_Seven_Zip_Metadata
  (Archive_Image : Byte_Array;
   Entry_Name    : String;
   Status        : out Status_Code)
   return Seven_Zip_Entry_Metadata;
procedure Extract_Seven_Zip_Stored_File
  (Input_Path, Output_Path, Entry_Name : String;
   Status : out Status_Code);
procedure Extract_Seven_Zip_File
  (Input_Path, Output_Path, Entry_Name : String;
   Status : out Status_Code);
procedure Extract_Seven_Zip_Stored_Files
  (Input_Path  : String;
   Output_Dir  : String;
   Entry_Names : Text_Array;
   Status      : out Status_Code);
procedure Extract_Seven_Zip_Files
  (Input_Path  : String;
   Output_Dir  : String;
   Entry_Names : Text_Array;
   Status      : out Status_Code);
```

`Looks_Like_Zlib_Header` and `Looks_Like_GZip_Header` are lightweight
wrapper-prefix predicates used by the implicit inflate paths and available to
callers that need to select a concrete mode before decode. They do not validate
payload bytes, trailers, checksums, or member completeness.

`Inflate` accepts complete zlib, gzip, or raw Deflate streams using lightweight
wrapper auto-detection. Syntactic zlib headers select zlib wrapper validation,
syntactic gzip headers select gzip validation, and other input is attempted as
raw Deflate.

`Inflate_With_Header` accepts complete compressed buffers. `Header => Default`
uses the same implicit auto-detection as `Inflate`. Concrete headers are strict:
`Zlib_Header` means zlib wrapper plus Adler-32 validation, `GZip` means a gzip
member plus CRC32/ISIZE validation, and `Raw_Deflate` means a raw Deflate
payload with no wrapper, trailer, or checksum validation. Wrong-wrapper inputs
to concrete modes return deterministic non-`Ok` statuses.
`Inflate_Raw` is a convenience wrapper for complete raw Deflate payloads and is
exactly equivalent to `Inflate_With_Header (Input, Raw_Deflate, Status)`. It
does not auto-detect zlib or gzip wrappers.

`Deflate_Stored` emits valid zlib streams using stored Deflate blocks
and remains the compatibility/no-compression output path. `Deflate_Fixed` emits
valid zlib streams using fixed-Huffman Deflate. `Deflate_Dynamic` emits valid
zlib streams using dynamic-Huffman Deflate. Dynamic output uses bounded LZ77 matching with conservative lazy matching at the default level and bounded optimal parsing at levels 8 and 9 and does not provide gzip output through the `Deflate_Dynamic` API. Public compression levels map onto bounded matcher effort and strategy. Its compression ratio is not comparable to a default `zlib` compressor. `Deflate` is the policy-based compression entry point. `Stored`, `Fixed`, and
`Dynamic` modes are exact aliases for `Deflate_Stored`, `Deflate_Fixed`, and
`Deflate_Dynamic`. One-shot and streaming `Auto` are block-local: each pending block is scored as Stored, Fixed, and Dynamic, Dynamic header cost is included, and the smallest valid candidate is emitted. Equal scores use the tie-breaker Stored, then Fixed, then Dynamic. If no one-shot mode succeeds, it returns an empty array and a non-`Ok` status. Because `Mode`
has a default before the output status parameter, callers that want default
`Auto` should use named status syntax: `Deflate (Input, Status => Status)`.

`Deflate_File` is a thin file wrapper around `Deflate`: read input file, compress
using `Mode`, then write output file. `GZip` and `GZip_File` produce
deterministic minimal gzip output using the same block modes. `Deflate` and
`Deflate_File` emit zlib-wrapped streams. Missing input is reported as
`Input_File_Error`; output write failure is reported as `Output_File_Error`;
compression failure preserves the compression `Status_Code`.

`Deflate_Raw` is the explicit raw Deflate compression entry point. `Mode => Stored` emits raw
Deflate stored blocks, `Mode => Fixed` emits fixed-Huffman Deflate blocks, `Mode => Dynamic`
emits dynamic-Huffman Deflate blocks, and `Mode => Auto` uses the same deterministic block-local
Stored/Fixed/Dynamic size-scoring policy as wrapped streaming compression. Raw output has no zlib
CMF/FLG header, no Adler-32 footer, no gzip header, no gzip CRC32 trailer, and no gzip ISIZE
trailer. `Deflate_Raw_File` provides the same Stored/Fixed/Dynamic/Auto behavior for files.
`Deflate` and `Deflate_File` remain
zlib-wrapped, and `GZip`/`GZip_File` remain gzip-wrapped.

`ZIP` and `ZIP_File` accept either a Deflate policy or a `ZIP_Method`.
Choose `ZIP_Store`, `ZIP_Deflate`, `ZIP_BZip2`, `ZIP_LZMA`, `ZIP_Zstandard` or `ZIP_PPMd`
for method 0, 8, 12, 14, 93 or 98 respectively. PPMd8 writes order 6,
8 MiB and restart restoration. The reader accepts restart and cut-off restoration with order
2–16 and 1–256 MiB. The 7z format uses PPMd7. The mixed-method overload is
`ZIP_Files (Input_Paths, Output_Path, Entry_Names, Status, Methods, Force_ZIP64, Directory_Names, Workers, Limits, Cancel, Password, Preserve_POSIX)`.
Optional parameters start at Force_ZIP64. The defaults select automatic ZIP64,
no directories, one worker, unrestricted quotas and no cancellation.
Workers spool compressed data beside the target. The writer drains spools
in order, writes individual central records and publishes only on success.
Cancellation is polled between batches and before ordered publication.
`Archive_Limits` bounds input bytes, entries, metadata, per-entry input,
archive output and workspace reservations on typed ZIP and 7z writers.
Unencrypted 7z file lists use a packed spool to calculate the next-header
offset. Solid folders share a serial encoder. Directory extraction from
a 7z file reuses a temporary decoded folder across consecutive members.
Allow disk space for spools and staged output. See [resources](CODEC_RESOURCES.md).
`ZIP_Files` emits multi-entry ZIP archives
from parallel path/name arrays and can force ZIP64 local, central, and
end-of-central-directory metadata through `Force_ZIP64`. Entry names are safe
relative paths only. The overload with `Directory_Names` also writes one
directory member per name after the files: a zero-length Stored entry named
with a trailing `/`, its UTF-8 name flag set and the DOS directory attribute
(`16#10#`) in its central record. Directory names are given without the `/`,
must be distinct from each other and from the file entry names, and may stand
alone (no files) for a directories-only archive.

`Extract_Archive_File_Entry_To_File` writes one named member of an archive
file to a path. For a ZIP the reader streams the selected member. Traditional
and AES encryption use a temporary file for the decrypted compressed
bytes. AES authentication finishes before the decoder reads that file. Native 7z reads the catalogue
and the selected folder. Single-coder folders use a temporary file.
Unsupported seek layouts can fall back to an archive image. A name the directory does not
hold is reported as a failure without writing an output file.

Both `Extract_Archive_To_Directory (Image, Destination, Password, Limits, Status)`
and `Extract_Archive_File_To_Directory (Path, Destination, Password, Limits, Status)`
accept `Archive_Limits`. Set `Max_Input_Bytes`, `Max_Entries`, `Max_Metadata_Bytes`,
`Max_Entry_Bytes` and `Max_Output_Bytes` to cap the input image, catalogue count,
name and metadata strings, declared member sizes and aggregate decoded size.
Limits default to the maximum representable value. Catalogue violations
return `Insufficient_Memory` before writing members. `Max_Memory_Bytes`
also checks workspace reservations. A 7z folder can exceed the remaining
budget during extraction. Use an input cap as well for encoded headers.

`Max_Temporary_Bytes` bounds intermediate disk space during directory
extraction. For seekable encrypted ZIP input, budget the largest encrypted
member's compressed size including encryption overhead. For 7z, budget
the current decoded folder and any simultaneously live graph inputs or
intermediate streams. Space is reusable when a stream is discarded.
A reservation failure reports `Insufficient_Memory`. The output file being
prepared for publication is separate and counts toward the entry and output
limits. Typed `ZIP_Files` and `Seven_Zip_Files` writers charge worker spools
while live. The 7z writer also reserves space for the packed stream during
the merge, including the overlap with each worker file. In-memory ZIP
extraction needs no intermediate disk space.

ZIP directory extraction checks that the declared members occupy the central directory.
An optional digital signature record may follow them. Extra members return
`Invalid_Header` before any output is created. This structural check does not verify a signature.

Both `Extract_Archive_To_Directory` and `Extract_Archive_File_To_Directory`
require a nonempty destination. An empty path returns `Output_File_Error`.
They validate every member path before creating output. ZIP and 7z file-list
writers and directory extractors reject duplicate destinations and a file
used as another member’s parent, regardless of entry order. They compare
`Entry_Path_Name` results without a trailing directory separator, so
`sub/item` and `sub\item` collide. Windows also folds ASCII case.
A regular 7z file cannot have a trailing path separator, even when empty.

A later payload error
or cancellation leaves previously committed files in place. Streamed Deflate
members must terminate at their declared compressed size.

`Extract_Archive_File_To_Directory` limits writes to the declared member size.
A ZIP member that decodes past its declared size is refused with
`Invalid_Checksum` before the excess is written. An overload adds `Cancel : not null access function return Boolean`,
polled before each member and between the chunks of a streamed ZIP member;
when it answers True extraction stops with `Cancelled` and what was already
written stays.

`List_Archive_Entries` catalogues an archive already held in memory.
`List_Archive_File_Entries` catalogues one from a path without holding it. A
ZIP listing reads the central directory even when a password is supplied.

ZIP and 7z catalogues expose available filesystem attributes in
`Archive_Entry.Metadata` as semicolon-separated fields. For example,
`mtime=1600000000;ticks=1234560;mode=493` represents Unix seconds, an additional
0.123456 seconds in 100 ns units, and Unix mode 0755. A standalone read-only
attribute appears as `readonly=1`. A symbolic link has `link=1`. Absent fields are omitted. ZIP readers
prefer NTFS timestamps, followed by extended Unix times, older Unix fields
and finally local DOS time.

File-based ZIP and 7z writers record source modification times and ordinary
Unix permissions where available. ZIP stores a local DOS timestamp and a UTC
NTFS timestamp in the central directory. In-memory ZIP output retains zero
timestamps. Symbolic links store their target bytes, including dangling links.

Named and directory extraction apply file attributes after verification.
Directory attributes are restored after all children and temporary files are finished.
Byte-array extraction returns link text. Filesystem extraction creates a link
only for a relative target of 1 to 4096 bytes. Leading `../` components must
stay inside the destination, or inside the output parent for a named member.
Parent steps after a filename, absolute paths, backslashes, colons and NUL
are rejected with `Unsupported_Method`. A target may itself be a confined
relative link. The reader checks up to 40 existing links and accepts forward
references. It refuses to write a member through a link. Links never overwrite
existing files. Creation failures return `Output_File_Error`. Windows requires
permission to create symbolic links. Link timestamps apply to the link itself.

POSIX extraction opens directories one component at a time without following
links and publishes files relative to the open parent. Windows holds directory
handles without delete sharing and rejects reparse points. Use a fresh private
destination. Extraction is not a transaction and another writer with directory
access can still move or replace files between operations.
POSIX restores the nine permission bits, excluding setuid, setgid and sticky.
Windows maps a missing owner write bit to read-only. Metadata updates are
best effort and timestamp precision depends on the platform.

### Trusted Linux metadata

Pass `Preserve_POSIX => True` to the method-array `ZIP_Files` or the codec
`Seven_Zip_Files` overload to store numeric owners and groups, POSIX access
and default ACLs, `user.*` extended attributes and hard-link groups. The
default is false. Name-only ZIP directories have no source attributes.
These records are visible in the catalogue even when ZIP payloads are encrypted.
Do not enable the option when attributes contain confidential data.

For a **trusted archive**, first extract into a private directory and check
for `Ok`. Then use the complete catalogue for that same archive.

```ada
declare
   Items : constant Zlib.Archive_Entry_Array :=
     Zlib.List_Archive_File_Entries (Archive_Path, "", Status);
begin
   if Status = Zlib.Ok then
      Zlib.Restore_POSIX_Attributes (Destination_Dir, Items, Status);
   end if;
end;
```

Check `Status` after restoration. Changing ownership may require privileges.
Ordinary extraction never changes ownership or installs ACLs or xattrs.
Restoration compares the contents before combining hard links. Only group
members in the supplied catalogue are linked. Group members retain independent
payloads in the archive. A failure can leave earlier attributes applied.
A malformed record or mismatched payload returns `Invalid_Header`, and an
OS refusal returns `Output_File_Error`. Opting in on another platform returns
`Unsupported_Method`.

ZIP stores Info-ZIP UID/GID field `0x7875` and private extra field `0x5A41`.
7z uses a private FilesInfo property `0x7E`. The library recognizes the
`AZP1` signature and exposes decimal `uid` and `gid` plus an opaque hexadecimal
`posix` record. The raw per-member extension is limited to 65,400 bytes.
Other extractors can ignore private records. The library also reads Info-ZIP
version 1 ownership fields with up to 32 bits per ID.

An empty ZIP or 7z returns an empty catalogue and `Ok`. Directory extraction
succeeds without creating any files. A named lookup still requires a member.
The 32-byte empty 7z form must have a valid start checksum, zero next-header
offset and size, and the CRC of the empty sequence.

New 7z archives with encrypted headers include the standard unpacked header CRC32
in the folder metadata. The reader checks this value after decoding the header.
A mismatch returns `Invalid_Password`. A CRC cannot distinguish a wrong password
from damaged data.

Use UTF-8 for 7z passwords. Both encrypted headers and payloads use the
UTF-16LE representation without normalization or a terminating zero.
ASCII passwords are unchanged. For archives written by older versions of
this library, interpret each original password byte as a Latin-1 character
and encode that sequence as UTF-8 to reproduce the original key.

Use `Seven_Zip_Filter_Swap2` or `Seven_Zip_Filter_Swap4` with
`Seven_Zip_Filtered` to reverse bytes in complete two- or four-byte words.
A partial final word passes through unchanged. The graph selectors are
`Seven_Zip_Graph_Swap2` and `Seven_Zip_Graph_Swap4`. Include the new literals
in exhaustive case statements on the filter and graph selector types.

Use `Seven_Zip_Codec_Deflate64` with `Seven_Zip_Files` or `Seven_Zip_Filtered`.
For a precompressed stream, use `Seven_Zip_Graph_Deflate64` with
`Seven_Zip_Method_Graph`. Update exhaustive case statements on the two
selector types for these new literals.

ZIP, ZIP64 and 7z readers accept a prepended stub in both images and files.
Pass the complete archive. The readers locate the archive records without
executing the stub. ZIP readers require the end record and declared comment
to end at the input boundary. Supply 7z entry names as UTF-8 strings and use the exact
bytes returned by listing for lookup. Writers convert names to UTF-16LE,
including surrogate pairs. No Unicode normalization or case folding occurs.
Readers reject malformed surrogate pairs and inconsistent counts of packed
streams, substreams and files with data. An encoded header can span several
folders with supported coder chains.

For 7z, listing and extraction verify the start and next header CRCs and
use the same decoder for encoded headers. This includes Copy, Deflate, Deflate64,
BZip2, LZMA, LZMA2 and supported PPMd and filter methods. A header CRC
mismatch returns `Invalid_Checksum`. Listing reads any additional streams
needed for metadata. It does not verify member data.

`Count_ZIP_File_Entries` gives the member count a ZIP file states in its end of
central directory record (the ZIP64 record when present). The last end record
whose comment fits the file and whose central directory lies before it is the
archive's own, so a stored inner archive's record or a chance `PK 5 6` in member
data is passed over. If a prefix shifted a ZIP64 record, the reader searches
backwards in bounded chunks and checks that its declared length ends
exactly at the locator. A count above `Natural'Last` saturates and sets
`Capped`. No end record is `Invalid_Header`; a path that is not an ordinary
file is `Input_File_Error`.

`Seven_Zip_Stored` emits a native `.7z` archive image containing one file stored
with the 7z Copy coder, or a header-only directory entry when metadata marks a
directory. It writes the 7z signature header, packed stream, main-stream
metadata, UTF-16LE file name, and CRC32 fields in process; it does not shell out
to `7z`. The single-entry 7z metadata overloads emit supported
modification FILETIME and raw Windows attributes for file entries.
The file and file-list 7z helpers preserve source modification time and
read-only state when those platform attributes are available. Single-entry file
helpers accept an ordinary file or a directory path; directory paths become
header-only directory entries.
`Seven_Zip_Stored_File` is the file-or-directory helper for the same
single-entry format.
`Seven_Zip_Deflate` emits a native `.7z` archive image containing one file
packed with the 7z Deflate coder and the library raw-Deflate compressor, or a
header-only directory entry when metadata marks a directory; it accepts either
`Compression_Mode` or `Compression_Level`.
`Seven_Zip_Deflate_File` is its file-or-directory helper. `Seven_Zip_LZMA`
emits a native single-entry `.7z` archive using the LZMA coder, and
`Seven_Zip_LZMA_File` is its file-or-directory helper. `Seven_Zip_BZip2` emits
a native single-entry `.7z` archive using the BZip2 coder, and
`Seven_Zip_BZip2_File` is its file-or-directory helper.
`Seven_Zip_LZMA2` emits a native single-entry `.7z` archive using valid LZMA2
chunks, including compressed chunks for payloads that benefit from them, and
`Seven_Zip_LZMA2_File` is its file-or-directory helper. `Seven_Zip_PPMd` and
`Seven_Zip_PPMd_File` write native single-entry `.7z` archives using a
deterministic in-process PPMd stream accepted by this crate's native extractor
for ordinary-file inputs. The writer selects among verified stock-compatible
PPMd candidates, repeated/periodic PPMd forms, and a verified native root context
fallback, or emits a header-only directory entry for directory inputs. The file
helper accepts either the input basename or an
explicit entry name. They self-verify the generated archive with the native
extractor before returning `Ok`. They do not call a local `7z` executable.
Metadata overloads for stored and compressed native 7z writers emit
header-only directory entries when `Metadata.Is_Directory` is true.
`Seven_Zip_Filtered` emits a native single-entry non-encrypted compressed
filtered archive. It applies the selected branch or Delta filter to the input,
compresses the filtered bytes with Deflate, Deflate64, BZip2, LZMA, LZMA2, or PPMd, and
writes a two-coder 7z folder with the matching bind pair. The default codec is
LZMA, so x86 executable payloads can be written as BCJ+LZMA with
`Seven_Zip_Filter_X86_BCJ`. RISC-V uses the 7z 24.x compact branch-filter
method ID. The metadata overload also supports Delta distances 1 through 256
and header-only directory entries.

`Seven_Zip_Compress_Graph (Input, Entry_Name, Coders, Bind_Pairs, Status, Metadata)`
accepts plain bytes and optional metadata. Give the coders in decoder order
with zero-based input and output stream numbers, independently of array bounds.
The encoder walks the bindings backwards from the only unbound output. Each
coder has one output and one input except BCJ2, which has four inputs in
main, call, jump and range-stream order. Packed streams are emitted in ascending
input index order. Cycles, duplicate connections, invalid distances and
out-of-range indices return `Unsupported_Method` and an empty image.
Directories ignore the graph. The writer supports the public non-encrypted
graph methods except RISC-V. Reader support depends on the resulting layout.

```ada
Archive : constant Byte_Array := Seven_Zip_Compress_Graph
  (Plain, "data", [(Seven_Zip_Graph_LZMA2, 1), (Seven_Zip_Graph_BCJ2, 1)],
   [(In_Index => 1, Out_Index => 0)], Status);
```

This example compresses the main BCJ2 stream with LZMA2. Check `Status = Ok` before using the image.

`Seven_Zip_Method_Graph` is the low-level method-graph writer. It writes a
single-entry non-encrypted 7z archive from caller-supplied packed stream bytes,
coder graph metadata, bind pairs, packed stream indices, packed and unpacked
sizes, and the final unpacked CRC. It is intentionally a container writer: it
does not run arbitrary codec DAGs or synthesize packed payloads from plain
input. Bind pairs and packed stream indices use the 7z format's zero-based
stream indices and out-of-range indices fail closed with a non-Ok status.
Supported graph nodes are the built-in non-encrypted methods and filters,
including BCJ2. Coder properties use this library's normal defaults except
Delta coders, which take the per-coder `Delta_Distance`.
`Seven_Zip_Stored_Files` writes a
multi-entry solid Copy-coder archive from parallel `Text_Array` input-path and
distinct entry-name lists. Ordinary files become packed substreams and
directory input paths become no-stream directory entries.
`Seven_Zip_Deflate_Files` writes the same file-list shape with independently
Deflate-packed entries and accepts either `Compression_Mode` or
`Compression_Level`. `Seven_Zip_BZip2_Files` writes the same file-list shape
with independently BZip2-packed entries.
Use `Seven_Zip_Files (Input_Paths, Output_Path, Entry_Names, Codec, Status, Workers)`
for independent folders with any `Seven_Zip_Codec_Method`. Workers defaults
to one. Up to 16 workers stream to individual temporary files.
The writer merges them in input order and stages the archive. Set
`Limits` for aggregate quotas and `Cancel` to stop between batches,
during the merge or before publication. Solid and encrypted writers stay serial.

`Seven_Zip_LZMA_Files` writes the same file-list shape with independently
LZMA-coded entries using properties selected on up to 16 KiB of input.
`Seven_Zip_LZMA2_Files` writes the same file-list shape with independently
LZMA2-coded entries using valid LZMA2 chunks. `Seven_Zip_PPMd_Files` writes
the same file-list shape with independently packed deterministic PPMd entries
using the same verified candidate selection.
File-list writers preserve supported
per-entry source metadata for files and directories.
`Extract_Seven_Zip_Stored` verifies and extracts one named entry from those
Copy-coder, Deflate, Deflate64, BZip2, LZMA, or LZMA2 layouts as the compatibility name,
and also accepts the native PPMd extraction subset for empty streams with or
without range headers, repeated-symbol, simple root-symbol, periodic-prefix,
stock-7z non-solid multi-block streams with LZMA encoded headers, stock-7z
no-stream empty-file entries, stock-7z BCJ+PPMd filter chains, and BCJ2 graphs
with Copy, PPMd, or supported main pre-coders. The PPMd model table is
allocated from the archive's declared PPMd memory and requested output size
rather than a fixed stream-independent context cap. The supported PPMd decode
mode ladder is used for payloads, encoded headers, BCJ+x86 chains, and BCJ2
graphs. Broader PPMd entries fail closed with a non-Ok status. `Extract_Seven_Zip` is the neutral
extractor name with the same native-only supported method set.
Both names validate start-header CRC, next-header CRC, packed CRC, unpacked CRC,
method, size, and entry name. Native LZMA extraction accepts stored lc/lp/pb and
dictionary metadata for supported property combinations. Native LZMA2
extraction accepts compressed, uncompressed, reset/properties, state-reset, and
state-continuing chunks for supported lc/lp/pb properties in the single-folder
layout. Supported extraction also accepts covered solid substreams, BCJ2 graph
layouts with Copy or supported main pre-coders, and bounded linear
filter-chain layouts made from supported single-input coders and supported
branch, Delta, Swap2 or Swap4 filters, including standard zero-based, reverse-linear, reordered
zero-based, and legacy one-based linear bind pairs.
Archives with duplicate matching entry names are rejected.
Common archive/file metadata fields and SFX prefixes are skipped while
extracting supported payload layouts. Byte-array extraction returns payload
bytes only; file and file-list helpers restore supported per-entry directories,
modification times, and read-only attributes after writing output paths. Broader
non-PPMd 7z archives fail closed with a non-Ok status.
`Extract_Seven_Zip_Metadata` exposes the decoded entry kind, modification
FILETIME, and Windows attribute mask for one selected verified entry.
Native 7z metadata overloads can emit a header-only directory entry when
`Metadata.Is_Directory` is true. Single-entry file helpers create missing
parent directories for their
`Output_Path` before writing file or directory entries.
`Extract_Seven_Zip_Files` is the neutral file-list extractor name;
`Extract_Seven_Zip_Stored_Files` remains as the compatibility name. Both extract
selected entries into an output directory, create needed parent directories,
and require a non-empty destination directory. They prevalidate distinct output
names before writing and reject absolute paths, empty path segments, `.`
segments, `..` segments, backslashes, and drive-style entry names. They verify
all requested payloads before writing any output file. The neutral name returns
`Unsupported_Method` when native extraction cannot handle the requested method.

The native 7z APIs are a broad pure-Ada 7z implementation for the supported
method set documented in `README.md` and `docs/SEVEN_ZIP_PLAN.md`.
Arbitrary non-encrypted method graph containers can be emitted through
`Seven_Zip_Method_Graph` when the caller supplies already packed stream bytes;
automatic graph execution from plain input is provided only by the higher-level
specific writers. Supported AES-encrypted payloads and encrypted headers are
handled by the native password overloads. Directory extraction decrypts
linear folders in chunks when AES feeds Copy, Deflate, Deflate64, BZip2, LZMA, LZMA2
or PPMd, including solid folders. A folder may contain multiple connected
BCJ2 merges. Each accepts four inputs with independently compressed or
encrypted branches. Its output can feed another merge or a linear chain.
The reader locates the unbound output even when descriptors are reordered.
Listing and extraction share partial CRC bitmap parsing. A single substream
inherits a defined folder CRC without consuming a substream checksum slot.
External folder descriptions, names, times and attributes are resolved
from additional streams within the archive. Packed auxiliary metadata and
resolved properties must fit in memory. Coder tables and the file catalogue grow
with the header. Seekable archives use 64-bit offsets,
packed sizes and streamed output counts. Returned arrays, in-memory headers
and individual codec buffers must fit Ada array bounds.
The extractor validates the bindings and spools intermediate streams.
BCJ2 extraction from an image also requires temporary storage.
`Seven_Zip_PPMd`,
`Seven_Zip_PPMd_File`, and `Seven_Zip_PPMd_Files` emit verified PPMd output
without calling a local `7z` executable; empty PPMd output uses a
range-initialized empty stream, modeled stock-compatible candidates use
generated bytes, repeated and periodic data use specialized verified coding,
and other supported payloads use a verified native root-context
fallback.
Broader unsupported 7z method extraction through the neutral names fails closed
with a non-Ok status.

The ZIP reader and writers also support `ZIP_Shrink` (1), `ZIP_Reduce_1` through
`ZIP_Reduce_4` (2–5), `ZIP_Implode` (6), `ZIP_Deflate64` (9), `ZIP_XZ` (95)
and `ZIP_Zstandard_Legacy` (20). Prefer `ZIP_Zstandard` (93) for new archives.
Update exhaustive case statements over `ZIP_Method` for the added literals.
Implode writes two trees with a 4 KiB dictionary. Deflate64 accepts a 64 KiB
history and extended match lengths. Password-aware ZIP
extractors support traditional encryption and WinZip AES. The explicit
`ZIP_Method` overloads of `ZIP`, `ZIP_File` and `ZIP_Files` accept a
`Password`. A nonempty string selects WinZip AES-256 AE-2 for every file.
Names and directory metadata stay visible. An empty string keeps the
unencrypted default. Each file gets a fresh 16-byte salt from CryptoLib's
production random source. The file writers encrypt the compressed chunks
before they reach the payload spool. The reader verifies the authentication
tag before decoding. AE-2 omits the plaintext CRC. AE-1 retains that check.

For recipients using libarchive 3.7.2, prefer `ZIP_Deflate` or `ZIP_Store`
with AES. In interoperability tests that reader failed to decode encrypted
BZip2, LZMA, PPMd and Zstandard entries. We also observed CRC errors with
libzip 1.7.3 when reading AE-2 files produced by both this library and 7-Zip.

```ada
Zlib.ZIP_File ("report.txt", "reports.zip", "report.txt", Zlib.ZIP_Deflate,
               Status, Password => Secret);
if Status /= Zlib.Ok then
   raise Program_Error with Status'Image;
end if;
```

`List_CAB_Entries` and `Extract_CAB` handle multiple Store, MSZIP,
Quantum and LZX folders in one cabinet, including multiple blocks and
reserved fields. Extraction verifies nonzero block checksums and carries
history between blocks. For split cabinets pass `Volume_Paths` to either
operation. The reader checks set ID, cabinet numbers, continuation flags
and split file records. It joins compressed block fragments before decoding.

Use `Split_ZIP_File (Archive_Path, Output_Path, Volume_Size, Status)` on a
single ZIP or ZIP64. Choose a new `.zip` destination. Each local header,
each central record and the end records with the archive comment must fit
on a disk. For an out-of-order catalogue the splitter sorts a temporary
list of local offsets and preserves the original catalogue order. The splitter keeps
headers whole, adjusts disk-relative offsets and copies compressed payloads
unchanged. It preserves any prepended stub and ZIP64 extensible data.
The stub follows the split marker on the first disk. Treat the disks as
an archive set. Executable startup is not guaranteed after splitting.
The ZIP64 end record, extension, locator, classic end record and comment
must fit together. The splitter creates `.z01`, `.z02` and subsequent disks as needed, ending
with `.zip`. An archive that fits produces only `.zip`. Shifted offsets are corrected. Existing output
paths are refused. A header too large for a disk yields `Unsupported_Method`.
File readers scan the central directory in a window of at most 196,651 bytes.
Listing still returns one record per entry.

For split ZIP, call `List_ZIP_File_Entries`, `Extract_ZIP_File_Entry_To_File`
or `Extract_ZIP_File_To_Directory`. Both disk-relative ZIP/ZIP64 offsets
and ordinary byte segments are supported. The last part holds the end
record. The directory operation takes the usual password and limits.

`Discover_Archive_Volumes (First_Path, Status)` returns numbered siblings
in order. Supported forms include `.part01.rar`, `name01.rar`, `.rar` followed
by `.r00`, `.z01` through the final `.zip`, `.7z.001` and `.zip.001`. CAB discovery
matches sibling `.cab` files by set ID and cabinet index and rejects missing
or duplicate continuations. For split
ZIP, the final `.zip` can also be the starting argument. Discovery stops
at the first numbering gap. Set `Max_Volumes` to cap the result. Extraction
checks the set. Pass explicit paths for irregular names.

For multipart 7z, use `List_Seven_Zip_Volumes (Volume_Paths, Password, Status)`
or `Extract_Seven_Zip_Volumes_To_File (Volume_Paths, Entry_Name, Output_Path, Password, Status)`.
Both seek across parts. Pass an empty password for unencrypted data.
`Extract_Seven_Zip_Volumes` discovers numbered parts and returns a member as
an array. `Read_Seven_Zip_Volumes` returns the entire joined image.

For 7z, ZIP, CAB and RAR, `Volume_Paths` is a `Zlib.Text_Array` of paths in order,
starting at the first volume. The library never opens filenames from
archive metadata. A missing continuation or inconsistent set fails the
operation. The original single-image CAB and single-path RAR calls remain
available. CAB file extraction reads one compressed block at a time, even
when a block spans volumes. Use `Extract_CAB (Volume_Paths, Name, Consumer,
Status)` to avoid allocating the entire output. Set `Continue := False` for
early termination. RAR file positions and decoded counts use 64-bit values.
Both formats accept `Limits` on path-based calls for input, entries,
metadata, member size, output and workspace. For encrypted RAR the smaller
of the explicit temporary limit and the record field applies.

`List_Rar_File_Entries` reads RAR 4.x and RAR5 file headers and verifies
RAR5 header CRC32 values. `Extract_Rar_File_Entry` streams stored files,
RAR 4.x LZ and PPMd (unpack versions 29 through 36) and RAR5 compression
versions 0 and 1. Solid extraction replays preceding compressed members. RAR5
supports Delta, E8, E8E9 and ARM filters. Data CRCs are checked when present
unless the consumer stops early on an unencrypted file. Standard RAR 4.x
Delta, E8, E8E9, RGB, audio and Itanium programs are recognized by size and
CRC and decoded natively. Overlapping standard filters apply in stream
order within the dictionary window. Custom VM programs are out of scope.
PPMd blocks can reuse the active model.

RAR5 redirections expose `rar.redirect` (01 through 05),
`rar.directory_target` and `rar.target` in the catalogue. The target is
untrusted UTF-8 text extending to the end of the metadata. For Unix and
Windows symbolic links and Windows junctions, extraction delivers that
text to the callback. Hard links and file copies resolve to the nearest
earlier member of the given name. Missing references fail with
`Invalid_Header`. No operation creates or follows filesystem links.

Pass `Password => Secret` to either RAR API for encrypted headers, or to
extraction for encrypted members. RAR 4.x uses AES-128 and RAR5 uses
AES-256. Passwords are UTF-8 strings up to 1,024 bytes. The RAR5 KDF
exponent is limited to 24. Encrypted output is staged on disk and checked
before the first callback. The optional `Max_Temporary_Bytes` argument
to `Extract_Rar_File_Entry` limits that staging file to the specified size.
An oversized member returns `Insufficient_Memory` before delivery.
A missing password returns `Password_Required`.
A failed verifier returns `Invalid_Password`. Without a verifier, a wrong
password can also cause a decode or checksum failure. Encrypted payloads
with neither a password check nor a CRC return `Unsupported_Method` by default.
Pass `Allow_Unverified => True` to `Extract_Rar_File_Entry` only if you can
verify the result separately. A wrong password may then produce incorrect
bytes with `Ok`. This applies to both single files and volume sets, including
solid history. The reader always enforces any checks present.

The ZIP reader uses pure Ada codecs for method 12 BZip2,
method 14 ZIP-LZMA, method 20/93 Zstandard and method 98 PPMd8 in classic
ZIP and ZIP64 archives. For Zstandard,
`Compress_ZIP_External_File` with `Method_Name => "ZSTD"` returns the compressed
member payload and sets `Method` to 93. `Extract_ZIP_External_Entry` accepts
both method 93 and legacy method 20. The ZIP-LZMA path is an in-tree range
coder/literal coder with normal-match distance coding including pos-special,
direct-bit, align-bit, and rep-match distances emitted by this library.
Unsupported broader 7z creation and layouts outside the native supported set
fail closed with deterministic status codes through the native API surface.

The one-shot API reports failures through `Status_Code`, not exceptions.
Returned output after a non-`Ok` status must be treated as invalid partial data.

## Zstandard streaming

Use only `with Zlib;`. For byte arrays, call `Zstd_Compress (Input, Status)`
or `Zstd_Decompress (Input, Status, Max_Output_Bytes => Limit)`. Check
`Status = Ok` even for empty output. A failed one-shot call returns no bytes.

### Caller-owned buffers

See [the buffer example](../examples/zstd_buffers.adb) for a complete round trip.

A filter reserves history and block scratch at initialization. Reuse its
buffers through translation and flushing. Closing releases the reservation.

1. Declare a `Zstd_Filter`. Open it with `Zstd_Init (Filter, Zstd_Encode)` or
   `Zstd_Init (Filter, Zstd_Decode)`. Initialization resets any previous session.
2. Call `Zstd_Translate (Filter, Input, Consumed, Output, Produced, Flush)`.
   Both counts are lengths from the respective first indices. Use a nonempty
   output buffer. Process the produced prefix and advance by exactly
   `Consumed`, which can be zero while pending output drains.
3. Use `No_Flush` for normal input. For compression, `Sync_Flush` ends a
   partial block and `Full_Flush` also forgets previous match candidates.
   Both keep the frame open. On decode they behave like `No_Flush`.
   Once the supplied input is consumed, repeat `Zstd_Flush` with the same
   request until it returns fewer bytes than the buffer holds.
4. At EOF call `Zstd_Flush (Filter, Output, Produced, Finish)` repeatedly
   until `Zstd_Stream_End (Filter)`. Process the final bytes too. Decoding
   needs explicit EOF because another frame may follow.
5. Call `Zstd_Close (Filter)`. Incomplete or failed streams raise `Zlib_Error`.
   Use `Ignore_Error => True` for cleanup on exception. Operations before
   initialization, after close or after completion raise `Status_Error`.
   A failed filter needs reinitialization or close.

### Callback streams

Use `Zstd_Compress_Stream (Read, Write)` to produce one frame with a checksum by default or
`Zstd_Decompress_Stream (Read, Consumer, Max_Window_Bytes)` to decode one or
more frames. Both calls run synchronously. Each callback receives a buffer
valid for the duration of that call.

- `Read (Bytes : out Byte_Array; Count : out Natural)` fills up to
  `Bytes'Length` bytes starting at `Bytes'First`. Short reads are fine.
  Return zero only at EOF. A count larger than the buffer raises `Status_Error`.
- `Write (Bytes : Byte_Array)` receives the frame header, encoded blocks and
  optional checksum in order. The encoder uses 128 KiB blocks, retains match
  history across blocks, uses repeat offsets and omits the content size.
- `Consumer (Bytes : Byte_Array; Continue : in out Boolean)` receives nonempty
  blocks of up to 128 KiB. Set `Continue := False` to stop immediately.
  This skips validation of any remaining input.

The decoder accepts concatenated frames, skips skippable frames and verifies
content checksums when present. The usable history is limited to the
smaller of the frame window and `Max_Window_Bytes` (default 8 MiB).
The serial callback decoder can reserve the retained window plus 256 KiB
to decode directly into history. This applies up to 4 MiB, or up to 8 MiB
when the declared content size covers the window. A match beyond retained
history fails with `Invalid_Distance`.
Increase the limit for streams that use longer distances.

Codec errors raise `Zlib_Error`. Exceptions from callbacks propagate.
**Earlier blocks may already have been delivered when a later block, checksum
or frame fails.** Stage output until successful completion when you need
all-or-nothing publication.

### Levels, dictionaries and limits

`Level` ranges from −131072 through 22. Zero selects the default level 3.
The regular encoder uses the following `Zstd_Auto` mapping for all input
sizes, including streams whose final size is unknown.

| Level | Match search |
| --- | --- |
| Negative, 1–2 | `Zstd_Fast` |
| 0, 3–4 | `Zstd_Double_Fast` |
| 5 | `Zstd_Greedy` |
| 6–12 | `Zstd_Lazy` |
| 13–15 | `Zstd_Binary_Tree` |
| 16–22 | `Zstd_Optimal` |

At levels 9 through 12, select `Strategy => Zstd_Binary_Tree` explicitly
to keep using tree search. Automatic lazy search limits the number of
candidates it checks to improve throughput and can produce larger frames.

Fast search probes adjacent pairs of eight-byte prefixes. At negative
levels it skips at least the absolute level in bytes between pairs.
At −128 and below, fast search can skip Huffman coding when more than
seven eighths of the block remain literal and a 512-byte sample contains
more than 48 distinct values. A literal-only block of at least 16 KiB can
still compress a narrow half separately. This strategy can produce larger
frames on text. Use a milder negative level to retain literal coding.
Double-fast uses separate five-byte and eight-byte lookups and checks
for a longer match one byte ahead. Both skip more positions during
long runs of literals. These strategies prioritize
throughput and can produce larger frames than greedy or lazy parsing.
The window remains controlled by `Window_Log`. Speed, size and encoded
bytes can differ from the reference encoder and between releases.

`Zstd_Double_Fast` follows `Zstd_Fast` in the strategy enumeration.
Update exhaustive case statements and use strategy names for stored settings
because the ordinal positions of later strategies have changed.

Pass a record such as `Options => (Strategy => Zstd_Lazy, Window_Log => 20, others => <>)`.
An explicit strategy overrides automatic selection. `Zstd_Optimal` searches a bounded set of paths using estimated
bit costs. It estimates literal prices from block frequencies and updates
length and distance prices as it encounters matches. At levels 19–22 a
second pass learns prices from the first path's literals, literal runs,
match lengths and offset codes. It compares the longest match, a nearer
hash candidate and all three repeat codes. Blocks with up to
eight sequences use the predefined FSE tables when the offsets fit.
The serial encoder can reuse Huffman and sequence tables across blocks.
Fast and double-fast retain hash entries across blocks.
The other strategies keep a local index covering the preceding 128 KiB.
Larger windows add a bounded table of older positions. The table uses
up to 2 MiB for windows of 1 MiB or less, 4 MiB with a 2 MiB window and
8 MiB for wider windows. The encoder
checks each candidate against the live window before using it.
`Use_SIMD => False`
selects scalar match comparisons and copies. The Huffman reader unpacks
weight pairs in parallel. Vector instructions depend on compiler and target.

`Window_Log` ranges from 17 through 26, giving 128 KiB through 64 MiB of
history per encoder. Larger windows use sampled long-distance matches and
increase memory and search costs. Raise the decoder history limit as needed.
`Checksum => False` omits the frame checksum on encode. Decoders always check
present checksums. Set `Magicless => True` on both ends only when the enclosing
protocol specifies frames without the four magic bytes.

Pass the same `Dictionary` to both ends. Ordinary bytes supply raw history.
A formatted [Zstandard dictionary](https://www.rfc-editor.org/rfc/rfc8878.html#section-5)
supplies an ID, entropy tables, repeat offsets and history. An unavailable or
mismatched nonzero ID reports `Unsupported_Preset_Dictionary`. Raw dictionaries
have no ID. Retain the exact bytes with the compressed data. The encoder
uses up to one window of dictionary content.

`Zstd_Train_Dictionary (Samples, Content_Size, Status)` takes concatenated
representative bytes. Both the sample length and content budget must be at
least 16. The trainer divides the samples into regions and selects segments
of up to 256 bytes by the frequency of distinct four-byte strings. Each
selection removes covered features from later scores. Literal weights come
from the full sample. A match pass estimates literal length, offset and
match length distributions. Provide `Sample_Sizes => [1024, 2048]` for a
3072-byte input made from two samples to prevent matches or selection
windows crossing their boundary. Positive lengths must sum to the input
length. The formatted header is additional to the content budget.
Keep training material suitable
for distribution because the dictionary contains sample bytes.

To tune a dictionary, call
`Zstd_Optimize_Dictionary (Samples, Validation, Content_Size, Report, Status)`.
Use a separate nonempty validation sample. The trainer tries segment sizes
64, 128, 256 and 512 with greedy, lazy, binary-tree and optimal strategies
at level 3. It minimizes validation frame bytes, breaking ties in trial order.
Set `Options.Strategy` to `Report.Strategy` when using the returned dictionary.
Compare `Report.Encoded_Bytes` with `Report.Baseline_Bytes` before deploying.
A dictionary can increase size. Both figures exclude dictionary storage.

For repeated calls declare `Opt : Zlib.Zstd_Options;` and call
`Zlib.Zstd_Add_Dictionary (Opt.Dictionaries, Dict, Status)`. Check the status
before passing `Options => Opt`. The set owns a copy of the history and
parsed tables. Copies share immutable data. Adding to one copy leaves
other copies unchanged. The encoder uses the newest entry. On each frame
the decoder looks up the newest matching ID, using ID zero for raw history.
A missing nonzero ID fails. An explicit nonempty `Dictionary` overrides the
set. Keep only the dictionaries you need because each addition retains its
predecessors until the last referencing set goes out of scope.

`Max_Output_Bytes` applies across all frames and defaults to the largest
unsigned 64-bit value. The decoder rejects a known oversized frame up front
or stops before delivering the first block over budget. File and array calls
report `Insufficient_Memory`. Streaming calls raise `Zlib_Error`. The history
limit controls match distance independently of the output budget.

Set `Max_Frames` and `Max_Blocks` in `Options` to cap work across the stream.
Skippable frames count toward the frame limit. A positive `Max_CPU_Time`
measures decoder CPU time at fields and within sequence and match loops, excluding callbacks
and I/O. It can overshoot by a field, including one complete block. These
limits report `Cancelled` or raise `Zlib_Error` in streaming calls.
Set `Cancel` to a library-level function returning Boolean to request a
cooperative stop between fields and during match search or sequence decoding. The function must be safe to
call concurrently when using workers. It cannot interrupt blocked I/O.

`Max_Memory_Bytes` sets a conservative admission budget for codec storage.
Encoding allows 24 MiB plus the window per encoder. Decoding allows 3 MiB
plus four times the history cap per decoder. The checks also account for
frame batches, temporary output copies and seek entries where applicable.
Array output grows in blocks as the codec produces bytes. A declared
content size alone never reserves the entire destination. Parallel array
decoding checks the worker budget before starting additional tasks.
A low budget can reject an operation before the first block. The check is
an estimate, so use a separate process limit for a hard memory ceiling.
Caller arrays, callbacks, pre-existing dictionaries and cached objects
have separate lifetimes. Budget a workspace at preparation and an index
at opening. For prepared decoding, a per-call `Options.Max_Memory_Bytes`
also checks the decoder estimate using the history capacity passed to
`Zstd_Prepare`. A rejection occurs before reading any input and leaves the
workspace reusable. Both `Zstd_Train_Dictionary` and `Zstd_Add_Dictionary` accept
`Max_Memory_Bytes` separately. The former covers scratch and result copies.
The latter checks the resulting set including all earlier entries.
Allocation or memory budget failures report `Insufficient_Memory` in
status-returning calls.

### Background operations and caller storage

Declare `Job : Zlib.Zstd_Async;` and call
`Zlib.Zstd_Submit (Job, Zlib.Zstd_Encode, Input)` or use `Zstd_Decode`.
The worker owns a copy of the input. Poll `Zlib.Zstd_Ready (Job)` or call
`Zlib.Zstd_Wait (Job, Status)` directly to block and collect the array.
Check the status before using the bytes. A second submission before collection
or waiting on an idle job raises `Status_Error`. One owner can reuse the worker.
Finalization waits for outstanding work. Budget the input and result copies
and the worker stack separately from codec storage.

`Zstd_Compress_Arena (Input, Output, Arena, Produced, Status)` writes a
checksummed frame with a 128 KiB window, raw literals and predefined FSE
tables. It uses the arena for a hash table and up to 1024 matches per block.
Supply at least 16 bytes, preferably 128 KiB. Small buffers reduce the
number of available matches. Size the destination with `Zstd_Compress_Bound`.
The encoder uses fixed local tables and bit scratch on the stack. For levels,
dictionaries or tunable windows use a prepared workspace.

`Zstd_Decompress_Arena (Input, Output, Arena, Produced, Status)` borrows
an aliased, nonempty byte array as the complete history ring. Use distinct
arrays. Its length limits match distance. The call retains no pointer and
uses no growing history or output vector. The admission check counts the
arena length, decoder state and 128 KiB of block scratch. The decoder writes
directly into the output and reuses free history space for regenerated
literals. When that space is too small, allow up to 128 KiB of stack scratch
for literals, plus entropy tables, runtime overhead and caller buffers.
See [stack usage](STACK_USAGE.md).
Only use the output prefix on success. Prepared dictionaries are supported.

### Frame inspection and reusable storage

`Zstd_Inspect (Input, Info, Status)` scans the first complete frame, including
a skippable frame. It reports encoded and header sizes, block count, window,
dictionary ID and checksum flag. Use `Content_Size` only if `Size_Known`.
With `Header_Only => True`, only the header is required. Both encoded size
and block count stay zero. Inspection skips payloads and does not verify
their contents or checksums. Decoding checks compressed and decoded block
sizes against the smaller of the frame window and 128 KiB.
Known-length inputs include the content size by default. Set
`Emit_Content_Size => False` to omit it. Callback sources have unknown length.
Pass `Magicless => True` for explicitly magicless input.

`Zstd_Compress_Bound` returns a conservative 64-bit destination size, saturating
at `Unsigned_64'Last`. Supply the same worker count, frame size, seekable flag
and single-frame setting as the encoder. Explicit flushes can add overhead.

For repeated whole-buffer operations declare a `Zstd_Workspace` and call
`Zstd_Prepare (Space, Max_Window_Bytes)` once. Both `Zstd_Compress_Into` and
`Zstd_Decompress_Into` take `(Space, Input, Output, Produced, Status)` and
reuse reserved storage. The encoder uses the same match strategies and
entropy coding as the array API. Set `Options.Dictionaries` to use prepared
dictionaries. The explicit `Magicless` argument or option can omit magic,
and either `Checksum => False` setting disables the checksum.
The reserved encoding window ranges from 128 KiB to 64 MiB according to
the history capacity passed at preparation. A larger requested window
fails. Preparation accepts `Max_Memory_Bytes` and raises `Storage_Error`
if the requested reserve exceeds the budget.

The overloads `Zstd_Compress_Stream (Space, Read, Write)` and
`Zstd_Decompress_Stream (Space, Read, Consumer)` process a complete stream
incrementally in the same workspace. These are serial calls. They reuse
reserved heap buffers, use bounded block-local stack scratch and follow
the callback exception rules above. For resumable processing use a filter.
Short destination buffers in the array workspace API report `Insufficient_Memory` with zero produced.
Discard the destination on failure. Calls before preparation raise
`Status_Error`. Use one workspace per concurrent operation. `Zstd_Release`
frees storage early, and scope exit releases it automatically.

### Zstandard files

`Zstd_File (Input_Path, Output_Path, Max_Input_Bytes, Status)` compresses in
blocks and replaces the destination only on success.
`Zstd_File_To_Consumer (Input_Path, Max_Input_Bytes, Consumer, Decoded_Size, Status)`
uses the same block delivery rules with 8 MiB of match history. It reports
the byte count delivered before a data error. A requested early stop returns
`Ok` and includes the last delivered block in the count.

Both file helpers report errors through `Status_Code`. `Max_Input_Bytes` limits
plain input when encoding and compressed input when decoding. It does not cap
decoded size. `Zstd_File_64` and `Zstd_File_To_Consumer_64` accept 64-bit input
limits and dictionaries. The decoder also accepts `Max_Window_Bytes` and
`Max_Output_Bytes`. See [the file example](../examples/zstd_stream.adb).

### Parallel compression and seekable data

`Zstd_Compress` and `Zstd_File_64` default to one frame. Set `Workers` to 2–16
for parallel compression or `Seekable => True` to append a checksummed
[seek table](https://github.com/facebook/zstd/blob/dev/contrib/seekable_format/zstd_seekable_compression_format.md).
By default either option divides input into independent frames of `Frame_Size` plain
bytes (default 1 MiB). The last frame can be shorter. The writer emits frames
in input order, retains one input and result per active worker and keeps
12 bytes of index entries per seekable frame. Independent frames reset match
history. Ordinary sequential decoders skip the index.

For parallel compression into one frame pass `Workers => 2` and
`Options => (Single_Frame => True, others => <>)`. Each worker compresses
a 128 KiB block with up to 128 KiB of preceding input as match history.
Set `Independent_Blocks => True` to disable preceding input overlap.
Only the first block can use dictionary history. The workers use explicit
offsets and local entropy tables, so they can run concurrently.
The writer computes one optional checksum. Seekable output rejects
`Single_Frame` and `Magicless` with `Unsupported_Method`.

`Zstd_Decompress (Input, Status, Workers => 2)` scans frame boundaries,
reuses workers across batches and returns bytes in order. For one multi-block
frame without dictionaries or explicit cancellation, CPU or memory budgets,
workers try isolated decoding. Dependencies on earlier offsets, entropy
tables or history trigger serial decoding. Both paths verify frame checksums. Tight output limits can reduce concurrency. A positive
CPU budget selects serial decoding to account for all decoder CPU time.

Set `Options.Stream_Workers` to 2–16 for parallel file and callback
decoding with ordered delivery. The reader allows 2 MiB of read-ahead
and 8 MiB of decoded data per worker, up to 32 MiB and 128 MiB
respectively with 16 workers. A smaller memory budget reduces the
batch in steps of 2 MiB of input and 8 MiB of output down to 4 MiB
and 16 MiB. A large frame or tight budget can switch
the rest of the operation to serial decoding. An early stop skips remaining
delivery. Use the default single worker to minimize read-ahead.

`Zstd_Read_Range (Input, Offset, Length, Status)` reads an in-memory image.
`Zstd_Read_File_Range (Input_Path, Offset, Length, Status)` reads the index
and seeks to overlapping frames. Both use a zero-based 64-bit decoded offset,
check the selected frames and their optional index checksums, and return
exactly `Length` bytes on success. A zero-length range at EOF is valid.
Other out-of-bounds requests report `Invalid_Header`. Each checked entry must
cover exactly one frame. By default only overlapping frames are decoded.
Set `Verify_Index => True` on a direct read or when opening a cached index
to check every entry, including zero-output frames, sizes and checksums.
Verified opening uses an 8 MiB history limit and accepts prepared dictionaries.
Its memory check combines the decoder estimate (35 MiB) with the index
estimate (1 MiB plus 128 bytes per entry). Opening without verification
only charges the index. Subsequent reads budget their own decoder and output.
A cached read checks selected frames only. For parallel range extraction
set `Stream_Workers` above one. The calling task stages bounded frames and
merges results in order. Entries over 1 MiB compressed or decoded use serial
streaming, as do calls with cancellation, CPU or memory limits. All three range APIs accept `Options`.
Frame, block and decoder CPU budgets accumulate across the selected frames
of each request. Opening a cached index also accepts a maximum frame count,
memory budget and cancellation function.

For repeated reads declare a `Zstd_Seek_Index`. Call
`Zstd_Open_Index (Index, Input_Path, Status)` once and then
`Zstd_Read_Indexed (Index, Offset, Length, Status)` for each range. The handle
keeps the file open and caches frame boundaries for binary search. Keep the
file unchanged and use one caller at a time. `Zstd_Close_Index` or scope exit
releases both file and index. Reading a closed index reports `Input_File_Error`.

## Streaming API

```ada
type Filter_Type is limited private;
type Header_Type is (Default, Zlib_Header, GZip, Raw_Deflate);
type Flush_Mode is (No_Flush, Sync_Flush, Full_Flush, Finish);

Zlib_Error   : exception;
Status_Error : exception;

procedure Inflate_Init
  (Filter : in out Filter_Type;
   Header : Header_Type := Default);
procedure Inflate_Raw_File_Streaming
  (Input_Path, Output_Path : String;
   Status : out Status_Code);

function Is_Open
  (Filter : Filter_Type)
   return Boolean;

procedure Translate
  (Filter   : in out Filter_Type;
   In_Data  : Ada.Streams.Stream_Element_Array;
   In_Last  : out Ada.Streams.Stream_Element_Offset;
   Out_Data : out Ada.Streams.Stream_Element_Array;
   Out_Last : out Ada.Streams.Stream_Element_Offset;
   Flush    : Flush_Mode := No_Flush);

procedure Flush
  (Filter   : in out Filter_Type;
   Out_Data : out Ada.Streams.Stream_Element_Array;
   Out_Last : out Ada.Streams.Stream_Element_Offset;
   Flush    : Flush_Mode := No_Flush);

function Stream_End
  (Filter : Filter_Type)
   return Boolean;

procedure Close
  (Filter       : in out Filter_Type;
   Ignore_Error : Boolean := False);
```

For one-shot and streaming inflate, `Default` auto-detects zlib, gzip, or raw
Deflate input. Streaming `Default` waits for two prefix bytes, selects gzip for
`1F 8B`, zlib for a syntactically valid zlib CMF/FLG pair, and raw Deflate
otherwise. Gzip input accepts concatenated members by default in both one-shot
and streaming gzip modes. `Zlib_Header` accepts a zlib wrapper, Deflate payload,
and Adler-32 trailer. `GZip` accepts gzip member syntax and validates
CRC32/ISIZE. `Raw_Deflate` accepts a Deflate payload with no wrapper, no
trailer, and no checksum validation. It is available through both
`Inflate_With_Header` for complete buffers and `Inflate_Init` for streaming
input. `Deflate_Stored`, `Deflate_Fixed`,
`Deflate_Dynamic`, and `Deflate` all produce zlib-wrapped output.

`Status_Error` means lifecycle misuse. `Zlib_Error` means malformed,
truncated, unsupported, or validation-failed compressed data. See
`docs/STREAMING.md` and `docs/ERRORS.md` for the complete contract.

## Streaming compression API

`Deflate_Init` supports zlib, gzip, and raw Deflate output. Each format
supports `Mode => Stored`, `Fixed`, `Dynamic`, or `Auto`. Choose
`Header => Zlib_Header` or `Default` for zlib, `GZip` for gzip, or
`Raw_Deflate` for Deflate blocks without a wrapper or trailer.

`Mode => Auto` is deterministic and block-local: each buffered block is scored
as Stored, Fixed, and, for levels 2 through 9, Dynamic before any bytes for that
block are emitted. The smallest valid candidate is emitted, with equal scores
resolved by the Stored, then Fixed, then Dynamic tie-breaker.

The one-shot wrapped and raw Auto APIs are routed through the same bounded
streaming compression engine, so they use the same block-local scoring policy
instead of a whole-stream smallest-output search.

`Deflate_Dynamic` also uses this maintained streaming compression engine for
explicit Dynamic output, so large one-shot Dynamic inputs are emitted as a
bounded dynamic-Huffman block sequence instead of through the older single-block
Dynamic encoder.

```ada
type Compression_Filter_Type is limited private;

procedure Deflate_Init
  (Filter : in out Compression_Filter_Type;
   Header : Header_Type := Zlib_Header;
   Mode   : Compression_Mode := Auto);

function Is_Open
  (Filter : Compression_Filter_Type)
   return Boolean;

procedure Compress
  (Filter   : in out Compression_Filter_Type;
   In_Data  : Ada.Streams.Stream_Element_Array;
   In_Last  : out Ada.Streams.Stream_Element_Offset;
   Out_Data : out Ada.Streams.Stream_Element_Array;
   Out_Last : out Ada.Streams.Stream_Element_Offset;
   Flush    : Flush_Mode := No_Flush);

procedure Compress_Flush
  (Filter   : in out Compression_Filter_Type;
   Out_Data : out Ada.Streams.Stream_Element_Array;
   Out_Last : out Ada.Streams.Stream_Element_Offset;
   Flush    : Flush_Mode := No_Flush);

function Compress_Stream_End
  (Filter : Compression_Filter_Type)
   return Boolean;

procedure Compress_Close
  (Filter       : in out Compression_Filter_Type;
   Ignore_Error : Boolean := False);
```

`Compress` consumes input incrementally. Zlib output emits a zlib header,
Deflate blocks, and a big-endian Adler-32 footer. Gzip output emits the
deterministic minimal gzip header, raw Deflate blocks, and a little-endian
CRC32/ISIZE trailer. Stored mode emits stored blocks. Fixed mode emits
fixed-Huffman blocks with low-effort bounded LZ77 matches. Dynamic mode emits
dynamic-Huffman blocks using default-effort bounded LZ77 matches and per-block
Huffman tables. All supported streaming modes support one-byte output buffers.
`Compress_Flush` drains pending output and finalizes the stream when called with
`Flush => Finish`.

Supported streaming compression combinations are `Header => Default/Zlib_Header/GZip/Raw_Deflate`
with `Mode => Stored/Fixed/Dynamic/Auto`. Raw Deflate emits payload bytes only,
with no wrapper or trailer. Calls before initialization or after
`Compress_Close` raise `Status_Error`. After `Compress_Stream_End = True`,
`Compress_Flush` with `No_Flush` or `Finish` is idempotent and returns no output;
`Compress_Flush` with `Sync_Flush` or `Full_Flush` raises `Status_Error`.
`Compress` with empty input and `No_Flush` or `Finish` is also idempotent, while
`Compress` with additional non-empty input, `Sync_Flush`, or `Full_Flush` raises
`Status_Error`. `Deflate_Init` is always a full reset and may be used to recover
from open, failed, completed, or closed compression state.
`Compress_Stream_End` returns `True` only after the final Deflate block,
active wrapper trailer, and all pending output bytes are fully emitted and
drained. See `docs/STREAMING_COMPRESSION.md` for the complete lifecycle
contract.

## Release boundary notes

Consumers should depend on `with Zlib;` only. The following child packages are
implementation units and may change without a public API bump:

```text
Zlib.Bits
Zlib.Bit_Writer
Zlib.Deflate_Tables
Zlib.Dynamic_Compress
Zlib.Fixed_Compress
Zlib.Huffman
Zlib.Huffman_Builder
Zlib.Raw_Inflate
Zlib.Sliding_Window
Zlib.Stream_Bits
Zlib.Stream_Inflate
Zlib.Wrapper
```

Zlib's Adler-32 trailer and preset-dictionary DICTID calculation is supplied by
`CryptoLib.Checksums` internally; it is not re-exported by the root `Zlib`
package.

## Wrapper contract

`Inflate` and `Inflate_Auto` detect zlib, gzip, or raw Deflate input.
`Inflate_With_Header` and streaming `Inflate_Init` use the same detection
with `Header => Default`. A concrete header (`Zlib_Header`, `GZip`, or
`Raw_Deflate`) accepts only the selected format. Gzip decoding accepts
concatenated members unless you select `GZip_Mode => Single_Member`.

For streaming compression, `Deflate_Init` uses `Zlib_Header` when you omit
`Header` or pass `Header => Default`.

`Inflate_Limited (Input, Header, Max_Output_Bytes, Status)` decodes like
`Inflate_With_Header` but stops once the decoded bytes would exceed
`Max_Output_Bytes`, returning an empty array with `Insufficient_Memory`. Use it
for untrusted input whose decoded size must stay bounded. `Header => Default`
auto-detects the wrapper; gzip input uses the multi-member policy.

`LZ4` checks each decoded block against the frame’s declared block maximum.
Only linked blocks can refer to earlier output. Empty raw blocks are legal
and their checksums are verified when present. `Brotli` requires exactly one
complete stream and reports `Invalid_Block_Type` for trailing bytes.

Use a concrete `Inflate_With_Header` mode when a caller knows it has gzip or raw
Deflate data and wants strict boundaries:

```ada
Decoded := Zlib.Inflate_With_Header (Input, Zlib.GZip, Status);
Decoded := Zlib.Inflate_With_Header (Input, Zlib.Raw_Deflate, Status);
```

| Output format | One-shot compression | File compression | Streaming `Header` |
| --- | --- | --- | --- |
| zlib | `Deflate` | `Deflate_File` | `Zlib_Header` or `Default` |
| gzip | `GZip` | `GZip_File` | `GZip` |
| raw Deflate | `Deflate_Raw` | `Deflate_Raw_File` | `Raw_Deflate` |

`Deflate_Stored`, `Deflate_Fixed`, `Deflate_Dynamic`, and their file helpers
also emit zlib-wrapped streams.

## Streaming compression public API

Streaming compression is exposed only through the root `Zlib` package:

- `Compression_Filter_Type`
- `Deflate_Init`
- `Is_Open`
- `Compress`
- `Compress_Flush`
- `Compress_Stream_End`
- `Compress_Close`

`Deflate_Init` opens or resets a compression filter. Select the output
format with `Header` as shown in the [wrapper table](#wrapper-contract).
Use `Mode` to choose a block strategy or `Level` to set compression effort.

`Compress` feeds uncompressed input and emits compressed output. `In_Last` is
the last consumed input index. `Out_Last` is the last produced output index.
Callers must continue with any unconsumed input suffix when an output buffer is
small.

`Compress_Flush` drains pending compressed output. `Flush => Finish` emits the
final Deflate block and the active wrapper trailer; raw Deflate has no trailer.
Call it until
`Compress_Stream_End` returns true.

`Compress_Close` closes the filter. It reports incomplete or failed streams via
`Zlib_Error` unless `Ignore_Error => True` is used. Exception cleanup should use
`Ignore_Error => True`.

No internal child package is part of the release contract for streaming
compression consumers.

## Raw dynamic compression note

`Raw_Deflate` supports `Stored`, `Fixed`, `Dynamic`, and `Auto`. Raw output contains only Deflate
blocks. `Auto` uses the same block-local policy for all three formats. `Deflate` and
`Deflate_File` emit zlib streams. `GZip` and `GZip_File` emit gzip streams.

## Raw one-shot bridge

`Deflate_Raw` is the public one-shot raw Deflate compression bridge. It supports `Mode => Stored`, `Mode => Fixed`, `Mode => Dynamic`, and `Mode => Auto` and is internally routed through the same raw streaming compression engine used by `Deflate_Init (Header => Raw_Deflate, Mode => ...)`. Its output is Deflate block data only: no zlib CMF/FLG bytes, no Adler-32 footer, no gzip header, no CRC32 trailer, and no ISIZE trailer. The output is intended only for containers or protocols that provide their own framing and integrity checks.

`Deflate_Raw_File` streams the input and publishes the staged file after successful compression. Missing inputs report `Input_File_Error`; output failures report `Output_File_Error`; compression failures remain status-based and do not leak streaming exceptions. `Deflate`, `Deflate_Stored`, `Deflate_Fixed`, `Deflate_Dynamic`, and `Deflate_File` remain zlib-wrapped APIs. `GZip` and `GZip_File` remain gzip-wrapped APIs.

`Deflate_Raw_File_Size` runs the selected raw compression mode without writing output and reports the exact byte count that would be emitted. `Deflate_Raw_File_To_Stream` writes raw `Stored`, `Fixed`, `Dynamic`, or `Auto` Deflate into an already-open `Ada.Streams.Stream_IO.File_Type` and reports the number of payload bytes written. `Stored_Raw_Deflate_Size` and `Deflate_Raw_Stored_File_To_Stream` remain compatibility helpers for stored-block container writers. These helpers are intended for container formats such as ZIP that own the surrounding file layout and need raw Deflate payloads after their own headers.

## Raw Deflate public API

Raw Deflate compression is exposed only through the root `Zlib` package:

- `Deflate_Raw (Input, Mode, Status)`
- `Deflate_Raw_File (Input_Path, Output_Path, Mode, Status)`
- `Deflate_Raw_File_Size (Input_Path, Mode, Compressed_Size, Status)`
- `Deflate_Raw_File_To_Stream (Input_Path, Output, Mode, Compressed_Size, Status)`
- `Stored_Raw_Deflate_Size (Uncompressed_Size, Compressed_Size)`
- `Deflate_Raw_Stored_File_To_Stream (Input_Path, Output, Compressed_Size, Status)`
- `Deflate_Init (Filter, Header => Raw_Deflate, Mode => ...)`
- `Inflate_Raw (Input, Status)`
- `Inflate_Raw_File (Input_Path, Output_Path, Status)`
- `Inflate_Raw_File_Streaming (Input_Path, Output_Path, Status)`
- `Inflate_With_Header (Input, Header => Raw_Deflate, Status)`
- `Inflate_Init (Filter, Header => Raw_Deflate)`

`Raw_Deflate` is wrapper-strict. Raw output has no checksum trailer and must not
be passed to zlib or gzip inflate paths. One-shot and streaming inflate
`Default` auto-detect wrappers. `Inflate_Auto` is an explicit alias for the
same one-shot lightweight wrapper discrimination.

## Raw Deflate release hardening

Raw Deflate compression is release-hardened by `zlib_raw_release_tests`,
`zlib_raw_cross_wrapper_conformance_tests`, the raw examples, and the raw tools. Raw Deflate
inflate convenience APIs are covered by `zlib_inflate_raw_api_tests`. The contract remains
unchanged: `Deflate` and `Deflate_File` emit zlib-wrapped streams, `GZip*` APIs emit gzip-wrapped
streams, `Deflate_Raw*` APIs emit raw Deflate blocks only, `Inflate_Raw*` APIs consume raw
Deflate payloads only, `Seven_Zip_Stored*` APIs emit Copy-coder `.7z` archives including
header-only directory entries and solid stored file-list archives with no-stream directory
entries, `Seven_Zip_Deflate*` APIs emit Deflate `.7z` archives, `Seven_Zip_BZip2*` APIs emit
BZip2 `.7z` archives, `Seven_Zip_LZMA*` APIs emit LZMA `.7z` archives, `Seven_Zip_LZMA2*` APIs
emit LZMA2 `.7z` archives with valid compressed or uncompressed chunks, `Seven_Zip_Filtered`
emits single-entry compressed filtered `.7z` archives, `Seven_Zip_Method_Graph` emits low-level
single-entry non-encrypted method-graph `.7z` containers from caller-supplied packed stream
bytes, `Extract_Seven_Zip*` APIs extract those supported native 7z layouts including LZMA2
reset/properties, state-reset, state-continuing chunks, native PPMd
empty/repeated-symbol/root-symbol/periodic-prefix, stock-7z multi-block streams with LZMA encoded
headers, stock-7z no-stream empty-file entries, stock-7z BCJ+PPMd filter chains, and BCJ2 graphs
with Copy, PPMd, or supported main pre-coders, `Seven_Zip_PPMd`, `Seven_Zip_PPMd_File`, and
`Seven_Zip_PPMd_Files` emit native PPMd 7z archives for this crate's extractor without calling
local `7z`, ZIP BZip2, ZIP-LZMA streams, and Zstandard creation and unencrypted extraction for
classic and ZIP64 metadata are in-process, `ZIP`/`ZIP_File`/`ZIP_Files` emit ZIP archives,
`Inflate`, `Inflate_Auto`, `Inflate_With_Header` with `Header => Default`, and streaming
`Inflate_Init` with `Header => Default` auto-detect zlib/gzip/raw input, gzip input accepts
concatenated members unless `GZip_Mode => Single_Member` is requested, and concrete inflate modes
remain wrapper-strict. `Auto` remains deterministic and block-local.

## Gzip metadata API

`GZip_Metadata` is an optional gzip-header metadata object. Use
`No_GZip_Metadata` for deterministic minimal gzip output, or set individual
fields with `Set_Name`, `Set_Comment`, `Set_MTime`, `Set_XFL`, `Set_OS`,
`Set_Extra`, and `Set_Header_CRC`.

`Set_Extra` enables FEXTRA and stores binary extra data exactly. Lengths above
65,535 bytes mark the metadata invalid. `Set_XFL` writes the gzip XFL byte; the
default remains zero. The default OS byte remains 255. FHCRC covers every header
byte emitted before the FHCRC field, including FEXTRA, FNAME, and FCOMMENT.

The existing `GZip` and `GZip_File` overloads are unchanged. New overloads accept
metadata explicitly:

```ada
function GZip
  (Input    : Byte_Array;
   Mode     : Compression_Mode;
   Metadata : GZip_Metadata;
   Status   : out Status_Code)
   return Byte_Array;

procedure GZip_File
  (Input_Path  : String;
   Output_Path : String;
   Mode        : Compression_Mode;
   Metadata    : GZip_Metadata;
   Status      : out Status_Code);

procedure Deflate_Init
  (Filter   : in out Compression_Filter_Type;
   Header   : Header_Type := Zlib_Header;
   Mode     : Compression_Mode := Auto;
   Metadata : GZip_Metadata);
```

Metadata is valid only with `Header => GZip`. For zlib and raw Deflate output,
non-default metadata raises `Status_Error` in the streaming API and maps to a
deterministic non-`Ok` one-shot status.

## Gzip multi-member inflate

The default gzip inflate APIs accept concatenated gzip members. The existing
`Inflate_With_Header (Input, GZip, Status)` overload and streaming
`Inflate_Init (Filter, Header => GZip)` validate every member and return or
emit the byte concatenation of their decoded payloads.

Use the explicit overload when a caller needs to force a member policy:

```ada
Decoded := Zlib.Inflate_With_Header
  (Input     => Concatenated_GZip,
   Header    => Zlib.GZip,
   GZip_Mode => Zlib.Multi_Member,
   Status    => Status);
```

Pass `GZip_Mode => Zlib.Single_Member` to reject bytes that follow the first
validated gzip member.

Streaming callers use the three-argument `Inflate_Init` overload:

```ada
Zlib.Inflate_Init
  (Filter    => Filter,
   Header    => Zlib.GZip,
   GZip_Mode => Zlib.Multi_Member);
```

Each gzip member is independently validated. `Stream_End` is true only after
`Finish` establishes that the complete logical gzip stream is complete.

## Streaming compression flush modes

`Sync_Flush` forces currently buffered compression input into the Deflate stream without ending it. It finishes the current block as non-final and emits an empty non-final stored block on a byte boundary. `Full_Flush` also discards compression history in dictionary sessions. `Sync_Flush` retains it. Neither mode emits zlib/gzip trailers, and `Compress_Stream_End` remains `False` until `Finish`. Flush output may require repeated drain calls with small output buffers. `Finish` after a partially drained flush completes the pending flush work and then finalizes the stream. After stream end, `Sync_Flush` and `Full_Flush` are lifecycle misuse and raise `Status_Error`. Streaming inflate treats `Sync_Flush` and `Full_Flush` as `No_Flush`; Deflate flush markers are ordinary stored blocks.

## Compression levels

The public compression-level API is now available alongside the exact mode API:

```ada
type Compression_Level is range 0 .. 9;
Default_Level : constant Compression_Level := 6;
```

`Compression_Level` is a convenience policy for broad compressor effort. Use
`Compression_Mode` when a test or consumer requires exact `Stored`, `Fixed`,
`Dynamic`, or `Auto` behavior. Use `Compression_Level` when a caller wants a
stable broad effort setting.

The level mapping is deterministic and intentionally conservative:

- `Level => 0` maps to `Mode => Stored`.
- `Level => 1` maps to `Mode => Fixed` with low bounded matcher effort.
- `Level => 2 .. 3` maps to `Mode => Auto` with greedy matching.
- `Level => 4 .. 7` maps to `Mode => Auto` with conservative lazy matching.
- `Level => 8 .. 9` maps to `Mode => Auto` with bounded optimal parsing and the highest matcher effort.

Because the compressor has conservative lazy matching and bounded block-local
optimal parsing but no whole-stream block scoring, adjacent levels may still
produce identical output. Every public level must emit valid output.

Level overloads exist for one-shot zlib, gzip, and raw Deflate compression, file helpers, and streaming `Deflate_Init`. Level selection does not change wrapper semantics: `Deflate` still emits zlib, `GZip` still emits gzip, and `Deflate_Raw` still emits raw Deflate blocks only.

## Preset dictionary APIs

Zlib preset dictionaries are explicit and zlib-wrapper-only. Use
`Deflate_With_Dictionary` or `Deflate_Set_Dictionary` to emit a zlib stream
with the `FDICT` flag and a big-endian `DICTID` equal to
`Adler-32(Dictionary)`. Use `Inflate_With_Dictionary` or
`Inflate_Set_Dictionary` to provide the matching dictionary before Deflate
payload decoding begins.

Dictionaries are not supported for `Header => GZip` or
`Header => Raw_Deflate`; the streaming dictionary setters raise
`Status_Error` for those wrappers. Missing dictionaries report
`Unsupported_Preset_Dictionary`; wrong DICTIDs report `Invalid_Checksum`.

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

## Public bound utilities

The root `Zlib` package exposes conservative output-size bounds for callers that need to preflight or preallocate buffers before choosing an output path. Adler-32 and CRC-32 checksum calculation are internal zlib integrity behavior backed by `CryptoLib.Checksums`; consumers that need standalone checksum routines should use cryptolib directly.

```ada
function Deflate_Bound
  (Input_Length : Natural)
   return Natural;
function GZip_Bound
  (Input_Length : Natural)
   return Natural;
function Deflate_Raw_Bound
  (Input_Length : Natural)
   return Natural;
```

`Deflate_Bound`, `GZip_Bound`, and `Deflate_Raw_Bound` return conservative output-size bounds for the package's zlib, minimal-gzip, and raw-Deflate one-shot compression outputs. They are intended for callers that need to preflight or preallocate buffers before choosing an output path. The bounds are intentionally not exact compressed sizes, and they saturate at `Natural'Last` instead of overflowing for extreme input lengths.
