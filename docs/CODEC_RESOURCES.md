# Codec and archive resource inventory

This groups overloads in [the public API](../src/zlib.ads) by how they
consume data. A caller-owned input array is already resident. An array
result requires space for its entire contents. A byte count limits logical
data and can be much smaller than the peak allocation. See the [stack
measurements](STACK_USAGE.md) and [heap measurements](HEAP_USAGE.md).

## Codecs

| Entry points | Input and output limits | Retained data |
| --- | --- | --- |
| Deflate, gzip and raw array variants, including dictionary and member calls | Array bounds, encoder bound functions, explicit output cap on Inflate_Limited | Input view, working tables and whole result |
| Deflate_Init, Inflate_Init, Compress, Translate, flush and close, streaming files | Caller slices or file buffers. Caller counts cumulative bytes | Blocks, pending bits and 32 KiB history where needed. Dictionary compression copies the last 32 KiB |
| Ordinary Deflate, Inflate and gzip file wrappers | File and array size limits | Bounded reads and staged output, including metadata and multiple gzip members. Raw file-to-stream helpers send bytes to the supplied stream |
| Zstandard arrays and async jobs | Array bounds and Zstd_Options | Whole result. An async job also owns a copy of the input |
| Zstandard callbacks, files, filters and Into calls | Output, window, memory, frame, block and time limits depend on overload | History, frame scratch and worker batches. Prepared workspaces retain buffers across calls |
| Zstandard arenas, indexes and range reads | Caller buffers or range length plus configured limits | Arena storage, or index, cache and selected frames. Verification can decode additional frames |
| Zstandard dictionary training, optimization and sets | Sample, dictionary and target sizes | Samples, search tables and dictionary bytes |
| LZMA_Alone_Compress | Input array length | Two 64 KiB blocks, hash and probability tables, output vector and result |
| LZ4, Brotli and LZMA-alone array decoders | Max_Output_Bytes | Complete result plus decoder state |
| LZ4, Brotli and LZMA-alone callback decoders | Max_Output_Bytes, optional Max_Window_Bytes for LZMA-alone | LZ4 block and history, Brotli ring and trees, LZMA dictionary ring and probabilities |
| BZip2 and XZ callback decoders | Max_Output_Bytes, XZ also has Max_Block_Bytes and Max_Index_Bytes | BZip2 inverse transform and 16 KiB drain, XZ chunk, dictionary history, transforms and index |
| File_To_Consumer variants | Compressed file cap, decoded cap where provided | Corresponding callback decoder and read buffer |
| LZ4_Compress, Brotli_Compress, XZ_LZMA2, XZ and legacy standalone file encoders | Array or file bounds, XZ decode cap where supplied | Entire result, plus codec state. Standalone XZ and BZip2 file encoders use the callback pipeline |
| Compress_Stream and Compress_File | Input count or file input cap | See job storage below |
| Process_Stream | 64-bit input and output totals, workspace, Natural-sized XZ block and index caps | Reserves the job batch before reading and returns Codec_Usage |
| Deflate_Raw_Stream | Caller counts transfers. Optional memory limit of 8 MiB per configured worker and cancellation polling | Per worker, one 32 KiB input, preceding history, Deflate state and pending block |

Each of up to 16 jobs holds input (64 KiB by default), codec tables and encoded data.
LZ4 holds preset or linked history. Brotli keeps the selected window. XZ spools index batches to disk.

