# Errors and status codes

One-shot APIs and callback codecs such as `XZ_Decompress_Stream` report
errors through `Status_Code`. Stateful stream filters raise `Status_Error`
or `Zlib_Error`.

## One-shot `Status_Code`

| Status | Meaning |
| --- | --- |
| `Ok` | Operation completed successfully. |
| `Invalid_Header` | zlib header is malformed or fails wrapper validation; for a ZIP, a central-directory record does not fit the directory its end record declares (truncated, wrong signature, or name/extra/comment lengths running past it). |
| `Unsupported_Method` | zlib/gzip compression method is not Deflate. |
| `Unsupported_Preset_Dictionary` | zlib header requests a preset dictionary but no matching dictionary was supplied. |
| `Invalid_Checksum` | Adler-32 validation failed for zlib input, or CRC32/ISIZE validation failed for gzip input; or a ZIP member failed its CRC-32, decoded to more than its declared uncompressed size, or (decoded in memory) to any size other than the declared one. |
| `Invalid_Block_Type` | Deflate block type is invalid or unsupported. |
| `Invalid_Stored_Block` | Stored-block `LEN`/`NLEN` validation failed. |
| `Invalid_Huffman_Code` | Huffman table or symbol decoding failed. |
| `Invalid_Distance` | LZ77 distance is invalid for the current history window. |
| `Unexpected_End_Of_Input` | Input ended before the complete wrapper, Deflate payload, or trailer was available; for a streamed ZIP member, its data ended before the declared uncompressed size was produced, or its local header or data lies outside the archive. |
| `Input_File_Error` | File input failed in a file helper. |
| `Output_File_Error` | File output failed in a file helper: an output file (or the folder it goes in) could not be created, written, closed -- a full volume often shows only then -- or renamed over its target; also when the target is a directory or its directory is not writable. Never reported for a damaged archive. |
| `Insufficient_Memory` | Not enough memory to hold an intermediate or final result. |
| `Password_Required` | The archive or member is encrypted and no password was supplied. |
| `Invalid_Password` | A password was supplied and the encrypted data did not decrypt under it. |
| `Cancelled` | A cancellation callback returned True or a codec work budget expired. |

ZIP directory extraction reports `Invalid_Header` for uncounted member records.
XZ index and checkpoint writers report the same status if their file destination
refers to the compressed source. Both checks precede publication.

`Status_Image` returns release-contract diagnostic text for each status.

`Insufficient_Memory` does not implicate the input. A well-formed stream or
archive reports it when the decoded payload does not fit in available memory,
so it must not be read as `Unexpected_End_Of_Input`, which means the input
really was truncated.

`Password_Required` and `Invalid_Password` say what a caller can act on. Both
were previously reported as `Unsupported_Method`, which was untrue -- the
encryption is supported and the member is very often Stored or Deflate -- and
gave a caller nothing to do. A caller that can prompt for a password should on
`Password_Required`, and should re-prompt on `Invalid_Password`.

For 7z there is no password check in the format, so `Invalid_Password` there
means the AES folder did not decode under the supplied password. A damaged
archive is indistinguishable from a wrong password and reports the same thing;
stock 7z hedges the same way.

## XZ decoding and indexed reads

