# Public API

The root package `Zlib` is the public API entry point. Implementation
child packages are internal details and are not part of the consumer contract.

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
   Seven_Zip_Filter_Delta);
type Seven_Zip_Codec_Method is
  (Seven_Zip_Codec_Deflate, Seven_Zip_Codec_BZip2, Seven_Zip_Codec_LZMA,
   Seven_Zip_Codec_LZMA2, Seven_Zip_Codec_PPMd);
type Seven_Zip_Graph_Method is
  (Seven_Zip_Graph_Copy, Seven_Zip_Graph_Deflate, Seven_Zip_Graph_BZip2,
   Seven_Zip_Graph_LZMA, Seven_Zip_Graph_LZMA2, Seven_Zip_Graph_PPMd,
   Seven_Zip_Graph_Delta, Seven_Zip_Graph_X86_BCJ,
   Seven_Zip_Graph_ARM_BCJ, Seven_Zip_Graph_ARMT_BCJ,
   Seven_Zip_Graph_ARM64_BCJ, Seven_Zip_Graph_PPC_BCJ,
   Seven_Zip_Graph_SPARC_BCJ, Seven_Zip_Graph_IA64_BCJ,
   Seven_Zip_Graph_RISCV_BCJ, Seven_Zip_Graph_BCJ2);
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
deterministic minimal gzip output using the same block modes. The `Deflate_*`
APIs remain zlib-wrapped. Missing input is reported as
`Input_File_Error`; output write failure is reported as `Output_File_Error`;
compression failure preserves the compression `Status_Code`.

`Deflate_Raw` is the explicit raw Deflate compression entry point. `Mode => Stored` emits raw Deflate stored blocks, `Mode => Fixed` emits fixed-Huffman Deflate blocks, `Mode => Dynamic` emits dynamic-Huffman Deflate blocks, and `Mode => Auto` uses the same deterministic block-local Stored/Fixed/Dynamic size-scoring policy as wrapped streaming compression. Raw output has no zlib CMF/FLG header, no Adler-32 footer, no gzip header, no gzip CRC32 trailer, and no gzip ISIZE trailer. `Deflate_Raw_File` provides the same Stored/Fixed/Dynamic/Auto behavior for files. The existing `Deflate_*` APIs remain
zlib-wrapped, and `GZip`/`GZip_File` remain gzip-wrapped.

`ZIP` and `ZIP_File` emit deterministic single-entry ZIP archives with Stored
or Deflate entries. `ZIP_Files` emits deterministic multi-entry ZIP archives
from parallel path/name arrays and can force ZIP64 local, central, and
end-of-central-directory metadata through `Force_ZIP64`. Entry names are safe
relative paths only. The overload with `Directory_Names` also writes one
directory member per name after the files: a zero-length Stored entry named
with a trailing `/`, its UTF-8 name flag set and the DOS directory attribute
(`16#10#`) in its central record. Directory names are given without the `/`,
must be distinct from each other and from the file entry names, and may stand
alone (no files) for a directories-only archive.

`Extract_Archive_File_Entry_To_File` writes one named member of an archive
file to a path. For a ZIP only that member is read, streamed straight to the
output when its method allows and otherwise rebuilt as a single-entry image, so
the cost is the member rather than the archive. A `.7z`, an encrypted member, or
a ZIP needing a password reads the whole image. A name the directory does not
hold is reported as a failure without writing an output file.

Both `Extract_Archive_To_Directory` and `Extract_Archive_File_To_Directory`
require a nonempty destination. An empty path returns `Output_File_Error`.
They validate every member path before creating output. A later payload error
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
ZIP is read from its central directory alone; a `.7z` from its signature
header, its next header, and the packed stream of an encoded header. Either way
the cost is proportional to the number of members rather than to the archive
size. A ZIP needing a password still reads the whole image.

