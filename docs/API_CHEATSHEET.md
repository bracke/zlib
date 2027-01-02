# API cheatsheet

This page maps common caller intent to the public `Zlib` declarations. It is a
compact complement to `src/zlib.ads`; the spec remains the exact source of
truth.

`Seven_Zip_Compress_Graph` builds a connected non-encrypted 7z folder from plain bytes,
including BCJ2 branches. `Seven_Zip_Method_Graph` accepts prepacked streams.
`LZMA_Alone_Compress_Stream` writes unknown-size .lzma streams with an end marker.

## Import

```ada
with Zlib;
```

Do not import child packages from consumer code.

## Parallel callers

Independent jobs are reentrant: use separate buffers, streaming filter objects,
and output paths per Ada task. Shared `Filter_Type`, `Compression_Filter_Type`,
mutable buffers, or overlapping filesystem destinations need caller-side
synchronization.

## Core data and result types

| Need | Declaration |
| --- | --- |
| Byte buffer | `type Byte_Array is array (Natural range <>) of Byte` |
| One-shot result | `type Status_Code` |
| Human-readable status | `Status_Image (Status)` |
| zlib/gzip prefix sniffing | `Looks_Like_Zlib_Header`, `Looks_Like_GZip_Header` |
| Explicit wrapper | `type Header_Type is (Default, Zlib_Header, GZip, Raw_Deflate)` |
| Compression strategy | `type Compression_Mode is (Stored, Fixed, Dynamic, Auto)` |
| Broad compression effort | `type Compression_Level is range 0 .. 9` |

## One-shot inflate

