# Zlib examples

[`lzma_alone_roundtrip.adb`](lzma_alone_roundtrip.adb) writes both known-size and
end-marker LZMA streams and checks both bounded decodes. Run `./obj/lzma_alone_roundtrip` after building.

`codec_writers.adb` round-trips LZ4 with a preset dictionary, Brotli, XZ with SHA-256 and a ZIP
entry compressed with BZip2 and protected by WinZip AES-256. It sets an XZ
level, dictionary size and binary-tree search. It measures filter choices with `XZ_Optimize`,
checks the selected settings by round trip and demonstrates push encoding,
switching from adaptive worker and rate tuning to explicit settings after a flush, sharing one index with sized blocks, ending a padded stream and decoding, then reads across two concatenated XZ streams
with two workers under a 4 MiB memory limit. It prefetches both blocks into an LRU cache while issuing a shared read with adaptive read-ahead,
verifies one block and drains a reusable decoder through 13-byte output slices. It also checks input and output limits with
`Process_Stream`. Its read callback caps each transfer at the requested slice length.
It checks both accepted input and delivered output. It uses only the public root package. For encrypted ZIP files, the
seekable reader stages decrypted compressed bytes on disk. Set
`Archive_Limits.Max_Temporary_Bytes` when extracting to a directory.

Build all examples:

```sh
(cd examples && alr build)
```

All examples print a short success/status message and set a non-zero process
exit status on detected API or data failure. They are examples, not the release
test suite; the release path remains `tools/bin/check_all`.

Examples use only the public root package:

```ada
with Zlib;
```

`quickstart.adb` is the compiled source of truth for the top-level README quickstart.

`example_raw_support.adb` / `example_raw_support.ads` are shared helper units
for the raw and streaming examples and are intentionally not standalone mains.

## One-shot inflate examples

- `inflate_file.adb` — one-shot zlib file inflate.
- `inflate_raw_file.adb` — one-shot raw Deflate file inflate.
- `inflate_with_header.adb` — explicit one-shot zlib/gzip/raw wrapper selection.
- `inflate_raw.adb` — `Inflate_Raw` convenience wrapper for complete raw Deflate payloads.
- `gzip_multimember_inflate.adb` — explicit multi-member gzip input decoding.

The same root package also exposes bounded native LZ4, Brotli and legacy
LZMA-alone decoding through `LZ4`, `Brotli`, `LZMA_Alone`, and the
file-to-consumer facades of LZ4 and LZMA-alone. Pass a complete LZ4 frame
or a single Brotli stream without trailing bytes. The public fixture and
Brotli suites cover these paths.

## One-shot compression examples

- `deflate_stored_file.adb` — one-shot stored-block zlib file output.
- `deflate_fixed_file.adb` — one-shot fixed-Huffman zlib file output.
- `deflate_dynamic_file.adb` — one-shot dynamic-Huffman zlib file output.
- `deflate_raw_file.adb` — one-shot raw Deflate file output.
- `gzip_file.adb` — one-shot gzip file output.
- `compress_with_level.adb` — broad `Compression_Level` policy for zlib, gzip, and raw output.
- `gzip_with_metadata.adb` — one-shot gzip output with explicit `GZip_Metadata` and roundtrip verification.
- `dictionary_roundtrip.adb` — preset-dictionary zlib compression and matching dictionary inflate.
- `checksums.adb` — public compression-bound helpers.

## In-memory roundtrip examples

- `roundtrip_stored.adb` — in-memory stored-output/inflate roundtrip.
- `roundtrip_fixed.adb` — in-memory fixed-Huffman output/inflate roundtrip.
- `roundtrip_dynamic.adb` — in-memory dynamic-Huffman output/inflate roundtrip.
- `raw_roundtrip.adb` — raw Deflate output plus one-shot and streaming raw inflate.
- `raw_vs_zlib_vs_gzip.adb` — compares raw, zlib-wrapped, and gzip-wrapped output.

## Streaming examples