`Count_ZIP_File_Entries` gives the member count a ZIP file states in its end of
central directory record (the ZIP64 record when present), reading only the
file's tail, so the cost does not grow with the archive. The last end record
whose comment fits the file and whose central directory lies before it is the
archive's own, so a stored inner archive's record or a chance `PK 5 6` in member
data is passed over; a ZIP64 record moved by a self-extracting stub is found
right before its locator. A count above `Natural'Last` saturates and sets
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
compresses the filtered bytes with Deflate, BZip2, LZMA, LZMA2, or PPMd, and
writes a two-coder 7z folder with the matching bind pair. The default codec is
LZMA, so x86 executable payloads can be written as BCJ+LZMA with
`Seven_Zip_Filter_X86_BCJ`. RISC-V uses the 7z 24.x compact branch-filter
method ID. The metadata overload also supports Delta distances 1 through 256
and header-only directory entries.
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
`Seven_Zip_LZMA_Files` writes the same file-list shape with independently
LZMA-coded entries using the library default properties.
`Seven_Zip_LZMA2_Files` writes the same file-list shape with independently
LZMA2-coded entries using valid LZMA2 chunks. `Seven_Zip_PPMd_Files` writes
the same file-list shape with independently packed deterministic PPMd entries
using the same verified candidate selection.
File-list writers preserve supported
per-entry source metadata for files and directories.
`Extract_Seven_Zip_Stored` verifies and extracts one named entry from those
Copy-coder, Deflate, BZip2, LZMA, or LZMA2 layouts as the compatibility name,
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
branch/Delta filters, including standard zero-based, reverse-linear, reordered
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
handled by the native password overloads.
`Seven_Zip_PPMd`,
`Seven_Zip_PPMd_File`, and `Seven_Zip_PPMd_Files` emit verified PPMd output
without calling a local `7z` executable; empty PPMd output uses a
range-initialized empty stream, modeled stock-compatible candidates use
generated bytes, repeated and periodic data use specialized verified coding,
and other supported payloads use a verified native root-context
fallback.
Broader unsupported 7z method extraction through the neutral names fails closed
with a non-Ok status.

The ZIP reader uses pure Ada codecs for method 12 BZip2,
method 14 ZIP-LZMA streams, and method 20/93 Zstandard entries in classic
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

The frozen compression-side streaming output contract covers zlib-wrapped and
gzip-wrapped stored Deflate blocks, fixed-Huffman Deflate blocks,
dynamic-Huffman Deflate blocks, and Auto-selected blocks. Supported headers are
`Header => Default`, `Header => Zlib_Header`, and `Header => GZip` with
`Mode => Stored`, `Mode => Fixed`, `Mode => Dynamic`, or `Mode => Auto`.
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

One-shot `Inflate`, `Inflate_Auto`, and `Inflate_With_Header` with
`Header => Default` perform lightweight wrapper auto-detection. Concrete
headers remain wrapper-strict: `Zlib_Header` accepts only zlib-wrapped input,
`GZip` accepts only gzip input, and `Raw_Deflate` accepts only raw Deflate
input. Gzip input accepts concatenated members unless the caller passes
`GZip_Mode => Single_Member`.
Streaming inflate and compression keep `Default` as their zlib wrapper default.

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

The `Deflate_*`, `Deflate`, and matching `Deflate_*_File` APIs produce
zlib-wrapped streams. `GZip` and `GZip_File` produce gzip-wrapped streams. No
one-shot API produces raw Deflate output.

## Streaming compression public API

Streaming compression is exposed only through the root `Zlib` package:

- `Compression_Filter_Type`
- `Deflate_Init`
- `Is_Open`
- `Compress`
- `Compress_Flush`
- `Compress_Stream_End`
- `Compress_Close`

`Deflate_Init` opens or resets a compression filter. It accepts a
`Header_Type` and `Compression_Mode`. Supported zlib/gzip compression wrappers
are `Default`, `Zlib_Header`, and `GZip`. `Default` means exactly
`Zlib_Header`. `Raw_Deflate` supports `Mode => Stored`, `Mode => Fixed`, `Mode => Dynamic`, and `Mode => Auto`.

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

Raw_Deflate compression now supports `Stored`, `Fixed`, `Dynamic`, and `Auto`. Raw output is Deflate block data only: it has no zlib header, no Adler-32 footer, no gzip header, no CRC32 trailer, and no ISIZE trailer. Raw `Auto` uses the same deterministic block-local policy as zlib/gzip Auto. `Deflate_*` APIs remain zlib-wrapped, and `GZip*` APIs remain gzip-wrapped.

## Raw one-shot bridge