| Input format | API |
| --- | --- |
| zlib/gzip/raw Deflate with one-shot auto-detection | `Inflate (Input, Status)` |
| default auto-detect or explicit zlib/gzip/raw wrapper | `Inflate_With_Header (Input, Header, Status)` |
| untrusted input with a decoded-size bound | `Inflate_Limited (Input, Header, Max_Output_Bytes, Status)` |
| explicit gzip single or multi-member | `Inflate_With_Header (Input, Header => GZip, GZip_Mode => ..., Status => Status)` |
| raw Deflate payload | `Inflate_Raw (Input, Status)` |
| Encode an LZ4 frame or Brotli stream | `LZ4_Compress (Input, Status)` or `Brotli_Compress (Input, Status)` |
| Apply 64-bit transfer limits and a memory budget | `Process_Stream (Format, Encoding, Read, Consumer, Limits, Usage, Status)` |
| Parallel raw Deflate | `Deflate_Raw_Stream (Read, Write, Status, Workers => 4, Max_Memory_Bytes => 33_554_432)` |
| LZ4 dictionary | Pass `Preset => Data, Dictionary_ID => ID` on both encode and decode |
| Additional ZIP writer methods | `ZIP_Shrink`, `ZIP_Reduce_1` through `ZIP_Reduce_4`, `ZIP_Implode`, `ZIP_Deflate64`, `ZIP_XZ`, `ZIP_Zstandard_Legacy` |
| Restore ZIP and 7z attributes | File writers and extractors preserve timestamps, Unix modes and safe relative symbolic links where supported |
| Swap 7z words | Use `Seven_Zip_Filter_Swap2` or `Seven_Zip_Filter_Swap4` with `Seven_Zip_Filtered` |
| Trusted Linux backup | Set `Preserve_POSIX => True` on typed file-list writers. After extraction call `Restore_POSIX_Attributes` with the verified catalogue for ownership, user xattrs, ACLs and hard links |
| Empty ZIP and 7z | Listing returns zero entries with `Ok`. Directory extraction writes nothing |
| 7z Deflate64 | `Seven_Zip_Codec_Deflate64` for files or filters, `Seven_Zip_Graph_Deflate64` for packed input |
| 7z password | Supply UTF-8 for encrypted headers and file data |
| Use 7z names | Supply UTF-8 strings and reuse the exact name from listing for extraction |
| Open prefixed ZIP, ZIP64 or 7z | Pass the complete image or file to the archive listing and extraction helpers |
| Check 7z headers | `List_Seven_Zip_Entries` and `List_Seven_Zip_Volumes` report `Invalid_Checksum` for header CRC failures |
| Create ZIP disks | `Split_ZIP_File (Source, New_Zip, Volume_Size, Status)` preserves prefixes and ZIP64 extensions. Allow space for the complete end records |
| Read multipart 7z | `List_Seven_Zip_Volumes`, `Extract_Seven_Zip_Volumes_To_File` |
| Split ZIP | `List_ZIP_File_Entries`, `Extract_ZIP_File_Entry_To_File`, `Extract_ZIP_File_To_Directory` |
| Find numbered volumes or a CAB set | `Discover_Archive_Volumes (First_Path, Status)` |
| Stream CAB | `Extract_CAB (Volume_Paths, Name, Consumer, Status, Limits)` |
| CAB Store, MSZIP, Quantum or LZX | `Extract_CAB (Archive_Image, Entry_Name, Status)` |
| RAR 4 or 5 | `List_Rar_File_Entries`, then `Extract_Rar_File_Entry` for Store, RAR 4.x LZ/PPMd or RAR5 versions 0 and 1 |
| Split RAR or CAB | Pass an ordered `Text_Array` as `Volume_Paths` to either format's listing or extraction routine |
| RAR5 links | File copies and hard links yield content. Symbolic links and junctions yield target text |
| Intermediate disk space | Set `Archive_Limits.Max_Temporary_Bytes` for typed ZIP/7z writing, directory extraction and RAR staging, or `Max_Temporary_Bytes` for RAR extraction |
| Password-protected RAR | Add `Password => Secret` to either RAR call |
| WinZip AES-256 | `ZIP (Data, Name, ZIP_Deflate, Status, Password => Secret)` |
| ZIP with PPMd8 | `ZIP (Input, Name, ZIP_PPMd, Status)` |
| Stream LZ4, Brotli, XZ or BZip2 output | `Compress_Stream (Format, Read, Write, Status, Workers => 1)` |
| Bound XZ decoding | Set `Max_Block_Bytes` and `Max_Index_Bytes` (includes padding and CRC32, minimum 8) |
| XZ RISC-V at a halfword boundary | `XZ_LZMA2 (Data, [(XZ_RISCV, 1, 2)], XZ_CRC64, Status)` |
| XZ at a branch origin | `XZ_LZMA2 (Data, [(XZ_ARM64, 1, 16#1000#)], XZ_CRC64, Status)` |
| Match tree and automatic filter | Pass `Tuning => (Finder => Binary_Tree, Auto_Filter => True, others => <>)` |
| Stream filtered or concatenated XZ in parallel | `XZ_Prepare`, `XZ_Parallel_Size`, `XZ_Parallel_Stream`, `XZ_Release` |
| Resume a filter | `XZ_Checkpoint_Size`, `XZ_Save_State`, `XZ_Restore_State` with trusted v2 snapshots |
| Seek within a block | `XZ_Read_Checkpoint` with a provisional early-output decoder checkpoint |
| Bound retained history | `Early_Output => True` in both filter calls. Discard provisional bytes on failure |
| Share one cache | `XZ_Read_Shared` and `XZ_Prefetch_Request.Start`, then `Wait` |
| Reopen an immutable file or remote version | `XZ_Load_Index` with a trusted v2–v5 sidecar and `Trusted => True` |
| Change level or collect block statistics | `XZ_Set_Tuning` between blocks and `Observe` at session start |
| Seed raw LZMA2 | Supply matching `Preset` bytes to both ends |
| Locate multiple failures | `XZ_Verify_All` with `Workers` and `Detail` |
| Recover unchecked fragments | `XZ_Recover_Fragments` with Report and optional Known_Prefix for Delta |
| Preserve stream grouping | `XZ_Rebuild_Index_File` with `Preserve_Layout => True` |
| Reuse parallel workers | `XZ_Prepare`, `XZ_Run_Batch`, `XZ_Release` |
| Retune a push encoder | Set Target_Rate, Trial_Interval and Trial_Budget on `XZ_Start` |
| Adjust batch width | `XZ_Start` with Target_Rate and Adaptive_Workers, then query `XZ_Active_Workers` |
| Pause within a parallel block | Supply Pause_At, Checkpoint and Checkpoint_Data sized by `XZ_Parallel_Checkpoint_Size` |
| Run raw workers in caller storage | `XZ_Parallel_Stream` with `Raw => True` |
| Read from remote snapshots | `XZ_Open_Checkpoints`, concurrent `XZ_Read_Saved_Range` calls, then `XZ_Close_Checkpoints` |
| Check index pages on demand | Save with Disk_Backed and Paged, then load with Disk_Backed |
| Recover a truncated prefix | `XZ_Recover_Tail` from the block header, treating all output as provisional |
| Search every filter-kind chain | `XZ_Optimize` with `Exhaustive => True` |
| Restart parallel streams | Save Checkpoint, reposition both callbacks and pass Resume to `XZ_Parallel_Stream` |
| Verify using caller storage | `XZ_Verified_Into` with Temporary and an early-output decoder arena |
| Persist a disk-backed index | Set Disk_Backed on `XZ_Save_Index` and `XZ_Load_Index` |
| Find shifted blocks | `XZ_Recover_File` with Byte_Scan |
| Export diagnostic records | `XZ_JSON` on a fragment extent, recovery event or decode observation |
| Measure XZ settings | `XZ_Optimize` with throughput and memory targets |
| Parallelize one XZ block | Pass Workers to the workspace overload of `XZ_LZMA2` |
| Verify before delivery | `XZ_Verified_Stream` with Max_Temporary_Bytes |
| Seek from saved positions | `XZ_Build_Checkpoints` with optional Incremental and `XZ_Read_Saved_Range` on immutable sources |
| Bound resident block records | `XZ_Open_Disk_Index` |
| Warm adjacent blocks | `XZ_Read_Shared` with `Read_Ahead => XZ_Auto_Read_Ahead` |
| Profile decoding | Pass Observe to `XZ_Read_Ranges` or `XZ_Verify_All` |
| Compare block filters | `XZ_Analyze_Block` or `XZ_Last_Block` for single-pass counters |
| Save and reopen an index | `XZ_Save_Index`, `XZ_Load_Index` with a separate sidecar file |
| Decode with a read callback | Excess counts return `Input_File_Error` for LZ4, Brotli, BZip2 and XZ |
| Read remote data | `XZ_Open_Index` with `Read_At`, `Size` and optional borrowed tables |
| Warm a range cache | `XZ_Set_Cache` with FIFO or LRU, then `XZ_Prefetch` |
| Report all block errors | `XZ_Verify_All` with an open index |
| End a padded XZ stream | `XZ_End_Stream` or `End_Stream => True` on a step |
| Resume XZ or raw LZMA2 with fixed buffers | `XZ_Filter_Start`, `XZ_Filter_Size`, `XZ_Step` and `Finish => True` on the final input |
| Reuse decode scratch | `XZ_Decode_Step` with `XZ_Decoder_Workspace` |
| Plan decoder workers | `XZ_Plan_Decoding`, or let `XZ_Decode_Stream_64` choose under the memory ceiling |
| Stream large files | `XZ_File_To_Consumer_64` and `Compress_File` |
| Choose search effort | `Profile => (Goal => Favor_Ratio, Adaptive_Properties => True, others => <>)` |
| Batch cached ranges | `XZ_Set_Cache`, `XZ_Read_Ranges`, `XZ_Read_Into` and `XZ_Index_Usage` |
| Locate corruption | `XZ_Verify_Block` or `XZ_Verify_File` with `Diagnostic` |
| Rebuild checked data | `XZ_Rebuild_Index` or `XZ_Rebuild_Index_File` preserves packed blocks and `XZ_Repair_File` recompresses them |
| Monitor a push session | Set `Workers` and `Spill_Threshold`, then query `XZ_Usage` |
| Push XZ fragments | `XZ_Start`, `XZ_Update`, optional `XZ_Flush`, `XZ_Finish` or `XZ_Close` |
| Caller-owned XZ buffers | `XZ_Arena_Size` and `XZ_Code_Into` for filtered blocks, concatenated decoding or raw chunks |
| Raw LZMA2 | `LZMA2_Raw_Compress` and `LZMA2_Raw_Decompress` with matching dictionary log |
| Inspect a file or snapshot | `XZ_Inspect_Stream`, `XZ_Stream_Count`, `XZ_Block_Count`, `XZ_Inspect_Block` |
| Salvage checked blocks | `XZ_Recover` or `XZ_Recover_File` with a byte limit and offset-aware callback |
| Share one push index | Start with `Single_Stream => True`, flush before `XZ_Set_Filters` |
| Push raw LZMA2 | `XZ_Start` with `Raw => True` and matching dictionary logs |
| Plan XZ memory | `XZ_Plan_Encoding`, `XZ_Compress_Bound` and `XZ_Decode_Memory` |
| Verify without output | `XZ_Verify` or `XZ_Verify_File` |
| Reuse XZ match tables | Declare `W : XZ_Workspace` and call `XZ_LZMA2 (Input, W, Status, (3, 16))` |
| Parallel XZ decode | `XZ (Image, Max_Output_Bytes, Status, Workers => 4)` |
| Read an exact XZ slice | `XZ_Read_Range (Image, Offset, Length, Status, Workers => 2)` |
| Read an XZ file slice | `XZ_Read_File_Range (Path, Offset, Length, Status)` |
| Reuse an XZ index | `XZ_Open_Index`, `XZ_Indexed_Size`, `XZ_Read_Indexed`, `XZ_Close_Index` |
| Tune XZ block encoding | Pass `XZ_Settings => (7, 20), XZ_Block_Bytes => 1_048_576` to `Compress_File` |
| Bound parallel XZ callbacks | Pass `Workers`, block, index and memory caps to `XZ_Decompress_Stream` |
| XZ with an integrity check | `XZ_LZMA2 (Input, XZ_SHA256, Status)` |
| ZIP with Zstandard | `ZIP (Input, Name, ZIP_Zstandard, Status)` |
| Mixed-method ZIP | `ZIP_Files (Paths, Target, Names, Status, Methods, Workers => 2)` |
| Bound ZIP or 7z extraction | `Extract_Archive_To_Directory (Image, Dir, Password, Limits, Status)` |
| LZ4 frame with per-block and total decoded limits | `LZ4 (Input, Status, Max_Output_Bytes)` |
| bounded LZ4 file callback | `LZ4_File_To_Consumer (...)` |
| one bounded Brotli stream with no trailing bytes | `Brotli (Input, Status, Max_Output_Bytes)` |
| limit directory extraction | `Extract_Archive_File_To_Directory (Path, Dest, Password, Limits, Status)` |
| parallel non-solid 7z | `Seven_Zip_Files (Paths, Target, Names, Codec, Status, Workers => 2, Cancel => Stop'Access)` |
| linked LZ4 with checksum | `LZ4_Compress (Data, Status, (Linked_Blocks => True, Content_Checksum => True, others => <>))` |
| write known-size .lzma | `LZMA_Alone_Compress (Input, Status)` |
| LZMA-alone callbacks | `LZMA_Alone_Decompress_Stream (Read, Consumer, Max_Output_Bytes, Decoded_Size, Status)` |
| one ZIP member from callbacks | `ZIP_Member_Decompress_Stream (Read, Consumer, Method, Uncompressed_Size, Decoded_Size, Status)` |
| bounded legacy LZMA-alone stream | `LZMA_Alone (Input, Status, Max_Output_Bytes)` |
| bounded LZMA-alone file callback | `LZMA_Alone_File_To_Consumer (...)` |
| zlib stream requiring preset dictionary | `Inflate_With_Dictionary (Input, Dictionary, Status)` |

