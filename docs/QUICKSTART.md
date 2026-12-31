# Quickstart

This quickstart shows the shortest supported path for adding `Zlib` to an Ada
project and using the public root package. Public consumers should use only:

```ada
with Zlib;
```

Child packages are implementation details.

For Zstandard arrays use `Zlib.Zstd_Compress (Input, Status)` and
`Zlib.Zstd_Decompress (Packed, Status, Max_Output_Bytes => Input'Length)`.
Check `Status = Zlib.Ok` after each operation. The default encoder produces a
checksummed frame at level 3 using double-fast search. Try `Level => 1`
for single-table fast search or `Level => -3` to skip more positions.
Arrays and files advertise their content size by default.
For background processing submit one array with `Zlib.Zstd_Submit` and
collect it with `Zlib.Zstd_Wait`. Check the returned status.
Use `Zlib.Zstd_Inspect` to find the first frame boundary or pass
`Header_Only => True` to inspect just the header. For incremental processing see
[Zstandard streaming](API.md#zstandard-streaming) and the
[file example](../examples/zstd_stream.adb).

## 1. Add the crate

For an Alire project, add the dependency in the normal Alire way:

```sh
alr with zlib
```

Then build your project:

```sh
alr build
```

When working directly from this repository, build the library, examples, and
release checks with:

```sh
alr build
alr exec -- gprbuild -P zlib.gpr
(cd examples && alr build)
(cd tools && alr build)
tools/bin/check_all
```

## 2. Compress and inflate a zlib stream

`Deflate` produces zlib-wrapped output. `Inflate` accepts zlib-wrapped input
only. Both APIs are binary-safe and report deterministic status codes.

```ada
with Ada.Text_IO;
with Zlib;

procedure Quickstart_Zlib is
   Status : Zlib.Status_Code;

   Plain : constant Zlib.Byte_Array :=
     [16#68#, 16#65#, 16#6C#, 16#6C#, 16#6F#];

   Compressed : constant Zlib.Byte_Array :=
     Zlib.Deflate (Plain, Status => Status);

   Back : constant Zlib.Byte_Array :=
     Zlib.Inflate (Compressed, Status);
begin
   if Status /= Zlib.Ok or else Back /= Plain then
      Ada.Text_IO.Put_Line ("zlib roundtrip failed: " & Zlib.Status_Image (Status));
   else
      Ada.Text_IO.Put_Line ("zlib roundtrip ok");
   end if;
end Quickstart_Zlib;
```

Use `Compression_Mode` when you need explicit output policy:

```ada
Dynamic_Compressed : constant Zlib.Byte_Array :=
  Zlib.Deflate (Plain, Mode => Zlib.Dynamic, Status => Status);
```

Decode an LZ4 frame with an explicit decoded-output bound:

```ada
Decoded : constant Zlib.Byte_Array :=
  Zlib.LZ4 (Frame, Status, Max_Output_Bytes => 64 * 1024 * 1024);
```

Brotli streams, such as the table data of a WOFF2 font, use the equivalent
bounded `Brotli` function. Pass only the bytes of that stream. Extra bytes
after the last meta-block cause `Invalid_Block_Type`. For legacy .lzma output use
[`LZMA_Alone_Compress`](../examples/lzma_alone_roundtrip.adb) on the complete input.
For a callback source use `LZMA_Alone_Compress_Stream (Read, Write, Status)`.
Decode with bounded `LZMA_Alone` or
`LZMA_Alone_File_To_Consumer` entry points.

Use `Compression_Level` when you want broad effort policy instead of exact block
strategy:

```ada
Level_Compressed : constant Zlib.Byte_Array :=
  Zlib.Deflate (Plain, Level => Zlib.Default_Level, Status => Status);
```

## 3. Work with gzip

`GZip` produces gzip-wrapped output. Decode gzip input through
`Inflate_With_Header` with `Header => Zlib.GZip`.

```ada
with Ada.Text_IO;
with Zlib;

procedure Quickstart_Gzip is
   Status : Zlib.Status_Code;

   Plain : constant Zlib.Byte_Array :=
     [16#67#, 16#7A#, 16#69#, 16#70#];

   Compressed : constant Zlib.Byte_Array :=
     Zlib.GZip (Plain, Mode => Zlib.Auto, Status => Status);

   Back : constant Zlib.Byte_Array :=
     Zlib.Inflate_With_Header
       (Compressed,
        Header => Zlib.GZip,
        Status => Status);
begin
   if Status /= Zlib.Ok or else Back /= Plain then
      Ada.Text_IO.Put_Line ("gzip roundtrip failed: " & Zlib.Status_Image (Status));
   else
      Ada.Text_IO.Put_Line ("gzip roundtrip ok");
   end if;
end Quickstart_Gzip;
```

Optional gzip metadata is explicit. Default gzip output remains deterministic
and minimal.

```ada
Metadata : Zlib.GZip_Metadata := Zlib.No_GZip_Metadata;

Zlib.Set_Name (Metadata, "payload.bin");
Zlib.Set_Comment (Metadata, "created by quickstart");

declare
   Gzip_With_Name : constant Zlib.Byte_Array :=
     Zlib.GZip
       (Plain,
        Mode     => Zlib.Auto,
        Metadata => Metadata,
        Status   => Status);
begin
   null;
end;
```

## 4. Work with raw Deflate

Raw Deflate output contains Deflate blocks only: no zlib header, no Adler-32
footer, no gzip header, no CRC32 trailer, and no ISIZE trailer. Use it only when
another protocol or container supplies framing and integrity checks.

```ada
with Ada.Text_IO;
with Zlib;

procedure Quickstart_Raw is
   Status : Zlib.Status_Code;

   Plain : constant Zlib.Byte_Array :=
     [16#72#, 16#61#, 16#77#];

   Compressed : constant Zlib.Byte_Array :=
     Zlib.Deflate_Raw (Plain, Mode => Zlib.Fixed, Status => Status);

   Back : constant Zlib.Byte_Array :=
     Zlib.Inflate_Raw (Compressed, Status);
begin
   if Status /= Zlib.Ok or else Back /= Plain then
      Ada.Text_IO.Put_Line ("raw Deflate roundtrip failed: " & Zlib.Status_Image (Status));
   else
      Ada.Text_IO.Put_Line ("raw Deflate roundtrip ok");
   end if;
end Quickstart_Raw;
```

## 5. Use file helpers

The file helpers are convenience wrappers around the same public behavior.
Status is `Input_File_Error` or `Output_File_Error` for file-level failures.

```ada
with Ada.Command_Line;
with Ada.Text_IO;
with Zlib;

procedure Quickstart_Files is
   Status : Zlib.Status_Code;
begin
   Zlib.Deflate_File
     (Input_Path  => "input.bin",
      Output_Path => "input.bin.z",
      Mode        => Zlib.Auto,
      Status      => Status);

   if Status /= Zlib.Ok then
      Ada.Text_IO.Put_Line ("compress failed: " & Zlib.Status_Image (Status));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
      return;
   end if;

   Zlib.Inflate_File
     (Input_Path  => "input.bin.z",
      Output_Path => "input.roundtrip.bin",
      Status      => Status);

   if Status /= Zlib.Ok then
      Ada.Text_IO.Put_Line ("inflate failed: " & Zlib.Status_Image (Status));
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Quickstart_Files;
```

## 6. Use streaming when buffers are bounded

The streaming APIs are intended for bounded-memory callers and small input or
output buffers. Streaming operations use exceptions:

- `Zlib_Error` for malformed, truncated, unsupported, or checksum-invalid data;
- `Status_Error` for lifecycle misuse.

Use:

- `docs/STREAMING.md` for streaming inflate;
- `docs/STREAMING_COMPRESSION.md` for streaming compression;
- `examples/streaming_roundtrip_zlib.adb` for a complete zlib streaming example;
- `examples/streaming_roundtrip_gzip.adb` for a complete gzip streaming example;
- `examples/streaming_deflate_raw.adb` for raw streaming output.

## 7. Validate a checkout

For repository development, the normal validation path is:

```sh
tools/bin/check_all
```

That script builds the library, tests, examples, and tools where GNAT/GPRBuild
are available, runs the AUnit suite, runs command-line smoke checks, and runs
short deterministic fuzz smoke passes.

For fuzzing details, seeds, target policy, and corpus rules, see
`docs/FUZZING.md`.

## For AI coding assistants

Automated agents should read `llms.txt`, `AGENTS.md`, `docs/AI_GUIDE.md`, and
`docs/API_CHEATSHEET.md` and `docs/CONSTRAINTS.md` before changing code or generating downstream examples.
Consumer-facing code should import only `with Zlib;`; child packages are
implementation details.

## Wrapper rules to remember

- One-shot `Inflate`, `Inflate_With_Header (..., Header => Default, ...)`, and
  streaming `Inflate_Init (..., Header => Default)` auto-detect zlib, gzip, or
  raw Deflate input.
- Concrete `Inflate_With_Header` modes (`Zlib_Header`, `GZip`, `Raw_Deflate`)
  are wrapper-strict; `GZip` accepts concatenated members unless
  `GZip_Mode => Single_Member` is requested.
- Streaming compression `Default` means `Zlib_Header`.
- `Deflate`, `Deflate_Stored`, `Deflate_Fixed`, and `Deflate_Dynamic` emit zlib streams.
- `GZip` emits gzip streams.
- `Deflate_Raw` emits raw Deflate payload bytes only.
- Multi-member gzip input is implicit; strict single-member gzip input is
  explicit through `GZip_Member_Mode`. Multi-member gzip output is explicit
  through `GZip_Members` and `GZip_File_Members`.
- ZIP output is explicit through `ZIP`, `ZIP_File`, and `ZIP_Files`; `ZIP_Files`
  supports multi-entry archives and explicit ZIP64 metadata. With a typed
  compression method, pass `Password => Secret` to encrypt the file contents
  with WinZip AES-256. Names stay visible. Use a nonempty secret.

To split a ZIP, call `Split_ZIP_File (Source, "out.zip", 65_536, Status)`
with a new destination. Smaller disks work if each header and the end
records fit. Include any ZIP64 extension and archive comment when sizing
the final disk. Check for `Ok` before using the disks.
Pass ZIP and 7z files with a prepended executable directly to the archive
helpers. Use UTF-8 for 7z passwords and member names.
An empty ZIP or 7z lists zero entries and extracts successfully without
writing files. Reuse the name from the catalogue
to preserve the exact spelling and Unicode representation.

ZIP and 7z file writers preserve source timestamps, Unix permissions and
symbolic links where supported. Extract into a fresh private directory.
Link targets must be relative and stay inside the destination. Link timestamps
and confined link chains are supported. For trusted backups see
[optional Linux metadata](API.md#trusted-linux-metadata).

For multipart 7z use `List_Seven_Zip_Volumes` and
`Extract_Seven_Zip_Volumes_To_File` with the paths in order.

For split ZIP, 7z, RAR or CAB files, use `Discover_Archive_Volumes (First_Path,
Status)` for numbered siblings or a CAB set, or pass all paths in order as `Volume_Paths`
using a `Zlib.Text_Array`. Check the status before using the paths. See [archive extraction](API.md) for link handling
and `Max_Temporary_Bytes` when disk space is limited.

## Writing LZ4, Brotli and XZ

See [codec_writers.adb](../examples/codec_writers.adb) for checked
round trips, an encrypted BZip2 ZIP member and a bounded `Process_Stream` call. For files, use
`Zlib.Compress_File (Zlib.XZ_Stream, Source, Target, Max_Input_Bytes, Status)`.
Check `Status = Zlib.Ok` before using the target. Add `Check => Zlib.XZ_CRC64`
to select a block check or `Tuning => (Finder => Zlib.Binary_Tree, others => <>)`
to try the longer search. Use `Zlib.Adaptive` for automatic search selection.
For callbacks that require all checks before delivery, use `XZ_Verified_Stream`
with a limit on temporary decoded bytes. Use `XZ_Verified_Into` when you own
the temporary buffer and decoder arena. Use `XZ_Verify_File` to check a file without writing decoded data.
To report several damaged blocks, open an index and call `XZ_Verify_All`.
Pass Observe for per-block decoder counters. For repeated reads within
large blocks, build a private directory with `XZ_Build_Checkpoints`,
open it once with `XZ_Open_Checkpoints`, then use `XZ_Read_Saved_Range`.
Keep the source immutable until `XZ_Close_Checkpoints`.
Pass Workers to verify in parallel and Detail to identify the failing stage.
For automatic level selection pass `Profile => (Goal => Zlib.Favor_Speed, others => <>)`.
See [resumable buffers](API.md#resumable-buffers) for bounded output slices. See [push sessions](API.md#push-sessions) for incremental input. For a compressed TAR
archive use the [Tarlib adapters](../tar_streams/README.md).