The XZ array writer retains a 65,536-entry hash table and one link per
byte for hash chains or two for binary trees up to the configured dictionary size in `XZ_Workspace`. The table
grows to fit the largest request so far. The encoder appends chunks directly
to the result vector. Active encoders keep a fixed 64 KiB coding buffer and
length prices with the models. Price storage ranges from 1 to 32 KiB,
depending on the finder and PB. The default uses 4 KiB.
Full-chunk parsing reserves 2 MiB more for 65,536 path nodes. For custom
dictionaries the match table rounds up to the enclosing power of two.
`XZ_Filter_Size` includes the encoding or decoding scratch, a plain block,
the index cap plus 32 bytes and either the encoded bound or 65,542 bytes
of compressed chunk staging for decode. Raw decoding retains a dictionary
plus 2 MiB and 16 bytes in place of a decoded block. Prepared batch workers
use separate arena slices. Task creation occurs during pool preparation.
The managed step decoder retains its largest arena until finalization.
Early XZ output uses the raw history bound plus a 2 MiB + 64 byte conversion
buffer, filter and checksum state and alignment space. Its size is independent
of the block length. Checkpoints require separate caller storage.
`XZ_Parallel_Size` reserves the index cap plus 32 bytes and one plain block,
the compressed bound plus 64 KiB and one codec arena per prepared worker.
`XZ_Verified_Stream` stages decoded data on disk up to Max_Temporary_Bytes.
A mid-block parallel checkpoint uses separate caller storage for the
pending block, index, stream header, counts and CRC.
Automatic checkpoint creation holds one early decoder arena and one snapshot.
Incremental mode holds a second snapshot for comparison and emits changed
64-byte groups between anchors spaced eight snapshots apart.
Each directory entry uses eight offset bytes, eight bitmap bytes per 4 KiB
page and the nonzero 64-byte groups of the snapshot. Include an 84-byte footer.
The offset table uses a temporary spool during creation. `XZ_Verified_Into`
requires a caller-owned early decoder arena plus the full output capacity.
Each active saved range budgets one snapshot plus one decoder arena.
A reusable reader can reserve another snapshot for its shared cache.
History-preserving raw push workers each stage the preceding dictionary
suffix with up to 15 alignment bytes and the new input block.
Adaptive width changes the batch size within the prepared pool. Raw preset encoding
reserves the dictionary-sized suffix and extra match links. Single-block
parallel encoding retains models and links in the workspace per active
worker and stages one set of compressed results per call. Periodic tuning
adds Trial_Budget for the sample output and scratch.
Fragment recovery reserves the indexed plain and packed sizes plus 1 MiB for scratch,
in addition to the directory and block table. Checked header or Delta repair
requires room for two further plain buffers and up to three padding bytes.
`XZ_Code_Into` places models and links in the supplied arena for encoding
and uses the output as decode history. The size query includes alignment.
Filtered arena encoding also reserves one plain block. Push decoding stages
one encoded chunk, decoded block history and bounded index records in serial
mode. Parallel push sessions queue up to one block per worker across calls.
Recovery with reporting, strict checking or a nondefault policy also opens
a directory when available.
File recovery grows a 64 KiB buffer up to twice the block limit plus
64 KiB and verifies a decoded candidate before delivery.
The disk index uses 40 temporary file bytes per block plus resident stream metadata.
Version 4 sidecars use 64 fixed bytes, 32 per stream and 40 per block.
Version 5 uses 64 fixed bytes, 48 per stream, 40 per block and an eight-byte
CRC field per page of up to 64 rows. A lookup reads at most 2,568 page bytes.
The default indexed XZ reader stores one descriptor per block. Budget 64 KiB plus 48 bytes per block record
and 64 bytes per persistent stream record plus any owned image snapshot,
including overlapping tables during growth, twice the result size and
1 MiB plus the largest selected decoded block per active worker.
`XZ_Seek_Index` caches history between reads and evicts excess capacity
when the next read needs that space. A short range can still require decoding a large
block. Bound that work with `Max_Block_Bytes`.
Batched verified reads reserve 1 MiB plus twice the selected block size
per concurrent miss for history and verified output, plus the base and index.
The optional FIFO or LRU cache evicts blocks under budget pressure. Caller-supplied
output buffers are excluded. Session statistics count retained input and
history capacity separately from transient worker, model and index memory.

Reservations count planned workspace, including transient growth. They exclude
caller buffers, runtime overhead and disk spools. They are conservative and
can reject a job whose actual allocation would be smaller. The XZ estimate
uses the configured block and index maxima. Choose both when setting a
memory ceiling. An early stop skips unread trailers.