`Inflate`, `Inflate_With_Header` with `Header => Default`, and streaming
`Inflate_Init` with `Header => Default` auto-detect zlib, gzip, or raw Deflate
input. Gzip input accepts concatenated members by default; concrete headers
remain wrapper-strict.

For ZIP and 7z directory extraction, pass a nonempty destination. All member
paths are checked before the first write. Each normalized path must be
unique and only directories may have children.

## One-shot compression

| Desired output | API |
| --- | --- |
| zlib stored blocks | `Deflate_Stored (Input, Status)` |
| zlib fixed-Huffman blocks | `Deflate_Fixed (Input, Status)` |
| zlib dynamic-Huffman blocks | `Deflate_Dynamic (Input, Status)` |
| zlib policy-selected output | `Deflate (Input, Mode => Auto, Status => Status)` |
| zlib broad compression level | `Deflate (Input, Level => Default_Level, Status => Status)` |
| zlib preset dictionary | `Deflate_With_Dictionary (Input, Dictionary, Mode, Status)` |
| gzip output | `GZip (Input, Mode => Auto, Status => Status)` |
| gzip output with metadata | `GZip (Input, Mode, Metadata, Status)` |
| raw Deflate payload | `Deflate_Raw (Input, Mode => Auto, Status => Status)` |