`Deflate_Raw` is the public one-shot raw Deflate compression bridge. It supports `Mode => Stored`, `Mode => Fixed`, `Mode => Dynamic`, and `Mode => Auto` and is internally routed through the same raw streaming compression engine used by `Deflate_Init (Header => Raw_Deflate, Mode => ...)`. Its output is Deflate block data only: no zlib CMF/FLG bytes, no Adler-32 footer, no gzip header, no CRC32 trailer, and no ISIZE trailer. The output is intended only for containers or protocols that provide their own framing and integrity checks.

`Deflate_Raw_File` is intentionally thin: it reads the input file, calls `Deflate_Raw`, and writes the returned bytes only when compression succeeds. Missing inputs report `Input_File_Error`; output failures report `Output_File_Error`; compression failures remain status-based and do not leak streaming exceptions. `Deflate`, `Deflate_Stored`, `Deflate_Fixed`, `Deflate_Dynamic`, and `Deflate_File` remain zlib-wrapped APIs. `GZip` and `GZip_File` remain gzip-wrapped APIs.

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

Raw Deflate compression is release-hardened by `zlib_raw_release_tests`, `zlib_raw_cross_wrapper_conformance_tests`, the raw examples, and the raw tools. Raw Deflate inflate convenience APIs are covered by `zlib_inflate_raw_api_tests`. The contract remains unchanged: `Deflate_*` APIs emit zlib-wrapped streams, `GZip*` APIs emit gzip-wrapped streams, `Deflate_Raw*` APIs emit raw Deflate blocks only, `Inflate_Raw*` APIs consume raw Deflate payloads only, `Seven_Zip_Stored*` APIs emit Copy-coder `.7z` archives including header-only directory entries and solid stored file-list archives with no-stream directory entries, `Seven_Zip_Deflate*` APIs emit Deflate `.7z` archives, `Seven_Zip_BZip2*` APIs emit BZip2 `.7z` archives, `Seven_Zip_LZMA*` APIs emit LZMA `.7z` archives, `Seven_Zip_LZMA2*` APIs emit LZMA2 `.7z` archives with valid compressed or uncompressed chunks, `Seven_Zip_Filtered` emits single-entry compressed filtered `.7z` archives, `Seven_Zip_Method_Graph` emits low-level single-entry non-encrypted method-graph `.7z` containers from caller-supplied packed stream bytes, `Extract_Seven_Zip*` APIs extract those supported native 7z layouts including LZMA2 reset/properties, state-reset, state-continuing chunks, native PPMd empty/repeated-symbol/root-symbol/periodic-prefix, stock-7z multi-block streams with LZMA encoded headers, stock-7z no-stream empty-file entries, stock-7z BCJ+PPMd filter chains, and BCJ2 graphs with Copy, PPMd, or supported main pre-coders, `Seven_Zip_PPMd`, `Seven_Zip_PPMd_File`, and `Seven_Zip_PPMd_Files` emit native PPMd 7z archives for this crate's extractor without calling local `7z`, ZIP BZip2, ZIP-LZMA streams, and Zstandard creation and unencrypted extraction for classic and ZIP64 metadata are in-process, `ZIP`/`ZIP_File`/`ZIP_Files` emit ZIP archives, `Inflate`, `Inflate_Auto`, `Inflate_With_Header` with `Header => Default`, and streaming `Inflate_Init` with `Header => Default` auto-detect zlib/gzip/raw input, gzip input accepts concatenated members unless `GZip_Mode => Single_Member` is requested, and concrete inflate modes remain wrapper-strict. `Auto` remains deterministic and block-local.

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

`Sync_Flush` forces currently buffered compression input into the Deflate stream without ending it. It finishes the current block as non-final and emits an empty non-final stored block on a byte boundary. `Full_Flush` currently has the same byte-level behavior because the compressor has no cross-block match history; the distinction is preserved in the API and tests. Neither mode emits zlib/gzip trailers, and `Compress_Stream_End` remains `False` until `Finish`. Flush output may require repeated drain calls with small output buffers. `Finish` after a partially drained flush completes the pending flush work and then finalizes the stream. After stream end, `Sync_Flush` and `Full_Flush` are lifecycle misuse and raise `Status_Error`. Streaming inflate treats `Sync_Flush` and `Full_Flush` as `No_Flush`; Deflate flush markers are ordinary stored blocks.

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

Bounded-memory file helpers are available for consumers that must process files without buffering the complete input or output in memory:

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