- `streaming_inflate_zlib.adb` — streaming zlib inflate with exception handling.
- `streaming_inflate_gzip.adb` — streaming gzip inflate with exception handling.
- `streaming_deflate_zlib.adb` — streaming zlib compression with small buffers.
- `streaming_deflate_gzip.adb` — streaming gzip compression with small buffers.
- `streaming_deflate_raw.adb` — streaming raw Deflate compression with small buffers.
- `streaming_roundtrip_zlib.adb` — streaming zlib compression followed by inflate verification.
- `zstd_buffers.adb` — uses lazy matching (automatic at levels 6–12), sends blocks through seven-byte buffers and checks every decoded byte.
  The filters reserve codec scratch at initialization. See the [API](../docs/API.md#background-operations-and-caller-storage)
  for caller-supplied compression scratch, decode history and background jobs.
  The arena APIs accept input slices ending at `Natural'Last`.
- `zstd_stream.adb` — `examples/obj/zstd_stream compress input.txt output.zst`
  uses the 64-bit file helpers with two workers and default level 3 double-fast search
  to compress and verify a new file. Use `verify` in place of
  `compress` to compare an existing Zstandard stream with the original file.
  See the [level guide](../docs/API.md#levels-dictionaries-and-limits) for
  accelerated search and two-pass compression. For parallel file decoding,
  budget up to 2 MiB of input and 8 MiB of decoded data per worker in
  addition to decoder storage.
- `streaming_roundtrip_gzip.adb` — streaming gzip compression followed by inflate verification.

## Streaming file examples

- `deflate_file_streaming.adb` — bounded-buffer zlib file compression.
- `inflate_file_streaming.adb` — bounded-buffer zlib file inflate.
- `gzip_file_streaming.adb` — bounded-buffer gzip file compression.
- `deflate_raw_file_streaming.adb` — bounded-buffer raw Deflate file compression.
- `inflate_raw_file_streaming.adb` — bounded-buffer raw Deflate file inflate.

## Raw Deflate support code

- `example_raw_support.adb` and `example_raw_support.ads` contain reusable cleanup helpers for raw examples.
  Exception paths close open filters with `Ignore_Error => True`, while top-level examples report `Zlib_Error`
  and `Status_Error` as process failures.

For XZ executable data, including RISC-V, see [branch filter offsets](../docs/API.md#callback-codecs).

## Reading volume sets

Use `Split_ZIP_File (Source, "out.zip", 65_536, Status)` to create ZIP disks.
The source catalogue can be in any order. For ZIP64 archives, size the
disks to fit the end records including any extensible data. Keep the default RAR verification
policy unless the application can independently verify unchecked entries.
ZIP and 7z file writers and extractors preserve timestamps and ordinary
Unix permissions where supported. Use a private destination for extraction
of relative symbolic links. The [Linux backup example](../docs/API.md#trusted-linux-metadata)
shows the separate trusted restoration step for ownership, ACLs, user xattrs and hard links. For word-oriented data,
`Seven_Zip_Filtered` accepts `Seven_Zip_Filter_Swap2` and `Seven_Zip_Filter_Swap4`.

Use UTF-8 for 7z member names and passwords. To write Deflate64, pass
`Seven_Zip_Codec_Deflate64` to `Seven_Zip_Files` or `Seven_Zip_Filtered`.
Give ZIP and 7z members distinct paths. For example, `sub/item` and
`sub\item` name the same output. Reserve trailing separators for directories.

Empty ZIP and 7z archives list successfully with zero members. The archive listing and extraction
helpers can read complete ZIP and 7z files with prepended stubs.

Use `Discover_Archive_Volumes (First_Path, Status)` for numbered ZIP, 7z or RAR
parts and CAB sets. For 7z, pass the ordered paths to `List_Seven_Zip_Volumes`
or `Extract_Seven_Zip_Volumes_To_File`. Check for `Ok` before passing the paths to the format-specific
reader. For CAB, `Extract_CAB (Paths, Name, Consumer'Access, Status)`
delivers the member in chunks. See [archive APIs](../docs/API.md).