## 7z helpers

| Desired operation | API |
| --- | --- |
| native single-entry Copy-coder 7z output | `Seven_Zip_Stored (Input, Entry_Name, Status)` |
| native Copy-coder 7z output with metadata | `Seven_Zip_Stored (Input, Entry_Name, Metadata, Status)` |
| native header-only 7z directory entry | `Seven_Zip_Stored` metadata overload with `Metadata.Is_Directory = True` |
| Deflate/BZip2/LZMA/LZMA2/PPMd 7z output | `Seven_Zip_Deflate`, `Seven_Zip_BZip2`, `Seven_Zip_LZMA`, `Seven_Zip_LZMA2`, `Seven_Zip_PPMd` |
| compressed filtered 7z output | `Seven_Zip_Filtered (Input, Entry_Name, Filter, Codec, Status)` |
| explicit 7z method graph container output | `Seven_Zip_Method_Graph (Packed_Data, Entry_Name, Coders, Bind_Pairs, Packed_Streams, Pack_Sizes, Unpack_Sizes, Unpacked_CRC, Metadata, Status)` |
| compressed 7z output with metadata | `Seven_Zip_Deflate`, `Seven_Zip_BZip2`, `Seven_Zip_LZMA`, `Seven_Zip_LZMA2`, `Seven_Zip_PPMd` metadata overloads |
| extract supported native 7z layouts | `Extract_Seven_Zip_Stored`, `Extract_Seven_Zip` |
| inspect supported 7z entry metadata | `Extract_Seven_Zip_Metadata` |
| catalogue an archive already in memory | `List_Archive_Entries` |
| catalogue an archive file without holding it | `List_Archive_File_Entries` |
| count a ZIP file's members from its end record | `Count_ZIP_File_Entries (Path, Count, Capped, Status)` |
| extract one member of an archive file | `Extract_Archive_File_Entry_To_File` |
| extract an archive file below a folder, cancellably | `Extract_Archive_File_To_Directory (Path, Dir, Password, Cancel, Status)` |
| file helper 7z output/extraction | `Seven_Zip_*_File`, `Extract_Seven_Zip_*_File`; dirs are header-only |
| file-list 7z output/extraction | `Seven_Zip_*_Files`, `Extract_Seven_Zip_*_Files`; dirs are no-stream |