XZ push sessions raise `Status_Error` for lifecycle misuse and `Zlib_Error`
for malformed data, cancellation or exceeded limits. A failed update, flush or finish
closes the session and propagates callback exceptions. Earlier verified
blocks can already have reached the callback. Repeated close is safe.
The resumable buffer API returns `Step_Error` and a status on data or limit
failures. Restart the filter after an error. Replacing the arena midstream
raises `Status_Error`. For diagnostic offsets see [inspection](API.md#inspection-and-recovery).
Failed file repair and index rebuilding discard staged output. Strict mode
requires complete recovery. `Reject_Unchecked` returns `Unsupported_Method`
for unchecked blocks. `XZ_Verify_All` returns the first error after reporting
each failed block. Remote reads that return zero signal `Input_File_Error`.
`XZ_Recover` and `XZ_Recover_File` return `Invalid_Header` if no eligible block was recovered
and `Insufficient_Memory` for a block over budget. Check `Recovered` even
on failure. `XZ_Code_Into` returns zero written bytes on failure.
`XZ_Step` can report bytes from earlier verified blocks before a later failure.
Early_Output also exposes provisional bytes from the failing block. Discard them.
A damaged checkpoint or v2–v5 sidecar CRC returns `Invalid_Checksum`. Trusted
loading requires a matching immutable source. A valid CRC cannot establish identity.
A checkpoint directory or v3–v5 sidecar source fingerprint mismatch returns `Invalid_Checksum` on default loading.
A version 5 block page can fail on first use after a successful open.
A shared checkpoint reader returns `Insufficient_Memory` when concurrent
decoders exhaust the configured budget. `XZ_Recover_Tail` returns provisional
bytes even on success. `XZ_Recover_Fragments` can deliver unchecked bytes. Inspect reported gaps even
on success. When automatic Delta repair fails, supply Known_Prefix through the gap. Clearing Continue returns `Cancelled`.

Check `Status` even when the result is empty. Failed indexed reads return
an empty array, and a zero-length range at the decoded end of file returns
an empty array with `Ok`. Offsets are zero-based.

| Status | XZ condition |
| --- | --- |
| `Invalid_Header` | Malformed metadata, an out-of-bounds range or a read from a closed index. |
| `Invalid_Checksum` | A stream metadata CRC or a selected block's integrity check failed. |
| `Unsupported_Method` | The decoder encountered an unsupported filter, check or coding method. |
| `Unexpected_End_Of_Input` | A callback source ended while the decoder still needed bytes. |
| `Input_File_Error` | The indexed reader could not open or read the file. |
| `Insufficient_Memory` | A size limit or the combined workspace budget was exceeded, or allocation failed. |
| `Cancelled` | The caller returned True from `Cancel` or False from `Progress`. |

`XZ_Open_Index` releases the previous index before opening a file or snapshot. A failed
open leaves the index closed. Cancelling `XZ_Read_Indexed` leaves the open
index reusable. A running batch finishes before cancellation returns.
Range reads verify the stream metadata and decode each overlapping block
in full. Damage in skipped blocks can go undetected.

For `XZ_Decompress_Stream`, clearing `Continue` stops delivery with `Ok`
and skips remaining validation. A later error can follow delivered bytes,
so wait for final success before publishing output. See the
[XZ API](API.md#xz-encoding-and-indexed-reads) and [memory budgets](CODEC_RESOURCES.md).

## Memory needed to decode

One-shot decoding needs enough memory for the complete result and codec
workspace. GNAT can use the secondary stack for unconstrained array results
and allocate extra chunks on the heap. The fast zlib decoder keeps the
growing output on the heap. A caller that declares a large local array can
still exhaust its own task stack.

For a fixed output budget use `Inflate_Limited`. For incremental consumption
use a streaming filter with bounded caller buffers. See the [stack usage
audit](STACK_USAGE.md) for measurements and platform assumptions.

For ZIP files, `Extract_Archive_File_To_Directory` scans the central directory
in a window of at most 196,651 bytes and streams Stored, Shrink, Reduce, Implode, Deflate, Deflate64, BZip2, ZIP-LZMA, XZ,
Zstandard and PPMd8 members to staged files.
Listing retains the returned entries and their metadata. The streaming buffers are independent of member size.

Encrypted ZIP members stream through a temporary compressed file. Set
`Archive_Limits.Max_Temporary_Bytes` to limit intermediate storage.
An insufficient reservation returns `Insufficient_Memory`. A failure
creating or writing the temporary file reports `Output_File_Error`.

`Extract_Archive_To_Directory` takes an image the caller already holds in
memory and is unaffected.

## Declared sizes and cancelling directory extraction

`Extract_Archive_File_To_Directory` writes no more for a member than the
member declares. A streamed ZIP member whose data decodes to more than its
declared uncompressed size is refused with `Invalid_Checksum` before the excess
chunk is written, so a member that declares 1 KB and inflates to gigabytes (a
zip bomb) cannot fill the destination volume. A member decoded in memory is
checked against its declared size before anything is written.

An empty destination directory argument returns `Output_File_Error`.
ZIP and 7z extraction reject unsafe member paths with `Unsupported_Method`
before writing any member. A streamed ZIP Deflate member missing its final
block returns `Unexpected_End_Of_Input`. Extra bytes inside the declared
compressed extent return `Invalid_Header`.

A streamed member whose data ends short of its declared size reports
`Unexpected_End_Of_Input`; one whose CRC-32 does not match reports
`Invalid_Checksum`. A member decoded in memory reports any size mismatch, short
or long, as `Invalid_Checksum`.

A ZIP central directory that breaks off before the member count its end record
declares -- a record cut short, a record with the wrong signature, or a name,
extra field or comment running past the directory -- is reported as
`Invalid_Header`. Directory extraction checks the entire central directory
before writing the first member. Extracting one member reports `Invalid_Header` for a
member the directory breaks off before reaching (`Unsupported_Method` is kept
for a member a sound directory does not hold), and listing reports it instead
of a partial list. The in-memory one-member readers agree: `Extract_ZIP` and
`Extract_ZIP_External_Entry` (with or without a password, so also the password
path of `Extract_Archive_File_Entry_To_File`) report `Invalid_Header` for an
image with no end record or whose directory breaks off before the member.

The overload taking `Cancel : not null access function return Boolean` polls
it once before each member and, while a streamed ZIP member is written, before
each 64 KiB chunk of compressed input and after each chunk of output. When it
answers True extraction stops with `Cancelled`. Members already extracted
stay; the member being written when it answered is not kept -- its temporary
is removed and its target left as it was, as for a failure -- so no partly
written member is ever left. A caller that wants nothing left behind at all
extracts into a staging folder and discards it.

A `.7z` is read from its signature header, its header, and the packed streams
of the folders a request actually touches, so the archive itself is never read
whole. That holds for extracting one member and for extracting the whole
archive to a directory, which goes member by member off the catalogue. A compressed header, which `7z a` writes by default, is decoded and then used
in place, so it costs no more than a plain one.

A 7z folder can hold several files sharing one coding stream. Extraction
spools the current folder beside the destination and checks each member
before publication. Consecutive members reuse that spool. Reserve disk
space for a decoded folder and the pending member. Copy, Deflate, BZip2,
PPMd7, LZMA and LZMA2 single-coder folders use incremental decoders.
Linear Delta and branch filters keep state across chunks.
Multi-input coder graphs use disk for intermediate streams. Budget for
all simultaneously live streams and separately for the pending output file.

## Output files: written aside, renamed into place

Every extracted member a file helper writes -- streamed ZIP members, ZIP
members decoded in memory, 7z and every other format, the single output of
`Extract_Archive_File_Entry_To_File` -- and every archive or compressed file
the one-shot file helpers write is written to a temporary beside its target, named after it with
`.zlib-partial-<n>` appended (`.zlib-partial-<n>` alone in the same directory
when the target's name is too long to take the suffix). The temporary is
created exclusively: a file already at that name is never opened, truncated or
followed, and the next number is tried instead. Only once the output is
complete -- for a member, once its size and CRC-32 check out -- is it closed
and renamed over the target in one step (POSIX `rename`, Windows `MoveFileExW`
with `MOVEFILE_REPLACE_EXISTING`), replacing the file that was there. A
symbolic link at the target is replaced, not followed, and the new file has the
default permissions of a new file rather than the old file's.

So what is at a target after any call is either the complete new output or
exactly what was there before:

- A member that fails -- any status other than `Ok` -- writes nothing to its
  target and removes its temporary before the status is returned. A file that
  was already at the target, including the caller's `Output_Path` for
  `Extract_Archive_File_Entry_To_File`, is left intact. Members extracted
  before it stay.
- A file system refusal is `Output_File_Error`, whichever step it hits:
  creating the temporary (the directory is missing or not writable), writing
  it, closing it (a final buffered write failing on a full volume), making a
  member's folder, or renaming it over the target (a directory is there). It is
  never reported as `Unexpected_End_Of_Input`, `Unsupported_Method` or another
  archive fault; those keep meaning the archive or its data is at fault.
- A cancelled member (below) is treated the same way: its temporary is removed
  and its target left as it was.

The only thing left behind is a temporary the process could not delete (or
that a crash interrupted); it carries the `.zlib-partial-` mark so it can be
recognised and removed. The Deflate, gzip and Inflate file helpers and
`Compress_ZIP_External_File_To_File` also stage their outputs. Callbacks
and caller-owned streams can already have received bytes at failure.

## Streaming exceptions

### `Status_Error`

`Status_Error` means caller lifecycle misuse:

- `Translate` before `Inflate_Init`;
- `Translate` after `Close`;
- `Flush` before `Inflate_Init`;
- `Flush` after `Close`;
- `Close` on an unopened/closed filter when `Ignore_Error = False`.

### `Zlib_Error`

`Zlib_Error` means compressed-data failure or completion failure:

- malformed zlib/gzip header;
- malformed Deflate payload;
- unsupported wrapper feature or mode;
- invalid zlib Adler-32 footer;
- invalid gzip CRC32 or ISIZE trailer;
- truncated input when `Finish` requires completion;
- `Translate` or `Flush` after the filter has entered Failed state;
- `Close` on a failed or incomplete filter when `Ignore_Error = False`.

## Failed-state behavior

After streaming `Zlib_Error`, the filter enters Failed state and remains
explicitly closeable.

- `Is_Open` returns `True`.
- Further `Translate` calls raise `Zlib_Error`.
- Further `Flush` calls raise `Zlib_Error`.
- `Close (Ignore_Error => True)` closes silently.
- `Close (Ignore_Error => False)` clears state and raises `Zlib_Error`.

## Close behavior

| Call | Result |
| --- | --- |
| `Close` before init, `Ignore_Error = False` | raises `Status_Error` |
| `Close` before init, `Ignore_Error = True` | no-op |
| `Close` after incomplete open stream, `Ignore_Error = False` | clears state and raises `Zlib_Error` |
| `Close` after incomplete open stream, `Ignore_Error = True` | closes silently |
| `Close` after Failed state, `Ignore_Error = False` | clears state and raises `Zlib_Error` |
| `Close` after Failed state, `Ignore_Error = True` | closes silently |
| `Close` after `Stream_End` | closes normally |

## Consumer mappings

### `version`

`version` should use `Inflate`, `Inflate_File`, `Deflate_Stored`, or
`Deflate_Stored_File` and map any status other than `Ok` to an object
read/write failure. Include `Status_Image (Status)` in diagnostics.

### `HttpClient`

`HttpClient` should use the streaming API. Map both `Zlib_Error` and
`Status_Error` to `Decompression_Failed`. A `Status_Error` usually indicates an
adapter lifecycle bug, but the HTTP response should still be treated as failed
decompression.

## Deterministic failure matrix

Malformed and truncated conformance tests cover zlib bad CMF/FLG, preset
dictionary flag, bad Adler-32, truncated or missing Adler-32, gzip bad ID,
unsupported method, reserved FLG bits, truncated fixed and optional header
fields, bad CRC32, bad ISIZE, missing trailer, and raw Deflate truncation or
invalid coding cases.

One-shot APIs report these through documented `Status_Code` values. Streaming APIs
raise `Zlib_Error` for malformed/truncated data and `Status_Error` only for
lifecycle misuse. Cleanup after a data failure should call
`Close (Ignore_Error => True)`.


## Streaming compression error behavior

The compression-side API uses the same exception split as streaming inflate:
`Status_Error` is lifecycle misuse, while `Zlib_Error` is an unsupported
compression configuration, failed compression state, or incomplete/failed close.

Compression `Status_Error` cases include:

- `Compress` before `Deflate_Init`;
- `Compress` after `Compress_Close`;
- `Compress` with non-empty input after `Compress_Stream_End = True`;
- `Compress_Flush` before `Deflate_Init`;
- `Compress_Flush` after `Compress_Close`;
- `Compress_Close` on an unopened or already closed compression filter when
  `Ignore_Error = False`.

Compression `Zlib_Error` cases include:

- `Compress` or `Compress_Flush` after the compression filter has entered
  Failed state;
- `Compress_Close` on an incomplete or failed compression filter when
  `Ignore_Error = False`.

After compression `Zlib_Error`, `Is_Open` remains `True` until
`Compress_Close`. `Deflate_Init` on an incomplete or failed compression filter resets it and
starts a fresh session. Cleanup code should call
`Compress_Close (Ignore_Error => True)`.


## Streaming compression flush modes

`Sync_Flush` forces currently buffered compression input into the Deflate stream without ending it. It finishes the current block as non-final and emits an empty non-final stored block on a byte boundary. `Full_Flush` also discards compression history in dictionary sessions. `Sync_Flush` retains it. Neither mode emits zlib/gzip trailers, and `Compress_Stream_End` remains `False` until `Finish`. Flush output may require repeated drain calls with small output buffers. `Finish` after a partially drained flush completes the pending flush work and then finalizes the stream. After stream end, `Sync_Flush` and `Full_Flush` are lifecycle misuse and raise `Status_Error`. Streaming inflate treats `Sync_Flush` and `Full_Flush` as `No_Flush`; Deflate flush markers are ordinary stored blocks.

## Preset dictionary failures

For zlib streams with `FDICT` set, missing caller dictionaries fail with
`Unsupported_Preset_Dictionary`. Caller dictionaries whose Adler-32 value does
not match the stream `DICTID` fail with `Invalid_Checksum`. Streaming APIs use
`Zlib_Error` for those data failures and `Status_Error` for lifecycle or wrapper
misuse.


### Archive header checks

7z listing and extraction return `Invalid_Checksum` on a start or next
header CRC mismatch. For encrypted headers, the native writer also records
the CRC32 of the unpacked header. A mismatch after decryption returns
`Invalid_Password` because damaged data can look like a wrong password.
Listing does not read every member to verify its CRC.
ZIP splitting returns `Unsupported_Method` if a disk cannot hold the full
end records, including a ZIP64 extension and any comment.

### Encrypted archive data

ZIP and RAR use `Password_Required` for a missing required password.
A failed verifier reports `Invalid_Password`. If no verifier exists, wrong
credentials can cause a decoding or checksum error. Encrypted RAR output
is staged until the available checks succeed. If both CRC and password
verification are absent, extraction returns `Unsupported_Method` unless
`Allow_Unverified => True` is set. In that case even `Ok` can accompany
incorrect data if the password was wrong. A failed ZIP AE-2
authentication tag returns `Invalid_Checksum`.