For XZ callback decoding let B be the smaller of the block and output
limits and I the index cap (also bounded by input in `Process_Stream`).
Reserve 1 MiB + 6I, then add 2B for serial decoding or 2 MiB + 12B per
parallel worker for staging, vector growth, history and decoded bytes.
For `Process_Stream` encoding, reserve 1 MiB plus the larger of 16 MiB
and 16 times `XZ_Block_Bytes` per worker for hash chains. Use 24 times
the block size for binary trees and adaptive selection, with the same minimum.
Use [memory planning](API.md#memory-planning) to select settings before reading.

The [worker audit](HEAP_USAGE.md#worker-batches) covers encoders with
1, 2 and 16 workers. At width 16, observed heap peaks for raw Deflate,
independent LZ4, BZip2 and XZ fit within their respective 128, 33, 97
and 257 MiB workspace budgets. The probes track GNAT allocation requests.
Transfer counts, measured peaks and preflight reservations are distinct.

## Archives

| Entry points | Reads and memory | Limits and stopping |
| --- | --- | --- |
| ZIP, ZIP_File, ZIP_Files and external payload helpers | Array results retain the image. File jobs stream into temporary payloads and drain in order | Up to 16 independent file jobs. Archive_Limits on typed ZIP_Files includes the worker batch and live temporary payloads |
| Seven_Zip writers, encryption, filters, graphs and volumes | Unencrypted codec file lists spool packed data. Copy folders also spool. Encrypted, graph, level-specific, single-file and volume helpers may retain images | Up to 16 independent jobs in Seven_Zip_Files. Solid folders remain serial |
| ZIP and 7z listing, counting and extraction | ZIP uses a central record window of up to 196,651 bytes. Multipart 7z listing and file extraction seek across parts. Returned catalogues retain all entries. Supported ZIP codecs stream from files. 7z file, file-list and directory extraction spool the current folder. `Extract_Seven_Zip_File` and `Extract_Seven_Zip_Files` decode every requested member once to check it before writing, and decode a folder again when the list spans several. Linear branch and Delta filters retain incomplete instructions and history. Linear 7z AES folders decrypt in chunks. BCJ2 spools graph inputs and merges 16 KiB chunks. Encrypted ZIP spools decrypted compressed chunks before decoding | Archive_Limits applies to directory extraction and typed file-list writes. Cancel overloads poll between members and during supported ZIP transfers |
| CAB | Path calls hold the catalogue, volume extents, one compressed block, block scratch and 32 KiB MSZIP history or up to 2 MiB Quantum/LZX history | The callback can stop early. Path calls accept Archive_Limits. Array results retain the selected output |
| ar, cpio, ISO 9660 and RAR 4/5 file readers | Disk headers or directory extents, names and returned catalogue. RAR compression adds a dictionary and codec tables or PPMd model. Solid extraction replays earlier members. Encrypted RAR stages output up to Max_Temporary_Bytes before delivery. Split RAR keeps one input volume open at a time. Supported payloads stream to consumers | Consumer can stop. RAR accepts Archive_Limits |
| Tarlib adapters | Caller-owned streams and codec buffers. XZ and BZip2 use a 4 KiB handoff | Source.Finish validates through EOF. Scope exit releases the worker |

## Failure and completion

One-shot and file calls return a status. Check it before using the result.
Resource failures use Insufficient_Memory. Archive cancellation uses
Cancelled. For callback decoders that expose Continue, clearing it requests
successful early termination and skips validation of the unread suffix.
Callbacks may already have seen output when a subsequent integrity check
fails. Explicitly finish resumable filters and close them. They use
exceptions for lifecycle or data failures. See [errors](ERRORS.md) and
[callback codecs](API.md#callback-codecs) for the individual contracts.

ZIP splitting preserves catalogue order. Reordered catalogues require
a sortable 64-bit local offset per entry. Ordered catalogues use the
record window and per-disk offsets. For external 7z properties, packed
additional streams and decoded metadata use heap-backed arrays. The main
payload remains seekable.

ZIP64 splitting copies extensible data in chunks of up to 65,536 bytes.
A displaced ZIP64 record can require searching backwards through that data.

ZIP and 7z directory extraction indexes normalized member paths during
validation. File-based ZIP extraction reserves 512 bytes per entry plus
twice the name length in bytes against `Max_Memory_Bytes` for this index.
It releases the index before decoding members.

ZIP and 7z directory extraction retains paths and attributes for explicit
directories until their children are complete. Streaming Swap2 and Swap4
stages carry up to one or three trailing bytes respectively across chunks.

File readers scan a 7z prefix in overlapping 64 KiB windows up to the
array index limit. A missing signature can require scanning the whole file.
For multi-folder encoded headers the reader buffers the packed header
streams and assembles the decoded fragments in order. The ZIP64 reader
searches backwards in blocks for a shifted end record with variable-length
extension data.

### Multi-stream 7z extraction

Each BCJ2 merge adds three packed streams to a connected folder. The
file extractor decodes inputs into temporary spools in dependency order. The
merge reads 16 KiB per input and flushes up to 64 KiB of output at a time.
Intermediate files are discarded after their last consumer. A release
run of `codec_interop_check --directory` with stock 7-Zip BCJ2, LZMA2
and two LZMA branches, each with a 1 MiB dictionary, used 9,212 KiB peak
RSS at 5,600,000 output bytes and 9,604 KiB at 67,200,000 bytes. Both
outputs matched the originals. These measurements include runtime overhead
and depend on the platform. Disk usage grows with the intermediate streams.