Native 7z extraction covers the library Copy/Deflate/Deflate64/BZip2/LZMA/LZMA2 layouts,
selected solid/filter-chain layouts including standard zero-based,
reverse-linear, reordered zero-based, and legacy one-based linear bind pairs
and BCJ2 graphs with Copy or supported main pre-coders, and supported PPMd
mode-ladder streams including empty streams with range headers, stock-7z
no-stream empty-file entries, BCJ+PPMd filter chains, and BCJ2 graphs with
Copy, PPMd, or supported main pre-coders.
The PPMd model table is sized from declared PPMd memory and requested output
size. `Seven_Zip_Filtered` emits non-encrypted compressed filtered archives
such as BCJ+LZMA and Delta+Deflate, including the RISC-V 7z 24.x compact
branch-filter method ID. `Seven_Zip_Method_Graph` emits arbitrary
supported non-encrypted 7z method graph containers from caller-supplied packed
streams using zero-based 7z bind-pair and packed-stream indices.
`Seven_Zip_PPMd` and `Seven_Zip_PPMd_Files` emit verified PPMd streams
without calling local `7z`; candidate selection includes stock-compatible
modeled candidates, repeated/periodic forms, and a native root-context
fallback. File and file-list helpers create needed parent directories and
restore supported directories,
modification times, and read-only attributes.
Neutral 7z extraction
fails closed for broader unsupported methods. It is not a general-purpose 7z
codec.

## Gzip metadata

Start with `No_GZip_Metadata`, then call setters before compression:

```ada
Metadata : Zlib.GZip_Metadata := Zlib.No_GZip_Metadata;

Zlib.Set_Name (Metadata, "payload.bin");
Zlib.Set_Comment (Metadata, "created by application");
Zlib.Set_MTime (Metadata, 0);
Zlib.Set_OS (Metadata, 255);
Zlib.Set_XFL (Metadata, 0);
Zlib.Set_Extra (Metadata, Extra_Bytes);
Zlib.Set_Header_CRC (Metadata, True);
```

Metadata affects gzip headers only. It does not apply to zlib or raw Deflate
output.

## Zstandard

| Desired operation | API |
| --- | --- |
| compress or decompress arrays | `Zstd_Compress`, `Zstd_Decompress` |
| read only the frame header | `Zstd_Inspect (Prefix, Info, Status, Header_Only => True)` |
| prepare dictionaries by ID | `Zstd_Add_Dictionary (Opt.Dictionaries, Dict, Status)` |
| budget memory or cancel | `Max_Memory_Bytes` and `Cancel` in `Zstd_Options` |
| reuse stream storage | `Zstd_Compress_Stream (Space, Read, Write)`, `Zstd_Decompress_Stream (Space, Read, Consumer)` |
| limit parallel read-ahead | allow 2 MiB of input and 8 MiB of output per worker, or set `Max_Memory_Bytes` |
| decode files in parallel | `Zstd_File_To_Consumer_64` with `Options => (Stream_Workers => 2, others => <>)` |
| inspect a frame or size a destination | `Zstd_Inspect`, `Zstd_Compress_Bound` |
| reuse scratch storage with per-call budget checks | `Zstd_Prepare`, `Zstd_Compress_Into`, `Zstd_Decompress_Into`, `Zstd_Release` |
| select fast or double-fast | `Level => 1` or `Level => 3` (default), or set `Strategy => Zstd_Double_Fast` |
| prioritize speed over literal compression | `Level => -128` or lower with fast search |
| reprice matches in a second pass | `Level => 19` through `Level => 22` with the default strategy |
| use lazy search | `Level => 6` through `Level => 12` with the default strategy |
| tune the match finder | `Level => -3` or `Options => (Strategy => Zstd_Lazy, Window_Log => 20, others => <>)` |
| configure the frame | `Options => (Checksum => False, Magicless => True, others => <>)` |
| limit decoder work | `Max_Frames`, `Max_Blocks`, `Max_CPU_Time` in `Zstd_Options` |
| compress one frame in parallel | `Workers => 2, Options => (Single_Frame => True, others => <>)` |
| decode independent frames in parallel | `Zstd_Decompress (Input, Status, Workers => 2)` |
| verify the whole seek table and its frames | set `Verify_Index` at open and budget both index and decoder |
| batch independent callback frames | `Stream_Workers => 4` allows up to 32 MiB decoded per batch |
| parallel range reads | set `Options.Stream_Workers` to 2–16 |
| use fixed compression scratch | `Zstd_Compress_Arena (Input, Output, Arena, Produced, Status)` |
| supply decode history | `Zstd_Decompress_Arena (Input, Output, Arena, Produced, Status)` |
| run a background job | `Zstd_Submit`, poll `Zstd_Ready`, collect with `Zstd_Wait` |
| score dictionaries | `Zstd_Optimize_Dictionary (Samples, Validation, Size, Report, Status)` |
| cache a file index | `Zstd_Open_Index`, `Zstd_Read_Indexed`, `Zstd_Close_Index` |
| train or supply a dictionary | `Zstd_Train_Dictionary`, then `Dictionary => Dict` on both ends |
| process caller-owned buffers | `Zstd_Init`, `Zstd_Translate`, `Zstd_Flush`, `Zstd_Stream_End`, `Zstd_Close` |
| limit decoded bytes and match history | `Max_Output_Bytes`, `Max_Window_Bytes` |
| stream large files | `Zstd_File_64`, `Zstd_File_To_Consumer_64` |
| encode parallel seekable frames | `Workers => 2, Seekable => True` |
| read a range by decoded offset | `Zstd_Read_Range`, `Zstd_Read_File_Range` |

See [Zstandard streaming](API.md#zstandard-streaming) for flush and error handling.

## File helpers

| Desired operation | API |
| --- | --- |
| compress a file to `.zst` | `Zstd_File` |
| decode a `.zst` file block by block | `Zstd_File_To_Consumer` |
| compress callback input into a Zstandard frame | `Zstd_Compress_Stream` |
| decode Zstandard frames with bounded match history | `Zstd_Decompress_Stream` |
| inflate zlib file | `Inflate_File` |
| inflate raw file | `Inflate_Raw_File` |
| deflate zlib file by mode or level | `Deflate_File` |
| deflate gzip file by mode or level | `GZip_File` |
| deflate raw file by mode or level | `Deflate_Raw_File` |
| streaming inflate file | `Inflate_File_Streaming` |
| streaming dictionary file | `Inflate_File_With_Dictionary_Streaming`, `Deflate_File_With_Dictionary_Streaming` |
| streaming inflate raw file | `Inflate_Raw_File_Streaming` |
| streaming zlib/gzip/raw file compression | `Deflate_File_Streaming` |
| streaming gzip file compression | `GZip_File_Streaming` |
| streaming raw file compression | `Deflate_Raw_File_Streaming` |

File helpers report file failures through `Input_File_Error` and
`Output_File_Error`, and report `Insufficient_Memory` when they run out of
room rather than attributing that to whichever file they were touching.

Any one-shot operation reports `Insufficient_Memory` when the decoded result
does not fit in available memory. This says nothing about the input; do not
confuse it with `Unexpected_End_Of_Input`.

Encrypted entries report `Password_Required` for a missing password.
A failed verifier reports `Invalid_Password`. A wrong password may also
surface as a checksum or decoding failure, particularly for RAR 4.x.
For encrypted RAR data lacking both checks, `Allow_Unverified => True`
permits delivery with no way to detect a wrong password. Independently
verify those bytes before use.

## Streaming inflate lifecycle

Use this order:

1. Declare `Filter : Zlib.Filter_Type;`.
2. Call `Inflate_Init (Filter, Header => ...)`.
3. Feed bytes with `Translate`.
4. Drain/check finish with `Flush (..., Flush => Finish)` when input ends.
5. Check `Stream_End (Filter)`.
6. Call `Close (Filter)`.

`Inflate_Init (Filter, Header => Default)` auto-detects zlib, gzip, or raw
Deflate input. Concrete headers remain wrapper-strict. Detected gzip input uses
multi-member mode unless `GZip_Mode => Single_Member` is passed.

For dictionary streams, call `Inflate_Set_Dictionary` only after the stream asks
for a preset dictionary through the documented failure/status path.

## Streaming compression lifecycle

Use this order:

1. Declare `Filter : Zlib.Compression_Filter_Type;`.
2. Call `Deflate_Init (Filter, Header => ..., Mode => ...)` or the level
   overload.
3. Optionally call `Deflate_Set_Dictionary` before compression data starts.
4. Feed bytes with `Compress`.
5. Finish with `Compress_Flush (..., Flush => Finish)`.
6. Check `Compress_Stream_End (Filter)`.
7. Call `Compress_Close (Filter)`.

`Header => Raw_Deflate` emits Deflate blocks only. `Header => GZip` emits gzip
wrapper/trailer bytes. `Header => Zlib_Header` emits zlib wrapper/trailer bytes.

## Checksums

| Need | API |
| --- | --- |
| zlib Adler-32 | internal wrapper validation via `CryptoLib.Checksums` |
| gzip/ZIP/7z CRC32 | internal wrapper/archive validation via `CryptoLib.Checksums` |
| direct Adler-32 or CRC32 | use `CryptoLib.Checksums` |
| conservative zlib output bound | `Deflate_Bound (Input_Length)` |
| conservative gzip output bound | `GZip_Bound (Input_Length)` |
| conservative raw Deflate output bound | `Deflate_Raw_Bound (Input_Length)` |

## Wrapper matrix

| API family | Emits/accepts zlib | Emits/accepts gzip | Emits/accepts raw Deflate |
| --- | --- | --- | --- |
| `Inflate`, `Inflate_Auto` | auto | auto | auto |
| `Inflate_With_Header`, `Inflate_Limited`, `Inflate_Init` | `Zlib_Header`/auto | `GZip`/auto | `Raw_Deflate`/auto |
| `Inflate_Raw` | no | no | yes |
| `Deflate`, `Deflate_Stored`, `Deflate_Fixed`, `Deflate_Dynamic` | yes | no | no |
| `GZip` | no | yes | no |
| `Deflate_Raw` | no | no | yes |
| `Deflate_Init` | `Zlib_Header` or `Default` | `GZip` | `Raw_Deflate` |

For input, **auto** means wrapper detection. Use `Header => Default` where
the API takes a header. For output, `Default` selects zlib.
