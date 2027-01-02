private with Ada.Finalization;
with Ada.Streams;
with Ada.Streams.Stream_IO;
with Ada.Strings.Unbounded;
with Interfaces;
with System;

package Zlib is
   --  Support level: stable production API.
   --  Standalone public API for explicit zlib, gzip, and raw Deflate handling.
   --
   --  All byte-oriented APIs are binary-safe: data is represented as bytes
   --  and no text encoding, NUL termination, or character conversion is
   --  applied by the library. One-shot operations report failures through
   --  Status_Code. Streaming operations report malformed data through
   --  Zlib_Error and lifecycle misuse through Status_Error.
   --
   --  Independent operations are reentrant and may be called from multiple
   --  Ada tasks at the same time when each task uses its own buffers,
   --  streaming filter objects, and output paths. The package does not add
   --  internal synchronization around caller-owned mutable objects:
   --  Filter_Type, Compression_Filter_Type, shared buffers, and overlapping
   --  filesystem destinations must be protected by the caller if they are
   --  shared between tasks.
   --
   --  This root package owns all shared public types. Child packages are
   --  implementation details and the root spec must not depend on them.

   type Byte is mod 2 ** 8;
   --  One octet of binary compressed data or inflated payload data.

   type Byte_Array is array (Natural range <>) of Byte;
   --  Contiguous binary byte buffer used by one-shot APIs and fixtures.
   --  The caller owns the input buffer. Returned arrays are new values owned
   --  by the caller.

   type Text_Array is
     array (Positive range <>) of Ada.Strings.Unbounded.Unbounded_String;
   --  Parallel list of text values used by file-list container helpers.
   --  Convert ordinary strings with Ada.Strings.Unbounded.To_Unbounded_String.

   type Status_Code is
     (Ok,
      --  Operation completed successfully.
      Invalid_Header,
      --  Wrapper or gzip header is malformed or inconsistent.
      Unsupported_Method,
      --  Compression method or public mode is unsupported for this operation.
      Unsupported_Preset_Dictionary,
      --  Input requires a preset dictionary that was not supplied.
      Invalid_Checksum,
      --  Adler-32, CRC32, ISIZE, or header CRC validation failed.
      Invalid_Block_Type,
      --  Deflate block type is invalid or unsupported by the decoder.
      Invalid_Stored_Block,
      --  Stored Deflate block length and one's-complement length disagree.
      Invalid_Huffman_Code,
      --  Huffman metadata or decoded symbol stream is invalid.
      Invalid_Distance,
      --  Length/distance copy refers outside the available Deflate history.
      Unexpected_End_Of_Input,
      --  Input ended before the selected stream or wrapper was complete.
      Input_File_Error,
      --  Input file could not be opened, read, or represented as bytes.
      Output_File_Error,
      --  Output file could not be created or written.
      Insufficient_Memory,
      --  Not enough memory to hold an intermediate or final result. The input
      --  is not implicated: a well-formed stream or archive reports this when
      --  its decoded payload does not fit, so it must not be read as
      --  Unexpected_End_Of_Input, which means the input really was truncated.
      Password_Required,
      --  The archive or member is encrypted and no password was supplied.
      --  The encryption itself is one this reader supports, so it must not be
      --  read as Unsupported_Method: supplying the password is expected to
      --  succeed, and a caller that can prompt for one should.
      Invalid_Password,
      --  A password was supplied and the encrypted data did not decrypt under
      --  it. Distinguished from Invalid_Checksum, which means an archive this
      --  reader could read was damaged: here the archive is intact as far as
      --  is known and the password is what is wrong.
      Cancelled);
      --  The caller's cancel callback answered True and the operation stopped
      --  before it was complete. Nothing is wrong with the input; whatever was
      --  already written stays where it was written.
   --  Deterministic result code returned by public operations.

   type Compression_Mode is
     (Stored,
      --  Emit stored Deflate blocks without LZ77/Huffman compression.
      Fixed,
      --  Emit fixed-Huffman Deflate blocks with bounded matching.
      Dynamic,
      --  Emit dynamic-Huffman Deflate blocks with bounded matching.
      Auto);
      --  Choose the smallest valid Stored, Fixed, or Dynamic block output.
   --  Public compression policy selector. Stored, Fixed, and Dynamic select
   --  the matching Deflate block policy. Auto is block-local for wrapped,
   --  gzip, and raw output: each pending block chooses the smallest valid
   --  Stored, Fixed, or Dynamic candidate by deterministic size scoring.
   --  Equal scored blocks use the tie-breaker Stored, then Fixed, then Dynamic.

   type Compression_Level is range 0 .. 9;
   --  Public broad compression-effort selector. Level 0 maps to Stored,
   --  level 1 maps to Fixed, levels 2 .. 3 map to greedy Auto, levels
   --  4 .. 7 map to lazy Auto, and levels 8 .. 9 map to bounded-optimal
   --  Auto with progressively higher bounded hash-chain effort.
   --  Levels are a convenience policy and do not replace Compression_Mode.

   Default_Level : constant Compression_Level := 6;
   --  Default broad compression-effort level used by consumers that want a
   --  stable conventional default instead of exact block-strategy control.

   type Header_Type is
     (Default,
      --  Inflate wrapper auto-detection; zlib default for compression APIs.
      Zlib_Header,
      --  zlib wrapper with Deflate payload and Adler-32 trailer.
      GZip,
      --  gzip member syntax with CRC32 and ISIZE trailer validation.
      Raw_Deflate);
      --  Bare Deflate payload with no wrapper or trailer checksum.
   --  Wrapper/header mode. For inflate APIs, Default performs
   --  lightweight wrapper auto-detection: syntactic zlib headers select
   --  Zlib_Header, syntactic gzip headers select GZip, and other input is
   --  attempted as Raw_Deflate. Compression APIs keep Default as their zlib
   --  wrapper default. Zlib_Header expects a zlib wrapper, Deflate payload,
   --  and Adler-32 trailer. GZip expects gzip member syntax and validates
   --  CRC32/ISIZE. Raw_Deflate expects only a Deflate payload and performs no
   --  wrapper, trailer, or checksum validation.

   type GZip_Member_Mode is
     (Single_Member,
      --  Accept exactly one gzip member and reject trailing gzip members.
      Multi_Member);
      --  Accept concatenated gzip members and concatenate decoded payloads.
   --  Gzip member handling policy. One-shot and streaming gzip inflate APIs
   --  use Multi_Member unless a caller passes Single_Member explicitly through
   --  the overload with GZip_Mode.

   type Seven_Zip_Filter_Method is
     (Seven_Zip_Filter_X86_BCJ,
      --  x86 BCJ executable-code pre-filter.
      Seven_Zip_Filter_ARM_BCJ,
      --  ARM BCJ executable-code pre-filter.
      Seven_Zip_Filter_ARMT_BCJ,
      --  ARM Thumb BCJ executable-code pre-filter.
      Seven_Zip_Filter_ARM64_BCJ,
      --  ARM64 BCJ executable-code pre-filter.
      Seven_Zip_Filter_PPC_BCJ,
      --  PowerPC BCJ executable-code pre-filter.
      Seven_Zip_Filter_SPARC_BCJ,
      --  SPARC BCJ executable-code pre-filter.
      Seven_Zip_Filter_IA64_BCJ,
      --  IA-64 BCJ executable-code pre-filter.
      Seven_Zip_Filter_RISCV_BCJ,
      --  RISC-V BCJ executable-code pre-filter.
      Seven_Zip_Filter_Delta,
      --  Byte-wise Delta pre-filter with distance 1.
      Seven_Zip_Filter_Swap2,
      --  Reverse each complete two-byte word.
      Seven_Zip_Filter_Swap4);
      --  Reverse each complete four-byte word. Both swaps preserve a partial final word.
   --  Public 7z pre-filter selector for compressed filtered archive writers.
   --  Filters are applied before the terminal compression coder and reversed
   --  after decompression by 7z extractors.

   type Seven_Zip_Codec_Method is
     (Seven_Zip_Codec_Deflate,
      --  Raw Deflate terminal 7z coder.
      Seven_Zip_Codec_BZip2,
      --  BZip2 terminal 7z coder.
      Seven_Zip_Codec_LZMA,
      --  LZMA terminal 7z coder.
      Seven_Zip_Codec_LZMA2,
      --  LZMA2 terminal 7z coder.
      Seven_Zip_Codec_PPMd,
      --  PPMd terminal 7z coder.
      Seven_Zip_Codec_Deflate64);
      --  Deflate64 terminal coder with a 64 KiB history window.
   --  Public terminal codec selector for compressed filtered 7z writers.

   type Seven_Zip_Graph_Method is
     (Seven_Zip_Graph_Copy,
      --  7z Copy coder.
      Seven_Zip_Graph_Deflate,
      --  7z Deflate coder.
      Seven_Zip_Graph_BZip2,
      --  7z BZip2 coder.
      Seven_Zip_Graph_LZMA,
      --  7z LZMA coder using this library's default properties.
      Seven_Zip_Graph_LZMA2,
      --  7z LZMA2 coder using this library's default properties.
      Seven_Zip_Graph_PPMd,
      --  7z PPMd coder using this library's default properties.
      Seven_Zip_Graph_Delta,
      --  7z Delta filter.
      Seven_Zip_Graph_X86_BCJ,
      --  x86 BCJ filter.
      Seven_Zip_Graph_ARM_BCJ,
      --  ARM BCJ filter.
      Seven_Zip_Graph_ARMT_BCJ,
      --  ARM Thumb BCJ filter.
      Seven_Zip_Graph_ARM64_BCJ,
      --  ARM64 BCJ filter.
      Seven_Zip_Graph_PPC_BCJ,
      --  PowerPC BCJ filter.
      Seven_Zip_Graph_SPARC_BCJ,
      --  SPARC BCJ filter.
      Seven_Zip_Graph_IA64_BCJ,
      --  IA-64 BCJ filter.
      Seven_Zip_Graph_RISCV_BCJ,
      --  RISC-V BCJ filter.
      Seven_Zip_Graph_BCJ2,
      --  x86 BCJ2 graph coder with four input streams.
      Seven_Zip_Graph_Deflate64,
      --  Deflate64 coder for a caller-supplied packed stream.
      Seven_Zip_Graph_Swap2,
      --  Two-byte swap filter.
      Seven_Zip_Graph_Swap4);
      --  Four-byte swap filter.
   --  Public non-encrypted 7z graph method selector.

   type Seven_Zip_Graph_Coder is record
      Method         : Seven_Zip_Graph_Method := Seven_Zip_Graph_Copy;
      Delta_Distance : Positive := 1;
   end record;
   --  One coder in a low-level 7z folder graph. Delta_Distance is used only
   --  for Seven_Zip_Graph_Delta and must be in 1 .. 256.

   type Seven_Zip_Graph_Coder_Array is
     array (Positive range <>) of Seven_Zip_Graph_Coder;
   --  Ordered coder list for a low-level 7z folder graph.

   type Seven_Zip_Bind_Pair is record
      In_Index  : Natural := 0;
      Out_Index : Natural := 0;
   end record;
   --  One 7z folder bind pair. Indices are zero-based 7z stream indices.

   type Seven_Zip_Bind_Pair_Array is
     array (Positive range <>) of Seven_Zip_Bind_Pair;
   --  Bind-pair list for a low-level 7z folder graph.

   type Seven_Zip_Stream_Index_Array is array (Positive range <>) of Natural;
   --  Zero-based packed stream indices for a low-level 7z folder graph.

   type Seven_Zip_Size_Array is
     array (Positive range <>) of Interfaces.Unsigned_64;
   --  Packed or unpacked stream sizes for a low-level 7z folder graph.

   function Status_Image (Status : Status_Code) return String
     with SPARK_Mode => On;
   --  Return release-contract human-readable text for Status.
   --  @param Status status code to format
   --  @return release-contract status text

   function Looks_Like_Zlib_Header (Input : Byte_Array) return Boolean
     with SPARK_Mode => On;
   --  Return True when Input starts with a syntactically valid zlib CMF/FLG
   --  header for the Deflate compression method. This is a lightweight header
   --  discriminator for callers that need to distinguish zlib-wrapped Deflate
   --  from raw Deflate before attempting full decode; it does not validate the
   --  compressed payload or trailer checksum.
   --  @param Input bytes whose first two octets may be a zlib header
   --  @return True when the first two bytes satisfy zlib CMF/FLG checks

   function Looks_Like_GZip_Header (Input : Byte_Array) return Boolean
     with SPARK_Mode => On;
   --  Return True when Input starts with a syntactically valid minimal gzip
   --  member header prefix for the Deflate compression method. This lightweight
   --  discriminator checks ID1, ID2, CM, and reserved FLG bits only; it does not
   --  validate optional header fields, payload bytes, CRC32, ISIZE, or member
   --  completeness.
   --  @param Input bytes whose first four octets may be a gzip member header
   --  @return True when the gzip magic, method, and reserved flags are valid

   function Inflate
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array;
   --  Decode one complete compressed stream using implicit wrapper
   --  auto-detection. Syntactic zlib headers select Zlib_Header, syntactic
   --  gzip headers select GZip with Multi_Member policy, and other input is
   --  attempted as Raw_Deflate. Use Inflate_With_Header with a concrete Header
   --  value for strict wrapper boundaries.
   --  @param Input complete zlib, gzip, or raw Deflate stream
   --  @param Status set to Ok on success or a deterministic failure code
   --  @return inflated bytes when Status is Ok; otherwise invalid partial data

   function Inflate_With_Header
     (Input : Byte_Array; Header : Header_Type; Status : out Status_Code)
      return Byte_Array;
   --  Decode one complete compressed stream using Header. Header => Default
   --  performs the same implicit auto-detection as Inflate. Concrete Header
   --  values select strict zlib, gzip multi-member, or raw Deflate decoding.
   --  Use the overload with GZip_Mode => Single_Member to reject concatenated
   --  gzip input.
   --  @param Input complete compressed stream for the selected Header
   --  @param Header wrapper/header mode to decode
   --  @param Status set to Ok on success or a deterministic failure code
   --  @return inflated bytes when Status is Ok; otherwise invalid partial data

   function Inflate_Limited
     (Input            : Byte_Array;
      Header           : Header_Type;
      Max_Output_Bytes : Natural;
      Status           : out Status_Code) return Byte_Array;
   --  Decode one complete compressed stream like Inflate_With_Header, but
   --  stop as soon as the decoded bytes would exceed Max_Output_Bytes, so a
   --  small hostile stream cannot inflate without bound. Header => Default
   --  auto-detects the wrapper as Inflate does; gzip input uses the
   --  Multi_Member policy.
   --  @param Input complete compressed stream for the selected Header
   --  @param Header wrapper/header mode to decode
   --  @param Max_Output_Bytes maximum decoded bytes retained; a longer stream
   --  fails with Insufficient_Memory
   --  @param Status set to Ok on success or a deterministic failure code
   --  @return inflated bytes when Status is Ok; empty after Insufficient_Memory;
   --  otherwise invalid partial data

   function Inflate_Auto
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array;
   --  Decode one complete compressed stream by the same lightweight wrapper
   --  discrimination. Syntactic zlib headers select Zlib_Header, syntactic
   --  gzip headers select GZip with Multi_Member policy, and all other input
   --  is attempted as Raw_Deflate. This is equivalent to Inflate and to
   --  Inflate_With_Header with Header => Default. Call Inflate_With_Header with
   --  a concrete Header value for strict wrapper boundaries.
   --  @param Input complete compressed stream
   --  @param Status set to Ok on success or a deterministic failure code
   --  @return inflated bytes when Status is Ok; otherwise invalid partial data

   function Inflate_Raw
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array;
   --  Decode one complete raw Deflate payload. This is exactly equivalent
   --  to Inflate_With_Header with Header => Raw_Deflate. It does not
   --  auto-detect zlib or gzip wrappers.
   --  @param Input complete raw Deflate payload with no wrapper or trailer
   --  @param Status set to Ok on success or a deterministic failure code
   --  @return inflated bytes when Status is Ok; otherwise invalid partial data

   subtype Compression_Workers is Positive range 1 .. 16;
   type XZ_Check is (XZ_None, XZ_CRC32, XZ_CRC64, XZ_SHA256);

   type XZ_Filter_Kind is (XZ_Delta, XZ_X86, XZ_PPC, XZ_IA64, XZ_ARM, XZ_Thumb, XZ_SPARC, XZ_ARM64, XZ_RISCV);
   type XZ_Filter is record
      Kind : XZ_Filter_Kind;
      Distance : Positive range 1 .. 256 := 1;
      Start_Offset : Interfaces.Unsigned_32 := 0;
   end record;
   type XZ_Filter_Array is array (Positive range <>) of XZ_Filter;

   type XZ_Match_Finder is (Hash_Chain, Binary_Tree, Hash_Chain_4, Binary_Tree_4, Adaptive, Full_Optimal);
   type XZ_Tuning is record
      LC : Natural range 0 .. 4 := 3;
      LP : Natural range 0 .. 4 := 0;
      PB : Natural range 0 .. 4 := 2;
      Finder : XZ_Match_Finder := Hash_Chain;
      Nice_Length : Positive range 3 .. 273 := 128;
      Search_Depth : Natural range 0 .. 4_096 := 0;
      Auto_Filter : Boolean := False;
   end record;
   --  LC + LP must be at most four. Zero depth uses the level default.
   --  Automatic prefilter selection applies only without explicit filters.

   subtype XZ_Block_Size is Positive range 1 .. 536_870_912;
   --  Independent XZ encoder block size in bytes.

   type XZ_Options is record
      Level : Positive range 1 .. 9 := 3;
      Dictionary_Log : Positive range 12 .. 30 := 16;
   end record;
   --  Level controls search depth and parsing strategy. Dictionary size in
   --  bytes is two raised to Dictionary_Log. These are native encoder settings.

   type XZ_Goal is (Manual, Favor_Speed, Favor_Ratio, Extreme, Extreme_Max);
   type XZ_Profile is record
      Goal : XZ_Goal := Manual;
      Adaptive_Properties, Adaptive_Blocks : Boolean := False;
      Dictionary_Bytes : Natural range 0 .. 1_073_741_824 := 0;
   end record;
   --  Zero uses Dictionary_Log. Other sizes are rounded up to an XZ
   --  dictionary property. Automatic choices are made independently per block.
   function XZ_Select_Block (Sample : Byte_Array; Maximum : XZ_Block_Size) return XZ_Block_Size;
   --  @param Sample bytes used to estimate compressibility
   --  @param Maximum upper bound on the selected block length
   --  @return selected plain block size in bytes
   procedure XZ_Select_Settings
     (Sample : Byte_Array; Profile : XZ_Profile; Options : in out XZ_Options; Tuning : in out XZ_Tuning);
   --  Examine at most 8 KiB. Manual keeps the requested search and level.
   --  @param Sample bytes used to estimate compressibility
   --  @param Profile XZ effort goal and adaptive settings
   --  @param Options initial and selected level and dictionary
   --  @param Tuning initial and selected search parameters

   --  Progress callbacks run on the caller task. Return False to cancel.
   --  Counters are cumulative within an operation or push session.
   function XZ_Compress_Bound
     (Input_Bytes : Natural; Block_Bytes : XZ_Block_Size := XZ_Block_Size'Last)
      return Interfaces.Unsigned_64;
   --  Worst-case output capacity for the array, arena or fixed-block stream writer.
   --  @param Input_Bytes source length in bytes
   --  @param Block_Bytes maximum plain bytes per block
   --  @return upper bound on encoded bytes

   type XZ_Memory_Plan is record
      Settings : XZ_Options;
      Block_Bytes : XZ_Block_Size;
      Workers : Compression_Workers;
      Reserved_Bytes, Arena_Bytes : Interfaces.Unsigned_64;
   end record;
   procedure XZ_Plan_Encoding
     (Budget : Interfaces.Unsigned_64; Plan : out XZ_Memory_Plan; Status : out Status_Code;
      Options : XZ_Options := (others => <>); Block_Bytes : XZ_Block_Size := 65_536;
      Workers : Compression_Workers := 1; Finder : XZ_Match_Finder := Hash_Chain;
      Profile : XZ_Profile := (others => <>));
   --  Select a block size, dictionary and worker count within a Process_Stream budget.
   --  @param Budget available workspace bytes
   --  @param Plan selected settings and memory reservation
   --  @param Status Ok on success or the failure code
   --  @param Options compression level and dictionary settings
   --  @param Block_Bytes maximum plain bytes per block
   --  @param Workers worker count for independent blocks
   --  @param Finder match search strategy
   --  @param Profile XZ effort goal and adaptive settings
   function XZ_Decode_Memory
     (Block_Bytes, Index_Bytes : Natural; Workers : Compression_Workers := 1) return Interfaces.Unsigned_64;
   --  Workspace reservation for a bounded XZ callback decode.
   --  @param Block_Bytes maximum plain bytes per block
   --  @param Index_Bytes index storage allowance in bytes
   --  @param Workers worker count for independent blocks
   --  @return combined decoder reservation in bytes

   type XZ_Failure_Stage is
     (XZ_Source, XZ_Block_Header, XZ_Filter_Properties, XZ_Payload, XZ_Sizes, XZ_Padding, XZ_Integrity);
   type XZ_Diagnostic is record
      Stream_Number, Block_Number : Natural := 0;
      File_Offset, Plain_Offset : Interfaces.Unsigned_64 := 0;
   end record;
   --  Numbers are one-based, zero if unknown. Offsets are zero-based.
   procedure XZ_Verify
     (Input : Byte_Array; Max_Output_Bytes : Interfaces.Unsigned_64;
      Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Index_Bytes : Natural := 4_194_304;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Diagnostic : access XZ_Diagnostic := null);
   --  Decode and validate the entire image without retaining the result.
   --  @param Input source bytes
   --  @param Max_Output_Bytes cumulative output byte limit
   --  @param Decoded_Size total number of decoded bytes
   --  @param Status Ok on success or the failure code
   --  @param Max_Index_Bytes maximum encoded index size in bytes per stream
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @param Max_Dictionary_Bytes maximum declared dictionary size in bytes
   --  @param Diagnostic optional failure location
   procedure XZ_Verify_File
     (Path : String; Max_Output_Bytes : Interfaces.Unsigned_64;
      Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Index_Bytes : Natural := 4_194_304;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Diagnostic : access XZ_Diagnostic := null);
   --  Check all blocks, checksums and stream metadata with bounded reads.
   --  @param Path XZ source file path
   --  @param Max_Output_Bytes cumulative output byte limit
   --  @param Decoded_Size total number of decoded bytes
   --  @param Status Ok on success or the failure code
   --  @param Max_Index_Bytes maximum encoded index size in bytes per stream
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @param Max_Dictionary_Bytes maximum declared dictionary size in bytes
   --  @param Diagnostic optional failure location

   procedure XZ_Plan_Decoding
     (Budget : Interfaces.Unsigned_64; Block_Bytes, Index_Bytes : Natural;
      Requested : Compression_Workers; Workers : out Compression_Workers;
      Reserved_Bytes : out Interfaces.Unsigned_64; Status : out Status_Code);
   --  Choose the largest affordable batch, falling back to serial decoding.
   --  @param Budget available workspace bytes
   --  @param Block_Bytes maximum plain bytes per block
   --  @param Index_Bytes index storage allowance in bytes
   --  @param Requested preferred number of workers
   --  @param Workers selected worker count within the budget
   --  @param Reserved_Bytes combined reservation for the selected worker count
   --  @param Status Ok on success or the failure code
   procedure XZ_Decode_Stream_64
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Interfaces.Unsigned_64; Decoded_Size : out Interfaces.Unsigned_64;
      Status : out Status_Code; Max_Block_Bytes : Natural := Natural'Last; Max_Index_Bytes : Natural := 4_194_304;
      Workers : Compression_Workers := 1; Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Diagnostic : access XZ_Diagnostic := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64) return Boolean := null);
   --  Workers is an upper bound. Use the planner for the actual reservation.
   --  @param Read source callback that fills a prefix of each buffer
   --  @param Count bytes supplied by Read, zero at EOF
   --  @param Consumer synchronous receiver for decoded bytes
   --  @param Continue clear in the callback to stop delivery
   --  @param Max_Output_Bytes cumulative output byte limit
   --  @param Decoded_Size total number of decoded bytes
   --  @param Status Ok on success or the failure code
   --  @param Max_Block_Bytes maximum decoded size of one block
   --  @param Max_Index_Bytes maximum encoded index size in bytes per stream
   --  @param Workers worker count for independent blocks
   --  @param Max_Memory_Bytes combined memory budget in bytes
   --  @param Max_Dictionary_Bytes maximum declared dictionary size in bytes
   --  @param Diagnostic optional failure location
   --  @param Progress optional cumulative progress callback returning False to cancel
   procedure XZ_File_To_Consumer_64
     (Path : String; Max_Input_Bytes, Max_Output_Bytes : Interfaces.Unsigned_64;
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Diagnostic : access XZ_Diagnostic := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64) return Boolean := null);
   --  File adapter with 64-bit transfer limits. Use Compress_File for 64-bit encoding.
   --  @param Path XZ source file path
   --  @param Max_Input_Bytes compressed input byte limit
   --  @param Max_Output_Bytes cumulative output byte limit
   --  @param Consumer synchronous receiver for decoded bytes
   --  @param Continue clear in the callback to stop delivery
   --  @param Decoded_Size total number of decoded bytes
   --  @param Status Ok on success or the failure code
   --  @param Max_Dictionary_Bytes maximum declared dictionary size in bytes
   --  @param Diagnostic optional failure location
   --  @param Progress optional cumulative progress callback returning False to cancel
   procedure XZ_Decompress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Block_Bytes : Natural := Natural'Last; Max_Index_Bytes : Natural := Natural'Last;
      Workers : Compression_Workers := 1;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null);
   --  With one worker, output can precede block verification. Parallel workers
   --  stage complete blocks and deliver verified batches in input order.
   --  Limits cover cumulative decoded bytes, decoded block size and index size.
   --  Reject oversized declared output before decoding a block. Index size
   --  includes the indicator, count, records, padding and CRC32.
   --  Clear Continue to stop delivery. Workers may already have read ahead.
   --  A read count larger than the requested slice returns Input_File_Error.
   --  @param Workers maximum concurrent block decoders
   --  @param Max_Memory_Bytes combined parallel workspace and index budget
   --  @param Cancel optional predicate polled on the caller task
   --  @param Read fills the supplied slice and sets Count
   --  @param Count number of bytes read, zero at end of input
   --  @param Consumer receives consecutive output slices synchronously
   --  @param Continue clear to stop without checking the unread suffix
   --  @param Max_Output_Bytes cumulative decoded byte limit
   --  @param Decoded_Size number of bytes delivered
   --  @param Status Ok on success or the failure code
   --  @param Max_Block_Bytes maximum decoded size of one XZ block
   --  @param Max_Index_Bytes maximum encoded index size per XZ stream
   --  @param Progress optional cumulative progress callback returning False to cancel

   function XZ
     (Input : Byte_Array; Max_Output_Bytes : Natural; Status : out Status_Code;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array;
   --  Apply a cumulative decoded byte limit across all XZ streams and blocks.
   --  Return Insufficient_Memory before decoding a block exceeding the limit.
   --  @param Input source bytes
   --  @param Max_Output_Bytes cumulative decoded byte limit
   --  @param Status Ok on success or the failure code
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @return decoded bytes on success or an empty array on failure

   function XZ
     (Input : Byte_Array; Status : out Status_Code;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array;
   --  Decode concatenated XZ streams and optional four-byte stream padding.
   --  LZMA2 blocks with no check, CRC32, CRC64 and SHA-256 are supported.
   --  Other XZ layouts fail closed with Unsupported_Method or Invalid_Header.
   --  @param Input complete XZ stream
   --  @param Status set to Ok on success or a deterministic failure code
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @return decoded bytes when Status is Ok; otherwise empty array

   function XZ
     (Input : Byte_Array; Max_Output_Bytes : Natural; Status : out Status_Code;
      Workers : Compression_Workers;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array;
   --  Validate XZ indexes and decode independent blocks in bounded batches.
   --  Includes concatenated streams and verifies every block before returning.
   --  @param Max_Memory_Bytes combined budget for index, result and workers
   --  @param Cancel optional predicate polled on the caller task
   --  @param Input complete XZ image
   --  @param Max_Output_Bytes cumulative decoded byte limit
   --  @param Status Ok on success or the failure code
   --  @param Workers maximum number of concurrent decoders
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @return decoded bytes on success or an empty array on failure

   function XZ_Read_Range
     (Input : Byte_Array; Offset : Interfaces.Unsigned_64; Length : Natural; Status : out Status_Code;
      Workers : Compression_Workers := 1; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array;
   --  Read an exact range across indexed XZ blocks and concatenated streams.
   --  All stream headers, indexes and footers are checked. Only overlapping
   --  blocks are decoded and verified. Invalid ranges return Invalid_Header.
   --  @param Max_Memory_Bytes combined budget for index, result and workers
   --  @param Cancel optional predicate polled on the caller task
   --  @param Input complete XZ image
   --  @param Offset zero-based offset in the uncompressed data
   --  @param Length requested byte count
   --  @param Status Ok on success or the failure code
   --  @param Workers maximum number of concurrent decoders
   --  @param Max_Block_Bytes decoded byte limit per selected block
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @return requested bytes on success or an empty array on failure

   type XZ_Statistics is record
      Input_Bytes, Output_Bytes, Blocks, Peak_Buffer_Bytes, Spilled_Bytes,
        Parallel_Batches, Cache_Hits, Decoded_Blocks : Interfaces.Unsigned_64 := 0;
   end record;
   type XZ_Seek_Index is limited private;
   --  Owns an open file, block offsets and reusable per-worker history.
   --  Keep the source unchanged. XZ_Read_Shared, shared XZ_Read_Ranges and
   --  XZ_Prefetch_Request may run concurrently on one index.

   type XZ_Stream_Metadata is record
      File_Offset, Packed_Bytes, Plain_Offset, Plain_Bytes, Padding_Bytes : Interfaces.Unsigned_64 := 0;
      First_Block, Block_Count : Natural := 0;
      Check : XZ_Check := XZ_None;
   end record;
   type XZ_Block_Info is private;
   type XZ_Block_Table is array (Positive range <>) of XZ_Block_Info;
   type XZ_Table_Access is access all XZ_Block_Table;
   type XZ_Stream_Table is array (Positive range <>) of XZ_Stream_Metadata;
   type XZ_Stream_Access is access all XZ_Stream_Table;
   type XZ_Index_Storage is record
      Blocks : XZ_Table_Access;
      Directory : XZ_Stream_Access;
   end record;
   --  Supply both one-based arrays or neither. Keep borrowed storage exclusive until close.
   type XZ_Read_At is access procedure
     (Offset : Interfaces.Unsigned_64; Data : out Byte_Array; Count : out Natural);
   --  Serialized reads at zero-based offsets. Short reads are retried. Zero indicates failure.
   procedure XZ_Inspect_Stream
     (Index : XZ_Seek_Index; Number : Positive; Info : out XZ_Stream_Metadata; Status : out Status_Code);
   --  Report one-based stream and block numbers and zero-based byte offsets.
   --  @param Index reusable XZ seek index
   --  @param Number one-based stream number
   --  @param Info metadata for the selected entry
   --  @param Status Ok on success or the failure code
   procedure XZ_Open_Index
     (Index : in out XZ_Seek_Index; Image : Byte_Array; Status : out Status_Code;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Storage : XZ_Index_Storage := (others => <>));
   --  Own a snapshot of Image until close. The budget includes the copy.
   --  @param Index reusable XZ seek index
   --  @param Image complete XZ image copied into the index
   --  @param Status Ok on success or the failure code
   --  @param Max_Memory_Bytes combined memory budget in bytes
   --  @param Cancel optional predicate returning True to cancel
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @param Storage optional borrowed block and stream tables

   procedure XZ_Open_Index
     (Index : in out XZ_Seek_Index; Path : String; Status : out Status_Code;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Storage : XZ_Index_Storage := (others => <>));
   --  Close any previous index and validate the metadata of each XZ stream.
   --  @param Index reusable file index
   --  @param Path input file
   --  @param Status Ok on success or the failure code
   --  @param Max_Memory_Bytes total index and read workspace budget
   --  @param Cancel optional caller-side cancellation predicate
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @param Storage optional borrowed block and stream tables

   procedure XZ_Open_Index
     (Index : in out XZ_Seek_Index; Read_At : not null XZ_Read_At; Size : Interfaces.Unsigned_64;
      Status : out Status_Code; Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Storage : XZ_Index_Storage := (others => <>));
   --  Keep the source stable and available until close.
   --  @param Index reusable XZ seek index
   --  @param Read_At positional data source with zero-based compressed offsets
   --  @param Size compressed source length in bytes
   --  @param Status Ok on success or the failure code
   --  @param Max_Memory_Bytes combined memory budget in bytes
   --  @param Storage optional borrowed block and stream tables
   procedure XZ_Open_Disk_Index
     (Index : in out XZ_Seek_Index; Read_At : not null XZ_Read_At; Size : Interfaces.Unsigned_64;
      Status : out Status_Code; Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null);
   --  Store remote block records in an anonymous file. Keep the remote object immutable.
   --  @param Index reusable XZ seek index
   --  @param Read_At positional data source with zero-based compressed offsets
   --  @param Size compressed source length in bytes
   --  @param Status Ok on success or the failure code
   --  @param Max_Memory_Bytes combined memory budget in bytes
   --  @param Cancel optional predicate returning True to cancel
   procedure XZ_Open_Disk_Index
     (Index : in out XZ_Seek_Index; Path : String; Status : out Status_Code;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null);
   --  Build an anonymous disk directory. Only stream descriptors stay resident.
   --  @param Index reusable XZ seek index
   --  @param Path XZ source file path
   --  @param Status Ok on success or the failure code
   --  @param Max_Memory_Bytes combined memory budget in bytes
   --  @param Cancel optional predicate returning True to cancel
   procedure XZ_Save_Index
     (Index : in out XZ_Seek_Index; Sidecar : String; Status : out Status_Code; Disk_Backed : Boolean := False;
      Paged : Boolean := False);
   --  Versions 3 through 5 fingerprint the full source with SHA-256. Default loading verifies the fingerprint.
   --  A sidecar that refers to the open source file returns Invalid_Header without replacing it.
   --  Use Disk_Backed for both save and load to keep block records on disk.
   --  @param Index reusable XZ seek index
   --  @param Sidecar separate path for persistent index metadata
   --  @param Status Ok on success or the failure code
   --  @param Disk_Backed write directly addressable records
   --  @param Paged use independently checksummed pages with Disk_Backed
   procedure XZ_Load_Index
     (Index : in out XZ_Seek_Index; Path, Sidecar : String; Status : out Status_Code;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last; Trusted : Boolean := False;
      Disk_Backed : Boolean := False);
   --  @param Index reusable XZ seek index
   --  @param Path XZ source file path
   --  @param Sidecar separate path for persistent index metadata
   --  @param Status Ok on success or the failure code
   --  @param Max_Memory_Bytes combined memory budget in bytes
   --  @param Disk_Backed load version 4 or 5 block records directly from the sidecar
   --  @param Trusted skip the metadata scan only for a stable source with a v2 to v4 sidecar
   procedure XZ_Load_Index
     (Index : in out XZ_Seek_Index; Read_At : not null XZ_Read_At; Size : Interfaces.Unsigned_64;
      Sidecar : String; Status : out Status_Code;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last; Trusted : Boolean := False;
      Disk_Backed : Boolean := False);
   --  Default loading revalidates metadata. Trusted skips the scan for a known
   --  immutable source and a version 2 to 4 sidecar with matching size and valid CRC.
   --  @param Index reusable XZ seek index
   --  @param Read_At positional data source with zero-based compressed offsets
   --  @param Size compressed source length in bytes
   --  @param Sidecar separate path for persistent index metadata
   --  @param Status Ok on success or the failure code
   --  @param Max_Memory_Bytes combined memory budget in bytes
   --  @param Disk_Backed load version 4 or 5 block records directly from the sidecar
   --  @param Trusted skip the metadata scan only for a stable source with a v2 to v4 sidecar
   procedure XZ_Close_Index (Index : in out XZ_Seek_Index);
   --  Release the file and all cached memory. Safe to repeat and automatic at scope exit.
   --  @param Index index to release

   function XZ_Indexed_Size (Index : XZ_Seek_Index) return Interfaces.Unsigned_64;
   --  @param Index file index
   --  @return total indexed decoded bytes, zero for a closed index

   function XZ_Read_Indexed
     (Index : in out XZ_Seek_Index; Offset : Interfaces.Unsigned_64; Length : Natural; Status : out Status_Code;
      Workers : Compression_Workers := 1; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array;
   --  Read a decoded interval from an open index. Only selected blocks are verified.
   --  @param Index open index and reusable decoder workspace
   --  @param Offset zero-based decoded offset
   --  @param Length requested bytes
   --  @param Status Ok on success or the failure code
   --  @param Workers maximum concurrent jobs
   --  @param Max_Block_Bytes maximum decoded size of each selected block
   --  @param Cancel optional caller-side cancellation predicate
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @return requested bytes or an empty array on failure

   function XZ_Read_File_Range
     (Path : String; Offset : Interfaces.Unsigned_64; Length : Natural; Status : out Status_Code;
      Workers : Compression_Workers := 1; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array;
   --  Open, read and close an indexed XZ file.
   --  @param Path input file
   --  @param Offset zero-based decoded offset
   --  @param Length requested bytes
   --  @param Status Ok on success or the failure code
   --  @param Workers maximum concurrent jobs
   --  @param Max_Block_Bytes maximum decoded size of each selected block
   --  @param Max_Memory_Bytes combined budget for index, result and workers
   --  @param Cancel optional caller-side cancellation predicate
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @return requested bytes or an empty array on failure

   type XZ_Interval is record
      Offset, Length : Interfaces.Unsigned_64;
   end record;
   type XZ_Intervals is array (Positive range <>) of XZ_Interval;
   type XZ_Eviction is (FIFO, Least_Recently_Used);
   type XZ_Cache_Buffer is access all Byte_Array;
   procedure XZ_Set_Cache
     (Index : in out XZ_Seek_Index; Bytes : Interfaces.Unsigned_64; Policy : XZ_Eviction := FIFO;
      Storage : XZ_Cache_Buffer := null; Slots : Compression_Workers := 16);
   --  Evict all entries and set the byte ceiling for up to 16 verified blocks.
   --  Borrowed Storage is split into Slots equal slices. Keep it exclusive until reset or close.
   --  @param Index reusable XZ seek index
   --  @param Bytes cache capacity in bytes, zero to disable
   --  @param Policy eviction order for verified blocks
   --  @param Storage optional borrowed storage divided into equal slots
   --  @param Slots maximum number of cached blocks
   function XZ_Index_Usage (Index : XZ_Seek_Index) return XZ_Statistics;
   --  @param Index open index whose counters are queried
   --  @return cumulative read and cache statistics
   type XZ_Decode_Counters is record
      Literals, Matches, Repetitions, Short_Reps, Matched_Bytes, Stored_Bytes,
        Dictionary_Resets, Maximum_Distance, Peak_History : Interfaces.Unsigned_64 := 0;
   end record;
   type XZ_Decode_Statistics is record
      Counters : XZ_Decode_Counters;
      Location : XZ_Diagnostic;
      Packed_Bytes, Plain_Bytes, Produced_Bytes, Detection_Offset : Interfaces.Unsigned_64;
      Elapsed : Duration;
      Result : Status_Code;
      Stage : XZ_Failure_Stage;
   end record;
   --  Detection_Offset is the absolute detection byte, or the end on success.
   --  A check mismatch locates the differing check byte, not the cause of corruption.
   procedure XZ_Read_Ranges
     (Index : in out XZ_Seek_Index; Requests : XZ_Intervals;
      Consumer : not null access procedure
        (Request : Positive; Offset : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean);
      Status : out Status_Code; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Diagnostic : access XZ_Diagnostic := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64) return Boolean := null;
      Workers : Compression_Workers := 1; Shared : Boolean := False;
      Observe : access procedure (Stats : XZ_Decode_Statistics) := null);
   --  Validate every interval before output. Visit blocks in file order once,
   --  reporting the request subscript and absolute decoded offset for each slice.
   --  @param Index reusable XZ seek index
   --  @param Requests decoded intervals in absolute byte coordinates
   --  @param Consumer synchronous receiver for decoded bytes
   --  @param Offset zero-based position in the decoded data
   --  @param Data decoded slice valid during the callback
   --  @param Continue clear in the callback to stop delivery
   --  @param Status Ok on success or the failure code
   --  @param Max_Block_Bytes maximum decoded size of one block
   --  @param Diagnostic optional failure location
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @param Workers worker count for independent blocks
   --  @param Shared allow concurrent readers
   --  @param Observe ordered callback with timings, counts and detection positions
   procedure XZ_Read_Into
     (Index : in out XZ_Seek_Index; Offset : Interfaces.Unsigned_64; Output : in out Byte_Array;
      Written : out Natural; Status : out Status_Code; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Workers : Compression_Workers := 1);
   --  Fill the supplied range. Written is zero on failure. Discard partial output.
   --  @param Index reusable XZ seek index
   --  @param Offset zero-based position in the decoded data
   --  @param Output caller-owned result buffer
   --  @param Written number of bytes written to the supplied buffer
   --  @param Status Ok on success or the failure code
   --  @param Max_Block_Bytes maximum decoded size of one block
   --  @param Workers worker count for independent blocks
   procedure XZ_Prefetch
     (Index : in out XZ_Seek_Index; First_Block, Count : Positive; Status : out Status_Code;
      Workers : Compression_Workers := 1; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024);
   --  Read consecutive blocks into the configured cache. No decoded bytes are delivered.
   --  @param Index reusable XZ seek index
   --  @param First_Block one-based starting block number
   --  @param Count number of consecutive blocks to read
   --  @param Status Ok on success or the failure code
   --  @param Workers worker count for independent blocks
   --  @param Max_Block_Bytes maximum decoded size of one block
   XZ_Auto_Read_Ahead : constant Natural := Natural'Last;
   --  Pass as Read_Ahead to grow the prefetch window on contiguous reads and reset on seeks.
   procedure XZ_Read_Shared
     (Index : in out XZ_Seek_Index; Offset : Interfaces.Unsigned_64; Output : in out Byte_Array;
      Written : out Natural; Status : out Status_Code; Workers : Compression_Workers := 1;
      Max_Block_Bytes : Natural := 64 * 1_024 * 1_024; Read_Ahead : Natural := 0);
   --  Multiple callers may use this procedure and background prefetch on one open
   --  index. Finish all requests before closing, inspecting or reconfiguring it.
   --  @param Index reusable XZ seek index
   --  @param Offset zero-based position in the decoded data
   --  @param Output caller-owned result buffer
   --  @param Written number of bytes written to the supplied buffer
   --  @param Status Ok on success or the failure code
   --  @param Workers worker count for independent blocks
   --  @param Max_Block_Bytes maximum decoded size of one block
   --  @param Read_Ahead additional blocks to cache
   type XZ_Cancel_Check is access function return Boolean;
   task type XZ_Prefetch_Request (Index : not null access XZ_Seek_Index) is
      entry Start (First_Block, Count : Positive; Workers : Compression_Workers := 1;
                   Max_Block_Bytes : Natural := 64 * 1_024 * 1_024; Cancel : XZ_Cancel_Check := null);
      entry Wait (Status : out Status_Code);
   end XZ_Prefetch_Request;
   --  Start returns before decoding. Wait joins one request. Reuse after Wait.
   procedure XZ_Verify_Block
     (Index : in out XZ_Seek_Index; Number : Positive; Status : out Status_Code;
      Diagnostic : access XZ_Diagnostic := null; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024);
   --  Always reread and verify the specified block, including an empty one.
   --  @param Index reusable XZ seek index
   --  @param Number one-based block number
   --  @param Status Ok on success or the failure code
   --  @param Diagnostic optional failure location
   --  @param Max_Block_Bytes maximum decoded size of one block
   type Stream_Format is (LZ4_Frame, Brotli_Stream, BZip2_Stream, XZ_Stream);
   --  Explicit compression format. BZip2 and XZ may contain consecutive streams.

   type LZ4_Options is record
      Linked_Blocks    : Boolean := False;
      Block_Checksum   : Boolean := True;
      Content_Checksum : Boolean := False;
      Content_Size     : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
   end record;
   --  Content_Size = Unsigned_64'Last omits the field. Otherwise the supplied
   --  size must equal the bytes read. Linked blocks run serially.

   procedure Deflate_Raw_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Status : out Status_Code; Workers : Compression_Workers := 1; Mode : Compression_Mode := Auto;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null);
   --  Encode one raw Deflate stream. Each worker receives the preceding
   --  32 KiB as match history. Non-final blocks end at a sync flush.
   --  A zero count means EOF. Only the calling task invokes callbacks.
   --  @param Read fills the supplied slice and sets Count
   --  @param Count number of bytes read, zero at end of input
   --  @param Write receives consecutive compressed slices in order
   --  @param Status Ok on success or the failure code
   --  @param Workers maximum concurrent jobs, one for serial processing
   --  @param Mode Deflate block selection policy
   --  @param Max_Memory_Bytes reserve 8 MiB per configured worker before reading
   --  @param Cancel optional predicate polled on the caller task before reads and writes

   subtype Brotli_Window_Log is Positive range 10 .. 24;

   type Codec_Limits is record
      Max_Input_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Block_Bytes : Natural := Natural'Last;
      Max_Index_Bytes : Natural := Natural'Last;
   end record;
   type Codec_Usage is record
      Input_Bytes, Output_Bytes, Reserved_Bytes, Peak_Reserved_Bytes : Interfaces.Unsigned_64 := 0;
   end record;
   procedure Process_Stream
     (Format : Stream_Format; Encoding : Boolean;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Limits : Codec_Limits; Usage : out Codec_Usage; Status : out Status_Code;
      Workers : Compression_Workers := 1; Options : LZ4_Options := (others => <>);
      Brotli_Window : Brotli_Window_Log := 16; Cancel : access function return Boolean := null;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0;
      XZ_Settings : XZ_Options := (others => <>); XZ_Block_Bytes : XZ_Block_Size := 65_536;
      Tuning : XZ_Tuning := (others => <>); Filters : XZ_Filter_Array := []; Check : XZ_Check := XZ_CRC32;
      Store_Sizes : Boolean := False;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Profile : XZ_Profile := (others => <>));
   --  Run the callback codecs with cumulative 64-bit input and output limits.
   --  Reserve codec workspace and queued jobs before reading. Report the
   --  peak reservation separately from bytes transferred. The reservation
   --  excludes caller buffers and runtime overhead. Block and index caps
   --  apply to XZ decoding. Cancel returns Cancelled. Clearing Continue
   --  returns Ok and stops without validating unread input.
   --  @param Store_Sizes include packed and plain sizes in XZ block headers
   --  @param Progress optional caller-side progress function, False cancels
   --  @param Tuning XZ literal contexts, search strategy and automatic filter selection
   --  @param Filters up to three explicit XZ prefilters per independent block
   --  @param Check XZ integrity check used throughout the stream
   --  @param XZ_Settings XZ encoder level and dictionary
   --  @param XZ_Block_Bytes independent XZ encoder block size
   --  @param Preset optional LZ4 dictionary, using its last 65,535 bytes
   --  @param Dictionary_ID application identifier stored or checked in the LZ4 frame
   --  @param Format explicit framing and codec selection
   --  @param Encoding true to compress, false to decompress
   --  @param Read fills the supplied slice and sets Count
   --  @param Count number of bytes read, zero at end of input
   --  @param Consumer receives consecutive output slices synchronously
   --  @param Continue clear to stop without checking the unread suffix
   --  @param Limits operation quotas, including scratch and worker reservations
   --  @param Usage transfer counts and workspace reservation in bytes
   --  @param Status Ok on success or the failure code
   --  @param Workers maximum concurrent jobs, one for serial processing
   --  @param Options LZ4 framing, checksums and block dependency settings
   --  @param Brotli_Window base-two logarithm of the advertised Brotli window
   --  @param Cancel optional cancellation predicate
   --  @param Profile XZ effort goal and adaptive settings

   procedure Compress_Stream
     (Format : Stream_Format;
      Read   : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write  : not null access procedure (Bytes : Byte_Array);
      Status : out Status_Code; Workers : Compression_Workers := 1;
      Options : LZ4_Options := (others => <>); Brotli_Window : Brotli_Window_Log := 16;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0;
      XZ_Settings : XZ_Options := (others => <>); XZ_Block_Bytes : XZ_Block_Size := 65_536;
      Tuning : XZ_Tuning := (others => <>); Filters : XZ_Filter_Array := []; Check : XZ_Check := XZ_CRC32;
      Store_Sizes : Boolean := False;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Profile : XZ_Profile := (others => <>));
   --  Read up to 64 KiB at a time. Return Count = 0 at EOF. Write consumes
   --  each chunk synchronously. Workers parallelize independent LZ4 blocks
   --  and XZ or BZip2 blocks. XZ writes one stream, spilling long indexes
   --  to temporary storage. Brotli keeps one continuous bit stream.
   --  Callbacks run on the calling task. Storage_Error maps to Insufficient_Memory.
   --  @param Store_Sizes include packed and plain sizes in XZ block headers
   --  @param Progress optional caller-side progress function, False cancels
   --  @param Tuning XZ literal contexts, search strategy and automatic filter selection
   --  @param Filters up to three explicit XZ prefilters per independent block
   --  @param Check XZ integrity check used throughout the stream
   --  @param XZ_Settings XZ encoder level and dictionary
   --  @param XZ_Block_Bytes independent XZ encoder block size
   --  @param Preset optional LZ4 dictionary, using its last 65,535 bytes
   --  @param Dictionary_ID application identifier stored or checked in the LZ4 frame
   --  @param Format explicit framing and codec selection
   --  @param Read fills the supplied slice and sets Count
   --  @param Count number of bytes read, zero at end of input
   --  @param Write receives consecutive compressed slices in order
   --  @param Status Ok on success or the failure code
   --  @param Workers maximum concurrent jobs, one for serial processing
   --  @param Options LZ4 framing, checksums and block dependency settings
   --  @param Brotli_Window base-two logarithm of the advertised Brotli window
   --  @param Profile XZ effort goal and adaptive settings

   procedure Compress_File
     (Format : Stream_Format; Input_Path, Output_Path : String;
      Max_Input_Bytes : Interfaces.Unsigned_64; Status : out Status_Code; Workers : Compression_Workers := 1;
      Options : LZ4_Options := (others => <>); Brotli_Window : Brotli_Window_Log := 16;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0;
      XZ_Settings : XZ_Options := (others => <>); XZ_Block_Bytes : XZ_Block_Size := 65_536;
      Tuning : XZ_Tuning := (others => <>); Filters : XZ_Filter_Array := []; Check : XZ_Check := XZ_CRC32;
      Store_Sizes : Boolean := False;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Profile : XZ_Profile := (others => <>));
   --  Compress with bounded reads and publish the file only on success.
   --  @param Store_Sizes include packed and plain sizes in XZ block headers
   --  @param Progress optional caller-side progress function, False cancels
   --  @param Tuning XZ literal contexts, search strategy and automatic filter selection
   --  @param Filters up to three explicit XZ prefilters per independent block
   --  @param Check XZ integrity check used throughout the stream
   --  @param XZ_Settings XZ encoder level and dictionary
   --  @param XZ_Block_Bytes independent XZ encoder block size
   --  @param Preset optional LZ4 dictionary, using its last 65,535 bytes
   --  @param Dictionary_ID application identifier stored or checked in the LZ4 frame
   --  @param Format explicit framing and codec selection
   --  @param Input_Path file to read
   --  @param Output_Path destination file replaced on successful completion
   --  @param Max_Input_Bytes cumulative input byte limit
   --  @param Status Ok on success or the failure code
   --  @param Workers maximum concurrent jobs, one for serial processing
   --  @param Options LZ4 framing, checksums and block dependency settings
   --  @param Brotli_Window base-two logarithm of the advertised Brotli window
   --  @param Profile XZ effort goal and adaptive settings

   function LZ4_Compress
     (Input : Byte_Array; Status : out Status_Code; Options : LZ4_Options := (others => <>);
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0) return Byte_Array;
   --  Encode a frame with 64 KiB blocks. Independent blocks and block checksums are the defaults.
   --  @param Preset optional LZ4 dictionary, using its last 65,535 bytes
   --  @param Dictionary_ID application identifier stored or checked in the LZ4 frame
   --  @param Input source bytes
   --  @param Status Ok on success or the failure code
   --  @param Options LZ4 framing, checksums and block dependency settings
   --  @return encoded bytes on success or an empty array on failure

   function Brotli_Compress
     (Input : Byte_Array; Status : out Status_Code; Brotli_Window : Brotli_Window_Log := 16) return Byte_Array;
   --  Encode with a window log of 10 through 24, default 16. Use literal
   --  contexts, backward copies, dictionary words and uncompressed fallback.
   --  @param Input source bytes
   --  @param Status Ok on success or the failure code
   --  @param Brotli_Window base-two logarithm of the advertised Brotli window
   --  @return encoded bytes on success or an empty array on failure

   function LZ4
     (Input            : Byte_Array;
      Status           : out Status_Code;
      Max_Output_Bytes : Natural := Natural'Last;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0) return Byte_Array;
   --  Decode one complete LZ4 frame in process. Independent and dependent
   --  blocks, optional content size, block checksums, and content checksums
   --  are supported. Each decoded block must fit the declared block limit.
   --  Empty raw blocks are allowed. Dictionary IDs require a matching preset.
   --  @param Preset optional LZ4 dictionary, using its last 65,535 bytes
   --  @param Dictionary_ID application identifier stored or checked in the LZ4 frame
   --  @param Input complete LZ4 frame
   --  @param Status set to Ok on success or a deterministic failure code
   --  @param Max_Output_Bytes maximum decoded bytes retained
   --  @return decoded bytes when Status is Ok; otherwise empty array

   procedure LZ4_Decompress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0);
   --  Deliver a block at a time, retaining linked history and verifying the
   --  content checksum at end of frame. Clear Continue for early termination.
   --  A read count larger than the requested slice returns Input_File_Error.
   --  @param Preset optional LZ4 dictionary, using its last 65,535 bytes
   --  @param Dictionary_ID application identifier stored or checked in the LZ4 frame
   --  @param Read fills the supplied slice and sets Count
   --  @param Count number of bytes read, zero at end of input
   --  @param Consumer receives consecutive output slices synchronously
   --  @param Continue clear to stop without checking the unread suffix
   --  @param Max_Output_Bytes cumulative decoded byte limit
   --  @param Decoded_Size number of bytes delivered
   --  @param Status Ok on success or the failure code

   procedure Brotli_Decompress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code);
   --  Decode one stream with a bounded history ring. Set Continue to False
   --  to stop early. Decoded_Size counts delivered bytes including the last callback.
   --  A read count larger than the requested slice returns Input_File_Error.
   --  @param Read fills the supplied slice and sets Count
   --  @param Count number of bytes read, zero at end of input
   --  @param Consumer receives consecutive output slices synchronously
   --  @param Continue clear to stop without checking the unread suffix
   --  @param Max_Output_Bytes cumulative decoded byte limit
   --  @param Decoded_Size number of bytes delivered
   --  @param Status Ok on success or the failure code

   procedure BZip2_Decompress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code);
   --  Deliver CRC-verified blocks. Later stream checksum errors are reported
   --  after the preceding blocks have been consumed.
   --  A read count larger than the requested slice returns Input_File_Error.
   --  @param Read fills the supplied slice and sets Count
   --  @param Count number of bytes read, zero at end of input
   --  @param Consumer receives consecutive output slices synchronously
   --  @param Continue clear to stop without checking the unread suffix
   --  @param Max_Output_Bytes cumulative decoded byte limit
   --  @param Decoded_Size number of bytes delivered
   --  @param Status Ok on success or the failure code

   function Brotli
     (Input            : Byte_Array;
      Status           : out Status_Code;
      Max_Output_Bytes : Natural := Natural'Last) return Byte_Array;
   --  Decode one complete Brotli stream (RFC 7932) in process: compressed,
   --  uncompressed and metadata meta-blocks, block switching, context
   --  modelling and the static dictionary with its transforms. Large-window
   --  streams and trailing bytes are rejected with Invalid_Block_Type.
   --  @param Input complete Brotli stream
   --  @param Status set to Ok on success or a deterministic failure code
   --  @param Max_Output_Bytes maximum decoded bytes retained; a longer stream
   --  fails with Insufficient_Memory
   --  @return decoded bytes when Status is Ok; otherwise empty array

   function LZMA_Alone_Compress (Input : Byte_Array; Status : out Status_Code) return Byte_Array;
   --  Encode one legacy .lzma stream with a known size, a 64 KiB dictionary
   --  and no end marker. The header records the original byte count.
   --  @param Input uncompressed bytes
   --  @param Status Ok on success or Insufficient_Memory on allocation failure
   --  @return complete stream on success, otherwise an empty array

   procedure LZMA_Alone_Compress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Status : out Status_Code);
   --  Encode an unknown-size .lzma stream with a 64 KiB dictionary and an end marker.
   --  Discard partial output on failure. Callback exceptions other than Storage_Error propagate.
   --  @param Read fills the supplied slice, returning zero bytes at EOF
   --  @param Count number of bytes supplied by Read, zero at EOF
   --  @param Write receives nonempty header and range-coded slices synchronously
   --  @param Status Ok, Input_File_Error for an excessive count, or Insufficient_Memory

   procedure LZMA_Alone_Decompress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Window_Bytes : Natural := Natural'Last);
   --  Decode a known-size or end-marker LZMA-alone stream using a history ring.
   --  The effective dictionary must fit Max_Window_Bytes.
   --  @param Read fills the supplied slice and sets Count
   --  @param Count number of bytes read, zero at end of input
   --  @param Consumer receives consecutive output slices synchronously
   --  @param Continue clear to stop without checking the unread suffix
   --  @param Max_Output_Bytes cumulative decoded byte limit
   --  @param Decoded_Size number of bytes delivered
   --  @param Status Ok on success or the failure code
   --  @param Max_Window_Bytes maximum dictionary size in bytes

   function LZMA_Alone
     (Input            : Byte_Array;
      Status           : out Status_Code;
      Max_Output_Bytes : Natural := Natural'Last) return Byte_Array;
   --  Decode one complete legacy LZMA-alone stream. Known-size and end-marker
   --  streams are accepted, and decoded growth is bounded by Max_Output_Bytes.
   --  @param Input complete legacy LZMA-alone stream
   --  @param Status set to Ok on success or a deterministic failure code
   --  @param Max_Output_Bytes maximum decoded bytes retained
   --  @return decoded bytes when Status is Ok; otherwise empty array

   procedure BZip2_File_To_Consumer
     (Input_Path      : String;
      Max_Input_Bytes : Natural;
      Max_Output_Bytes : Natural;
      Consumer        : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size    : out Interfaces.Unsigned_64;
      Status          : out Status_Code);
   --  Limit both input and decoded output before delivering data.
   --  @param Input_Path file to read
   --  @param Max_Input_Bytes cumulative input byte limit
   --  @param Max_Output_Bytes cumulative decoded byte limit
   --  @param Consumer receives consecutive output slices synchronously
   --  @param Continue clear to stop without checking the unread suffix
   --  @param Decoded_Size number of bytes delivered
   --  @param Status Ok on success or the failure code

   procedure BZip2_File_To_Consumer
     (Input_Path      : String;
      Max_Input_Bytes : Natural;
      Consumer        : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size    : out Interfaces.Unsigned_64;
      Status          : out Status_Code);
   --  Decode a complete bzip2 file and deliver decoded bytes to Consumer.
   --  Max_Input_Bytes bounds the compressed file image accepted by this helper.
   --  Each verified block is delivered before reading the rest of the stream.
   --  A later combined CRC failure can follow callbacks. Clear Continue to stop.
   --  @param Input_Path compressed bzip2 input path
   --  @param Max_Input_Bytes maximum compressed bytes to read
   --  @param Consumer callback that receives decoded bytes
   --  @param Continue callback flag; set False to stop delivery
   --  @param Decoded_Size number of decoded bytes delivered
   --  @param Status set to Ok on success or a deterministic failure code

   subtype Zstd_Level is Integer range -131_072 .. 22;
   --  Negative levels select accelerated search, zero selects the default
   --  and positive levels progressively increase match search effort.
   --  With fast search at -128 and below, literal-heavy blocks with many distinct bytes
   --  can skip Huffman coding. Optimal search at 19 through 22 uses
   --  a second pass to refine estimated sequence prices.

   type Zstd_Strategy is
     (Zstd_Auto, Zstd_Fast, Zstd_Double_Fast, Zstd_Greedy, Zstd_Lazy, Zstd_Binary_Tree, Zstd_Optimal);
   --  Match finder and parsing policy for the native encoder.
   --  Auto uses fast search through level 2, double-fast at 3 and 4,
   --  greedy at 5, lazy at 6 through 12, trees at 13 through 15 and
   --  optimal parsing above 15. Level zero selects level 3.
   --  Double-fast indexes both short prefixes and eight-byte words.

   type Zstd_Cancel_Check is access function return Boolean;
   --  A thread-safe polling function. Return True to request cancellation.

   type Zstd_Dictionary_Set is private;
   --  Immutable snapshots of parsed dictionaries. The newest is the encoding default.

   procedure Zstd_Add_Dictionary
     (Dictionaries : in out Zstd_Dictionary_Set; Dictionary : Byte_Array; Status : out Status_Code;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last);
   --  Prepare a dictionary once. Decoding selects the newest matching frame ID.
   --  @param Dictionaries reusable set, initially empty
   --  @param Dictionary formatted dictionary or raw history with ID zero
   --  @param Status Ok on success, leaves the set unchanged on failure
   --  @param Max_Memory_Bytes estimated storage budget for the resulting set

   type Zstd_Sample_Sizes is array (Positive range <>) of Positive;
   --  Lengths of complete samples in a concatenated training buffer.

   type Zstd_Options is record
      Dictionaries : Zstd_Dictionary_Set;
      Cancel : Zstd_Cancel_Check := null;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Independent_Blocks : Boolean := False;
      Verify_Index : Boolean := False;
      Stream_Workers : Positive range 1 .. 16 := 1;
      Emit_Content_Size : Boolean := True;
      Strategy : Zstd_Strategy := Zstd_Auto;
      Window_Log : Positive range 17 .. 26 := 17;
      Checksum : Boolean := True;
      Magicless : Boolean := False;
      Single_Frame : Boolean := False;
      Use_SIMD : Boolean := True;
      Max_Frames : Natural := Natural'Last;
      Max_Blocks : Natural := Natural'Last;
      Max_CPU_Time : Duration := 0.0;
   end record;
   --  Independent_Blocks disables overlap for parallel Single_Frame encoding.
   --  Verify_Index checks every frame when opening an index or scanning a table.
   --  Stream_Workers applies to callback, range and file decoding. Parallel
   --  callback and file decoding can read ahead up to 32 MiB and batch
   --  up to 128 MiB of decoded frames, subject to the budget. Max_Memory_Bytes
   --  limits estimated codec storage. Cancel is polled between work units.
   --  Emit_Content_Size advertises known lengths for arrays and files.
   --  Window_Log sets encoding history to 2**Window_Log bytes. Checksum
   --  controls the frame trailer. Magicless explicitly omits or expects no
   --  magic. Single_Frame selects one frame for parallel compression.
   --  Decode budgets include skippable frames and all blocks. A positive
   --  Max_CPU_Time limits decoder CPU seconds, checked at fields and within sequence loops.
   --  Budget exhaustion reports Cancelled. Use_SIMD enables vector matching.

   type Zstd_Frame_Info is record
      Frame_Size, Header_Size, Block_Count : Natural := 0;
      Content_Size, Window_Size : Interfaces.Unsigned_64 := 0;
      Dictionary_ID : Interfaces.Unsigned_32 := 0;
      Size_Known, Has_Checksum, Skippable : Boolean := False;
   end record;
   --  Frame_Size covers the encoded frame including any checksum.

   procedure Zstd_Inspect
     (Input : Byte_Array;
      Info : out Zstd_Frame_Info;
      Status : out Status_Code;
      Magicless : Boolean := False;
      Header_Only : Boolean := False);
   --  Scan the first complete frame without decoding or verifying its content.
   --  @param Input encoded bytes starting at a frame boundary
   --  @param Info frame sizes, flags, dictionary ID and block count
   --  @param Status Ok on success or a deterministic error code
   --  @param Magicless omit the standard magic prefix when parsing
   --  @param Header_Only stop after the header, leaving block count and frame size zero

   subtype Zstd_Workers is Positive range 1 .. 16;
   --  Upper bound on concurrent encoders or independent frame decoders.

   function Zstd_Compress_Bound
     (Input_Size : Interfaces.Unsigned_64;
      Workers : Zstd_Workers := 1;
      Frame_Size : Positive := 1_048_576;
      Seekable : Boolean := False;
      Single_Frame : Boolean := False) return Interfaces.Unsigned_64;
   --  Upper bound for ordinary compression without explicit flushes.
   --  @param Input_Size plain bytes
   --  @param Workers worker count used for compression
   --  @param Frame_Size plain bytes per independent frame
   --  @param Seekable include the final seek table
   --  @param Single_Frame use one frame for parallel blocks
   --  @return conservative encoded size, saturated at Unsigned_64'Last

   function Zstd_Compress
     (Input : Byte_Array;
      Status : out Status_Code;
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Workers : Zstd_Workers := 1;
      Frame_Size : Positive := 1_048_576;
      Seekable : Boolean := False;
      Options : Zstd_Options := (others => <>)) return Byte_Array;
   --  Compress into a single checksummed frame by default. Multiple workers
   --  or Seekable normally select independent frames in deterministic order.
   --  Single_Frame with multiple workers compresses overlapping blocks in
   --  one frame. Seekable rejects Single_Frame and Magicless.
   --  @param Input input bytes
   --  @param Status Ok on success or a deterministic error code
   --  @param Level native search level, negative for fast mode
   --  @param Dictionary optional raw history or formatted Zstandard dictionary
   --  @param Workers maximum parallel frame encoders
   --  @param Frame_Size plain bytes per independent frame in parallel or seekable mode
   --  @param Seekable append a checksummed seek table
   --  @param Options Zstandard format, tuning and processing limits
   --  @return compressed bytes on success, empty on failure

   function Zstd_Decompress
     (Input : Byte_Array;
      Status : out Status_Code;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Workers : Zstd_Workers := 1;
      Options : Zstd_Options := (others => <>)) return Byte_Array;
   --  Decode complete concatenated frames. Exceeding the total output budget
   --  reports Insufficient_Memory without returning partial output.
   --  A positive CPU budget selects serial decoding regardless of Workers.
   --  @param Input input bytes
   --  @param Status Ok on success or a deterministic error code
   --  @param Max_Output_Bytes total decoded byte budget across all frames
   --  @param Max_Window_Bytes maximum retained match history
   --  @param Dictionary optional raw history or formatted Zstandard dictionary
   --  @param Workers maximum concurrent independent frame or block decoders
   --  @param Options Zstandard format, tuning and processing limits
   --  @return decoded bytes on success, empty on failure

   function Zstd_Read_Range
     (Input : Byte_Array;
      Offset : Interfaces.Unsigned_64;
      Length : Natural;
      Status : out Status_Code;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>)) return Byte_Array;
   --  Read an exact range from a seekable Zstandard image. Only overlapping
   --  frames are decoded. Invalid ranges report Invalid_Header.
   --  @param Input input bytes
   --  @param Offset zero-based decoded byte position
   --  @param Length exact number of bytes requested
   --  @param Status Ok on success or a deterministic error code
   --  @param Max_Window_Bytes maximum retained match history
   --  @param Dictionary optional raw history or formatted Zstandard dictionary
   --  @param Options cumulative limits and dictionary selection for the selected frames
   --  @return decoded bytes on success, empty on failure

   function Zstd_Read_File_Range
     (Input_Path : String;
      Offset : Interfaces.Unsigned_64;
      Length : Natural;
      Status : out Status_Code;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>)) return Byte_Array;
   --  Read an exact decoded range from a seekable file. Reads the seek table
   --  and selected frames only. Returns no bytes if validation fails.
   --  @param Input_Path seekable Zstandard file
   --  @param Offset zero-based position in the decoded file
   --  @param Length requested number of bytes
   --  @param Status Ok on success or a deterministic error code
   --  @param Max_Window_Bytes maximum retained history
   --  @param Dictionary optional raw history or formatted dictionary
   --  @param Options cumulative limits and dictionary selection for the selected frames
   --  @return decoded range on success, empty on failure

   type Zstd_Seek_Index is limited private;
   --  Reusable Zstandard state. Use one object per concurrent operation.

   procedure Zstd_Open_Index
     (Index : in out Zstd_Seek_Index; Input_Path : String; Status : out Status_Code;
      Options : Zstd_Options := (others => <>));
   --  Open a seekable file and cache validated frame boundaries for binary search.
   --  Verify_Index includes both the cached entries and decoder scratch in
   --  the memory check. Opening without verification reserves no decoder.
   --  @param Index reusable handle, closed on failure
   --  @param Input_Path seekable Zstandard file
   --  @param Status Ok on success or a deterministic error code
   --  @param Options index verification, memory, cancellation and frame limits

   function Zstd_Read_Indexed
     (Index : in out Zstd_Seek_Index;
      Offset : Interfaces.Unsigned_64;
      Length : Natural;
      Status : out Status_Code;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>)) return Byte_Array;
   --  Read a decoded range using the open file and cached index.
   --  Keep the file unchanged while open. A closed index reports Input_File_Error.
   --  @param Index open index, used by one caller at a time
   --  @param Offset zero-based decoded position
   --  @param Length number of bytes to return
   --  @param Status Ok on success or a deterministic error code
   --  @param Max_Window_Bytes maximum retained frame history
   --  @param Dictionary optional raw history or formatted dictionary
   --  @param Options cumulative limits and dictionary selection for the selected frames
   --  @return exact range on success or empty on failure

   procedure Zstd_Close_Index (Index : in out Zstd_Seek_Index);
   --  Release an index and its file. Also runs at scope exit.
   --  @param Index handle to release

   type Zstd_Workspace is limited private;
   --  Reusable Zstandard state. Use one object per concurrent operation.

   procedure Zstd_Prepare
     (Workspace : in out Zstd_Workspace; Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last);
   --  Allocate scratch storage and reserve the decoder history once.
   --  @param Workspace reusable storage for both directions
   --  @param Max_Window_Bytes decoder history capacity and encoder reserve, minimum encoder window 128 KiB
   --  @param Max_Memory_Bytes reservation budget, raises Storage_Error if too small

   procedure Zstd_Compress_Stream
     (Workspace : in out Zstd_Workspace;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Level : Zstd_Level := 3;
      Options : Zstd_Options := (others => <>));
   --  Encode incrementally with reserved storage. Raises Zlib_Error on codec failure.
   --  @param Workspace prepared workspace
   --  @param Read source callback
   --  @param Bytes successive buffers
   --  @param Count bytes supplied, zero at EOF
   --  @param Write receive encoded chunks
   --  @param Level native search level
   --  @param Options tuning, prepared dictionaries and cancellation

   procedure Zstd_Decompress_Stream
     (Workspace : in out Zstd_Workspace;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Options : Zstd_Options := (others => <>));
   --  Decode incrementally with reserved storage. Raises Zlib_Error on codec failure
   --  or if the per-call memory budget cannot admit the prepared decoder.
   --  @param Workspace prepared workspace
   --  @param Read source callback
   --  @param Bytes successive buffers
   --  @param Count bytes supplied, zero at EOF
   --  @param Consumer receive decoded chunks
   --  @param Continue clear to stop early
   --  @param Max_Output_Bytes decoded byte budget
   --  @param Options decode limits and prepared dictionaries

   procedure Zstd_Compress_Into
     (Workspace : in out Zstd_Workspace;
      Input : Byte_Array;
      Output : out Byte_Array;
      Produced : out Natural;
      Status : out Status_Code;
      Checksum : Boolean := True;
      Magicless : Boolean := False;
      Level : Zstd_Level := 3;
      Options : Zstd_Options := (others => <>));
   --  Encode using the reserved match finder and entropy buffers.
   --  @param Workspace prepared workspace
   --  @param Input plain bytes
   --  @param Output caller-owned destination
   --  @param Produced bytes written, zero on failure
   --  @param Status Insufficient_Memory if the destination is too short
   --  @param Checksum include the frame checksum
   --  @param Magicless omit the frame magic
   --  @param Level native search level
   --  @param Options compression settings, combined with explicit format switches

   procedure Zstd_Decompress_Into
     (Workspace : in out Zstd_Workspace;
      Input : Byte_Array;
      Output : out Byte_Array;
      Produced : out Natural;
      Status : out Status_Code;
      Options : Zstd_Options := (others => <>));
   --  Decode frames into caller storage with no heap growth. The per-call
   --  memory budget is checked against the configured decoder history capacity.
   --  @param Workspace prepared workspace
   --  @param Input encoded bytes
   --  @param Output destination and total decoded byte limit
   --  @param Produced bytes written, zero on failure
   --  @param Status Ok on success or a deterministic error code
   --  @param Options magic handling and decode budgets

   procedure Zstd_Compress_Arena
     (Input : Byte_Array; Output : out Byte_Array; Arena : in out Byte_Array;
      Produced : out Natural; Status : out Status_Code);
   --  Encode one checksummed frame with a fixed 128 KiB window and predefined
   --  entropy tables. No dynamic storage is required.
   --  @param Input source bytes
   --  @param Output destination, distinct from Input and Arena
   --  @param Arena at least 16 scratch bytes for hash slots and sequences
   --  @param Produced bytes encoded, zero on failure
   --  @param Status Ok on success or Insufficient_Memory for short buffers

   procedure Zstd_Decompress_Arena
     (Input : Byte_Array; Output : out Byte_Array; Arena : aliased in out Byte_Array;
      Produced : out Natural; Status : out Status_Code; Options : Zstd_Options := (others => <>));
   --  Decode synchronously using caller-owned history and fixed stack scratch.
   --  @param Input encoded frames
   --  @param Output destination, distinct from Input and Arena
   --  @param Arena nonempty history buffer, never retained after return
   --  @param Produced bytes decoded, zero on failure
   --  @param Status Ok on success or a deterministic error code
   --  @param Options decode limits and prepared dictionaries
   --  Max_Memory_Bytes limits arena bytes plus fixed decoder and block storage.

   procedure Zstd_Release (Workspace : in out Zstd_Workspace);
   --  Release scratch storage. Also runs at scope exit.
   --  @param Workspace storage to release

   type Zstd_Training_Report is record
      Baseline_Bytes, Encoded_Bytes, Segment_Bytes : Natural := 0;
      Strategy : Zstd_Strategy := Zstd_Auto;
   end record;
   --  Sizes on held-out data before and after tuning at level 3.

   function Zstd_Optimize_Dictionary
     (Samples, Validation : Byte_Array; Content_Size : Positive; Report : out Zstd_Training_Report;
      Status : out Status_Code; Sample_Sizes : Zstd_Sample_Sizes := []) return Byte_Array;
   --  Minimize validation frame size over segment sizes and search strategies.
   --  @param Samples representative training data
   --  @param Validation nonempty independent data used only for scoring
   --  @param Content_Size maximum dictionary content in bytes
   --  @param Report baseline and best frame sizes and recommended settings
   --  @param Status Ok on success or a deterministic error code
   --  @param Sample_Sizes optional training sample lengths
   --  @return best formatted dictionary, empty on failure

   function Zstd_Train_Dictionary
     (Samples : Byte_Array;
      Content_Size : Positive;
      Status : out Status_Code;
      Sample_Sizes : Zstd_Sample_Sizes := [];
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last) return Byte_Array;
   --  Build a reusable dictionary from at least 16 sample bytes. Training
   --  selects repeated sample regions and derives literal frequencies.
   --  @param Samples representative training data
   --  @param Content_Size maximum dictionary content size in bytes
   --  @param Sample_Sizes optional positive sample lengths summing to the input length
   --  @param Max_Memory_Bytes estimated budget for training scratch and result copies
   --  @param Status Ok on success or a deterministic error code
   --  @return formatted dictionary, empty on failure

   procedure Zstd_Compress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>));
   --  Compress successive reads into one frame with an optional checksum. Short reads are
   --  allowed. Excessive counts raise Status_Error. Codec errors raise Zlib_Error.
   --  @param Read fill the prefix of Bytes, starting at its first index
   --  @param Bytes callback buffer
   --  @param Count bytes supplied, zero at EOF
   --  @param Write receive successive pieces of the compressed frame
   --  @param Level native search level, negative for fast mode
   --  @param Dictionary optional raw history or formatted Zstandard dictionary
   --  @param Options Zstandard format, tuning and processing limits

   procedure Zstd_Decompress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>));
   --  Decode concatenated frames one block at a time. Data errors and output
   --  limit failures raise Zlib_Error and can follow earlier output. Callback
   --  exceptions propagate. Excessive read counts raise Status_Error.
   --  @param Read fill the prefix of Bytes, starting at its first index
   --  @param Bytes callback buffer
   --  @param Count bytes supplied, zero at EOF
   --  @param Consumer receive nonempty output blocks of at most 128 KiB
   --  @param Continue set False to stop without checking the remaining input
   --  @param Max_Window_Bytes maximum retained match history
   --  @param Max_Output_Bytes total decoded byte budget across all frames
   --  @param Dictionary optional raw history or formatted Zstandard dictionary
   --  @param Options Zstandard format, tuning and processing limits

   procedure Zstd_File_64
     (Input_Path : String;
      Output_Path : String;
      Max_Input_Bytes : Interfaces.Unsigned_64;
      Status : out Status_Code;
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Workers : Zstd_Workers := 1;
      Frame_Size : Positive := 1_048_576;
      Seekable : Boolean := False;
      Options : Zstd_Options := (others => <>));
   --  Compress a file with a 64-bit input limit and staged publication.
   --  @param Input_Path input file path
   --  @param Output_Path output file path
   --  @param Max_Input_Bytes maximum allowed file size
   --  @param Status Ok on success or a deterministic error code
   --  @param Level native search level, negative for fast mode
   --  @param Dictionary optional raw history or formatted Zstandard dictionary
   --  @param Workers maximum number of parallel frame encoders
   --  @param Frame_Size plain bytes per frame in parallel or seekable mode
   --  @param Seekable append a checksummed seek table
   --  @param Options Zstandard format, tuning and processing limits

   procedure Zstd_File_To_Consumer_64
     (Input_Path : String;
      Max_Input_Bytes : Interfaces.Unsigned_64;
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Decoded_Size : out Interfaces.Unsigned_64;
      Status : out Status_Code;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>));
   --  Decode a file with 64-bit input and output limits. A requested stop
   --  returns Ok. Exceeding the output budget reports Insufficient_Memory.
   --  @param Input_Path input file path
   --  @param Max_Input_Bytes maximum allowed file size
   --  @param Consumer receive nonempty output blocks of at most 128 KiB
   --  @param Bytes callback buffer
   --  @param Continue set False to stop without checking the remaining input
   --  @param Decoded_Size bytes delivered, including any prefix before a data error
   --  @param Status Ok on success or a deterministic error code
   --  @param Max_Output_Bytes total decoded byte budget across all frames
   --  @param Max_Window_Bytes maximum retained match history
   --  @param Dictionary optional raw history or formatted Zstandard dictionary
   --  @param Options Zstandard format, tuning and processing limits

   procedure Zstd_File_To_Consumer
     (Input_Path      : String;
      Max_Input_Bytes : Natural;
      Consumer        : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size    : out Interfaces.Unsigned_64;
      Status          : out Status_Code);
   --  Decode a complete zstd file and deliver decoded bytes to Consumer.
   --  Max_Input_Bytes bounds the compressed file image accepted by this helper.
   --  Delivers blocks incrementally with up to 8 MiB of match history.
   --  Earlier blocks count toward Decoded_Size even on a later data error.
   --  Setting Continue to False returns Ok without checking the remainder.
   --  @param Input_Path compressed zstd input path
   --  @param Max_Input_Bytes maximum compressed bytes to read
   --  @param Consumer callback that receives decoded bytes
   --  @param Continue callback flag; set False to stop delivery
   --  @param Decoded_Size number of decoded bytes delivered
   --  @param Status set to Ok on success or a deterministic failure code

   procedure XZ_File_To_Consumer
     (Input_Path      : String;
      Max_Input_Bytes : Natural;
      Max_Output_Bytes : Natural;
      Consumer        : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size    : out Interfaces.Unsigned_64;
      Status          : out Status_Code;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null);
   --  Limit both input and decoded output before delivering data.
   --  @param Input_Path file to read
   --  @param Max_Input_Bytes cumulative input byte limit
   --  @param Max_Output_Bytes cumulative decoded byte limit
   --  @param Consumer receives consecutive output slices synchronously
   --  @param Continue clear to stop without checking the unread suffix
   --  @param Decoded_Size number of bytes delivered
   --  @param Status Ok on success or the failure code
   --  @param Progress optional cumulative progress callback returning False to cancel

   procedure XZ_File_To_Consumer
     (Input_Path      : String;
      Max_Input_Bytes : Natural;
      Consumer        : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size    : out Interfaces.Unsigned_64;
      Status          : out Status_Code;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null);
   --  Decode a complete XZ file and deliver decoded bytes to Consumer.
   --  Max_Input_Bytes bounds the compressed file image accepted by this helper.
   --  Chunks may precede the block check. The index and footer are validated last.
   --  @param Input_Path compressed XZ input path
   --  @param Max_Input_Bytes maximum compressed bytes to read
   --  @param Consumer callback that receives decoded bytes
   --  @param Continue callback flag; set False to stop delivery
   --  @param Decoded_Size number of decoded bytes delivered
   --  @param Status set to Ok on success or a deterministic failure code
   --  @param Progress optional cumulative progress callback returning False to cancel

   procedure LZ4_File_To_Consumer
     (Input_Path        : String;
      Max_Input_Bytes   : Natural;
      Max_Output_Bytes  : Natural;
      Consumer          : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size      : out Interfaces.Unsigned_64;
      Status            : out Status_Code;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0);
   --  Decode a complete LZ4 frame and deliver decoded bytes to Consumer.
   --  Verify and deliver one block at a time. Final content checks follow delivery.
   --  @param Preset optional LZ4 dictionary, using its last 65,535 bytes
   --  @param Dictionary_ID application identifier stored or checked in the LZ4 frame
   --  @param Input_Path compressed LZ4 input path
   --  @param Max_Input_Bytes maximum compressed bytes to read
   --  @param Max_Output_Bytes maximum decoded bytes to retain
   --  @param Consumer callback that receives decoded bytes
   --  @param Continue callback flag; set False to stop delivery
   --  @param Decoded_Size number of decoded bytes delivered
   --  @param Status set to Ok on success or a deterministic failure code

   procedure LZMA_Alone_File_To_Consumer
     (Input_Path        : String;
      Max_Input_Bytes   : Natural;
      Max_Output_Bytes  : Natural;
      Consumer          : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Decoded_Size      : out Interfaces.Unsigned_64;
      Status            : out Status_Code);
   --  Decode a complete legacy LZMA-alone file and deliver bounded output.
   --  @param Input_Path compressed LZMA-alone input path
   --  @param Max_Input_Bytes maximum compressed bytes to read
   --  @param Max_Output_Bytes maximum decoded bytes to retain
   --  @param Consumer callback that receives decoded bytes
   --  @param Continue callback flag; set False to stop delivery
   --  @param Decoded_Size number of decoded bytes delivered
   --  @param Status set to Ok on success or a deterministic failure code

   procedure BZip2_File
     (Input_Path      : String;
      Output_Path     : String;
      Max_Input_Bytes : Natural;
      Status          : out Status_Code);
   --  Encode Input_Path as a complete bzip2 stream at Output_Path.
   --  Read bounded chunks, combine block CRCs and publish the staged file on success.
   --  @param Input_Path plain input path
   --  @param Output_Path path that receives bzip2 output
   --  @param Max_Input_Bytes maximum plain bytes to read
   --  @param Status set to Ok on success or a deterministic failure code

   procedure Zstd_File
     (Input_Path      : String;
      Output_Path     : String;
      Max_Input_Bytes : Natural;
      Status          : out Status_Code);
   --  Encode Input_Path as a complete zstd frame at Output_Path.
   --  Max_Input_Bytes bounds the plain input file image accepted by this
   --  helper. Compression processes 128 KiB blocks and publishes the staged
   --  output only after the frame is complete.
   --  @param Input_Path plain input path
   --  @param Output_Path path that receives zstd output
   --  @param Max_Input_Bytes maximum plain bytes to read
   --  @param Status set to Ok on success or a deterministic failure code

   procedure XZ_LZMA2_File
     (Input_Path      : String;
      Output_Path     : String;
      Max_Input_Bytes : Natural;
      Status          : out Status_Code;
      XZ_Settings : XZ_Options := (others => <>); XZ_Block_Bytes : XZ_Block_Size := 65_536;
      Tuning : XZ_Tuning := (others => <>); Filters : XZ_Filter_Array := []; Check : XZ_Check := XZ_CRC32;
      Store_Sizes : Boolean := False;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Profile : XZ_Profile := (others => <>));
   --  Write one XZ stream in bounded LZMA2 blocks. Large indexes use a
   --  temporary file. Publish the staged output after the final footer.
   --  @param XZ_Settings encoder level and dictionary
   --  @param XZ_Block_Bytes maximum plain bytes per block
   --  @param Store_Sizes include packed and plain sizes in XZ block headers
   --  @param Progress optional caller-side progress function, False cancels
   --  @param Tuning XZ literal contexts, search strategy and automatic filter selection
   --  @param Filters up to three explicit XZ prefilters per independent block
   --  @param Check XZ integrity check used throughout the stream
   --  @param Input_Path plain input path
   --  @param Output_Path path that receives XZ output
   --  @param Max_Input_Bytes maximum plain bytes to read
   --  @param Status set to Ok on success or a deterministic failure code
   --  @param Profile XZ effort goal and adaptive settings

   function Inflate_With_Header
     (Input     : Byte_Array;
      Header    : Header_Type;
      GZip_Mode : GZip_Member_Mode;
      Status    : out Status_Code) return Byte_Array;
   --  Decode one complete compressed stream using an explicit wrapper mode
   --  and explicit gzip member policy. GZip_Mode is used for Header => GZip
   --  and for gzip streams detected through Header => Default.
   --  @param Input complete compressed stream for the selected Header
   --  @param Header wrapper/header mode to decode
   --  @param GZip_Mode gzip single-member or multi-member policy
   --  @param Status set to Ok on success or a deterministic failure code
   --  @return inflated bytes when Status is Ok; otherwise invalid partial data

   function Inflate_With_Dictionary
     (Input : Byte_Array; Dictionary : Byte_Array; Status : out Status_Code)
      return Byte_Array;
   --  Decode one complete zlib-wrapped Deflate stream that may use the
   --  zlib FDICT preset dictionary mechanism. Dictionary is explicit,
   --  zlib-only, and its Adler-32 DICTID must match the stream when FDICT
   --  is set.
   --  @param Input complete zlib stream to decode
   --  @param Dictionary preset dictionary bytes supplied by the caller
   --  @param Status set to Ok on success or a deterministic failure code
   --  @return inflated bytes when Status is Ok; otherwise invalid partial data

   procedure Inflate_File
     (Input_Path : String; Output_Path : String; Status : out Status_Code);
   --  Decode one complete zlib, gzip, or raw Deflate stream from a file into
   --  another file using the same implicit wrapper auto-detection as Inflate.
   --  Decoding streams through Inflate_File_Streaming, so the file size is not
   --  bounded by the calling task's stack.
   --  @param Input_Path path to the compressed stream
   --  @param Output_Path path that receives inflated bytes
   --  @param Status set to Ok or a deterministic failure code

   procedure Inflate_Raw_File
     (Input_Path : String; Output_Path : String; Status : out Status_Code);
   --  Decode one complete raw Deflate payload from a file into another file.
   --  It does not auto-detect zlib or gzip wrappers. Decoding streams through
   --  Inflate_Raw_File_Streaming, so the file size is not bounded by the
   --  calling task's stack.
   --  @param Input_Path path to the raw Deflate payload
   --  @param Output_Path path that receives inflated bytes
   --  @param Status set to Ok or a deterministic failure code

   function Deflate_Stored
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array;
   --  Encode bytes as a valid zlib stream using stored Deflate blocks.
   --  @param Input uncompressed bytes
   --  @param Status set to Ok or a deterministic failure code
   --  @return zlib stream containing stored Deflate blocks

   procedure Deflate_Stored_File
     (Input_Path : String; Output_Path : String; Status : out Status_Code);
   --  Encode a file as a stored-block zlib stream.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives the zlib stream
   --  @param Status set to Ok or a deterministic failure code

   function Deflate_Fixed
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array;
   --  Encode bytes as a valid zlib stream using fixed-Huffman Deflate.
   --  The fixed-Huffman writer uses a conservative bounded LZ77 matcher and
   --  emits valid fixed-Huffman literals and length/distance pairs.
   --  @param Input uncompressed bytes
   --  @param Status set to Ok or a deterministic failure code
   --  @return zlib stream containing one fixed-Huffman Deflate block

   procedure Deflate_Fixed_File
     (Input_Path : String; Output_Path : String; Status : out Status_Code);
   --  Encode a file as a fixed-Huffman zlib stream.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives the zlib stream
   --  @param Status set to Ok or a deterministic failure code

   function Deflate_Dynamic
     (Input : Byte_Array; Status : out Status_Code) return Byte_Array;
   --  Encode bytes as a valid zlib stream using dynamic-Huffman Deflate.
   --  The dynamic-Huffman writer uses a conservative bounded LZ77 matcher;
   --  default level policy enables conservative lazy matching internally. It
   --  does not expose optimal parsing, gzip wrapping through this
   --  Deflate_Dynamic API, or ZIP output.
   --  @param Input uncompressed bytes
   --  @param Status set to Ok or a deterministic failure code
   --  @return zlib stream containing one dynamic-Huffman Deflate block

   procedure Deflate_Dynamic_File
     (Input_Path : String; Output_Path : String; Status : out Status_Code);
   --  Encode a file as a dynamic-Huffman zlib stream.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives the zlib stream
   --  @param Status set to Ok or a deterministic failure code

   function Deflate
     (Input  : Byte_Array;
      Mode   : Compression_Mode := Auto;
      Status : out Status_Code) return Byte_Array;
   --  Encode bytes as a valid zlib stream using a public compression policy.
   --  Stored, Fixed, and Dynamic are exact aliases for the corresponding
   --  explicit APIs. Auto compares successful outputs, chooses the smallest
   --  valid stream, and never returns corrupt or partial compressed output.
   --  Equal-size valid streams use the deterministic tie-breaker Stored,
   --  then Fixed, then Dynamic.
   --  @param Input uncompressed bytes
   --  @param Mode compression mode or Auto policy
   --  @param Status set to Ok or a deterministic failure code
   --  @return zlib stream when Status is Ok; otherwise empty array

   function Deflate_Bound (Input_Length : Natural) return Natural
     with SPARK_Mode => On;
   --  Return a conservative upper bound for zlib-wrapped output produced by
   --  this package's Deflate APIs for an input of Input_Length bytes. The
   --  value includes the zlib header and Adler-32 trailer and saturates at
   --  Natural'Last if the arithmetic would overflow.
   --  @param Input_Length number of uncompressed input bytes
   --  @return conservative zlib output size bound

   function Deflate
     (Input : Byte_Array; Level : Compression_Level; Status : out Status_Code)
      return Byte_Array;
   --  Encode bytes as a zlib stream using broad compression Level.
   --  Level 0 maps to Stored, level 1 maps to Fixed, levels 2 .. 3 map to
   --  greedy Auto, levels 4 .. 7 map to lazy Auto, and levels 8 .. 9 map to
   --  bounded-optimal Auto.
   --  @param Input uncompressed bytes
   --  @param Level broad compression-effort policy
   --  @param Status set to Ok or a deterministic failure code
   --  @return zlib stream when Status is Ok; otherwise empty array

   function Deflate_With_Dictionary
     (Input      : Byte_Array;
      Dictionary : Byte_Array;
      Mode       : Compression_Mode := Auto;
      Status     : out Status_Code) return Byte_Array;
   --  Encode bytes as a zlib-wrapped Deflate stream with FDICT set and a
   --  big-endian DICTID equal to Adler-32(Dictionary). Raw Deflate and gzip
   --  do not use this zlib wrapper mechanism.
   --  @param Input uncompressed bytes
   --  @param Dictionary preset bytes whose last 32 KiB seed the compression history
   --  @param Mode compression mode or Auto policy
   --  @param Status set to Ok or a deterministic failure code
   --  @return zlib stream when Status is Ok; otherwise empty array
   procedure Deflate_File
     (Input_Path  : String;
      Output_Path : String;
      Level       : Compression_Level;
      Status      : out Status_Code);
   --  Encode a file as a zlib stream using broad compression Level.
   --  Encoding streams through the corresponding *_Streaming helper, so the
   --  file size is not bounded by the calling task's stack; the emitted bytes
   --  are unchanged.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives the zlib stream
   --  @param Level broad compression-effort policy
   --  @param Status set to Ok or a deterministic failure code
   procedure Deflate_File
     (Input_Path  : String;
      Output_Path : String;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code);
   --  Encode a file as a zlib stream using Deflate with Mode.
   --  Encoding streams through the corresponding *_Streaming helper, so the
   --  file size is not bounded by the calling task's stack; the emitted bytes
   --  are unchanged.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives the zlib stream
   --  @param Mode compression mode or Auto policy
   --  @param Status set to Ok or a deterministic failure code

   type GZip_Metadata is private;
   --  Optional gzip header metadata. No_GZip_Metadata preserves the exact
   --  deterministic minimal gzip header used by existing GZip APIs.

   function No_GZip_Metadata return GZip_Metadata;
   --  Return the default empty gzip metadata value.
   --  @return metadata that emits the deterministic minimal gzip header
   procedure Set_Name (Metadata : in out GZip_Metadata; Name : String);
   --  Set gzip FNAME metadata. Name must not contain NUL.
   --  @param Metadata metadata object to update
   --  @param Name file-name metadata encoded in the gzip header
   procedure Set_Comment (Metadata : in out GZip_Metadata; Comment : String);
   --  Set gzip FCOMMENT metadata. Comment must not contain NUL.
   --  @param Metadata metadata object to update
   --  @param Comment comment metadata encoded in the gzip header
   procedure Set_MTime
     (Metadata : in out GZip_Metadata; MTime : Interfaces.Unsigned_32)
     with SPARK_Mode => On;
   --  Set gzip MTIME metadata.
   --  @param Metadata metadata object to update
   --  @param MTime Unix timestamp value to encode in the gzip header
   procedure Set_OS (Metadata : in out GZip_Metadata; OS : Byte)
     with SPARK_Mode => On;
   --  Set gzip OS metadata byte.
   --  @param Metadata metadata object to update
   --  @param OS gzip operating-system identifier byte
   procedure Set_XFL (Metadata : in out GZip_Metadata; XFL : Byte)
     with SPARK_Mode => On;
   --  Set gzip XFL metadata byte. The default deterministic value is 0.
   --  @param Metadata metadata object to update
   --  @param XFL gzip extra-flags byte
   procedure Set_Extra (Metadata : in out GZip_Metadata; Extra : Byte_Array);
   --  Set gzip FEXTRA metadata. Extra may contain arbitrary bytes, including
   --  NUL. Lengths above 65_535 mark Metadata invalid deterministically.
   --  @param Metadata metadata object to update
   --  @param Extra raw FEXTRA field bytes to encode in the gzip header
   procedure Set_Header_CRC
     (Metadata : in out GZip_Metadata; Enabled : Boolean)
     with SPARK_Mode => On;
   --  Enable or disable gzip FHCRC output.
   --  @param Metadata metadata object to update
   --  @param Enabled True to emit and validate a gzip header CRC field

   procedure Read_GZip_Header
     (Input    : Byte_Array;
      Metadata : out GZip_Metadata;
      Status   : out Status_Code);
   --  Parse a gzip member's header without decompressing the payload -- the
   --  read complement of the Set_* writers above. Recovers FNAME, FCOMMENT,
   --  MTIME, OS, XFL, the FHCRC flag and the raw FEXTRA field into Metadata, so
   --  a caller can present a .gz member's metadata cheaply.
   --  @param Input the gzip member (header need only be complete, not the body)
   --  @param Metadata receives the parsed header fields; No_GZip_Metadata on
   --         failure
   --  @param Status Ok, Invalid_Header (bad magic/compression method), or
   --         Unexpected_End_Of_Input (header truncated before a declared field)

   function Is_Valid (Metadata : GZip_Metadata) return Boolean;
   --  Whether Metadata is internally consistent (e.g. no NUL in a name, FEXTRA
   --  within the 65_535 limit). Set_* mark it invalid on a rejected value.
   --  @param Metadata parsed gzip header metadata
   --  @return True when Metadata holds no rejected field
   function Has_Name (Metadata : GZip_Metadata) return Boolean;
   --  Whether an FNAME field is present.
   --  @param Metadata parsed gzip header metadata
   --  @return True when an FNAME field was read
   function Name (Metadata : GZip_Metadata) return String;
   --  The FNAME file name, or "" when absent.
   --  @param Metadata parsed gzip header metadata
   --  @return the FNAME file name, or "" when absent
   function Has_Comment (Metadata : GZip_Metadata) return Boolean;
   --  Whether an FCOMMENT field is present.
   --  @param Metadata parsed gzip header metadata
   --  @return True when an FCOMMENT field was read
   function Comment (Metadata : GZip_Metadata) return String;
   --  The FCOMMENT text, or "" when absent.
   --  @param Metadata parsed gzip header metadata
   --  @return the FCOMMENT text, or "" when absent
   function Has_MTime (Metadata : GZip_Metadata) return Boolean;
   --  Whether an MTIME was read (Read_GZip_Header always reads one).
   --  @param Metadata parsed gzip header metadata
   --  @return True when an MTIME field was read
   function MTime (Metadata : GZip_Metadata) return Interfaces.Unsigned_32;
   --  The MTIME field (Unix seconds; 0 means "no timestamp").
   --  @param Metadata parsed gzip header metadata
   --  @return the MTIME field in Unix seconds (0 means none)
   function Has_OS (Metadata : GZip_Metadata) return Boolean;
   --  Whether an OS byte was read.
   --  @param Metadata parsed gzip header metadata
   --  @return True when an OS byte was read
   function OS (Metadata : GZip_Metadata) return Byte;
   --  The OS identifier byte (255 = unknown).
   --  @param Metadata parsed gzip header metadata
   --  @return the OS identifier byte (255 = unknown)
   function Has_XFL (Metadata : GZip_Metadata) return Boolean;
   --  Whether an XFL byte was read.
   --  @param Metadata parsed gzip header metadata
   --  @return True when an XFL byte was read
   function XFL (Metadata : GZip_Metadata) return Byte;
   --  The XFL extra-flags byte.
   --  @param Metadata parsed gzip header metadata
   --  @return the XFL extra-flags byte
   function Has_Extra (Metadata : GZip_Metadata) return Boolean;
   --  Whether an FEXTRA field is present.
   --  @param Metadata parsed gzip header metadata
   --  @return True when an FEXTRA field was read
   function Extra (Metadata : GZip_Metadata) return Byte_Array;
   --  The raw FEXTRA field bytes, or an empty array when absent.
   --  @param Metadata parsed gzip header metadata
   --  @return the raw FEXTRA bytes, or an empty array when absent
   function Has_Header_CRC (Metadata : GZip_Metadata) return Boolean;
   --  Whether an FHCRC header-checksum field was present. Read_GZip_Header
   --  validates the checksum and fails with Invalid_Checksum on a mismatch, so
   --  a True here means the header CRC-16 was present and correct.
   --  @param Metadata parsed gzip header metadata
   --  @return True when a valid FHCRC field was read
   function Header_Length (Metadata : GZip_Metadata) return Natural;
   --  The gzip header length in bytes: the offset of the first Deflate byte,
   --  i.e. the fixed 10-byte header plus any FEXTRA, FNAME, FCOMMENT, and FHCRC
   --  fields. 0 for metadata that was never read from an input.
   --  @param Metadata parsed gzip header metadata
   --  @return the header length in bytes, or 0 when not read from an input

   function GZip
     (Input  : Byte_Array;
      Mode   : Compression_Mode := Auto;
      Status : out Status_Code) return Byte_Array;
   --  Encode bytes as a deterministic minimal gzip stream using Mode.
   --  The gzip member has no optional metadata fields, MTIME is zero, OS is
   --  255, and the trailer contains CRC32 and ISIZE for Input. Stored, Fixed,
   --  Dynamic, and Auto use the same Deflate payload policy as Deflate.
   --  @param Input uncompressed bytes
   --  @param Mode compression mode or Auto policy
   --  @param Status set to Ok or a deterministic failure code
   --  @return gzip stream when Status is Ok; otherwise empty array

   function GZip_Bound (Input_Length : Natural) return Natural
     with SPARK_Mode => On;
   --  Return a conservative upper bound for deterministic minimal gzip output
   --  produced by this package's GZip APIs for an input of Input_Length bytes.
   --  The value includes the fixed gzip header and CRC32/ISIZE trailer, but
   --  not optional metadata fields. It saturates at Natural'Last if the
   --  arithmetic would overflow.
   --  @param Input_Length number of uncompressed input bytes
   --  @return conservative minimal gzip output size bound

   function GZip
     (Input    : Byte_Array;
      Mode     : Compression_Mode;
      Metadata : GZip_Metadata;
      Status   : out Status_Code) return Byte_Array;
   --  Encode bytes as a gzip stream with optional header metadata.
   --  @param Input uncompressed bytes
   --  @param Mode compression mode or Auto policy
   --  @param Metadata optional gzip header fields to emit
   --  @param Status set to Ok or a deterministic failure code
   --  @return gzip stream when Status is Ok; otherwise empty array
   function GZip
     (Input : Byte_Array; Level : Compression_Level; Status : out Status_Code)
      return Byte_Array;
   --  Encode bytes as a deterministic minimal gzip stream using broad
   --  compression Level. Level mapping does not alter gzip wrapper semantics.
   --  @param Input uncompressed bytes
   --  @param Level broad compression-effort policy
   --  @param Status set to Ok or a deterministic failure code
   --  @return gzip stream when Status is Ok; otherwise empty array
   function GZip_Members
     (Inputs : Text_Array;
      Mode   : Compression_Mode := Auto;
      Status : out Status_Code) return Byte_Array;
   --  Encode each Text_Array element as an independent deterministic gzip
   --  member and concatenate the members. Text is encoded as byte values of
   --  each Character in order; use GZip_File_Members for file payloads.
   --  @param Inputs text payloads to encode as separate gzip members
   --  @param Mode compression mode or Auto policy for each member
   --  @param Status set to Ok or a deterministic failure code
   --  @return concatenated gzip members when Status is Ok; otherwise empty array
   function GZip
     (Input    : Byte_Array;
      Level    : Compression_Level;
      Metadata : GZip_Metadata;
      Status   : out Status_Code) return Byte_Array;
   --  Encode bytes as a gzip stream with optional metadata and broad
   --  compression Level.
   --  @param Input uncompressed bytes
   --  @param Level broad compression-effort policy
   --  @param Metadata optional gzip header fields to emit
   --  @param Status set to Ok or a deterministic failure code
   --  @return gzip stream when Status is Ok; otherwise empty array
   procedure GZip_File
     (Input_Path  : String;
      Output_Path : String;
      Level       : Compression_Level;
      Status      : out Status_Code);
   --  Encode a file as a deterministic minimal gzip stream using broad
   --  compression Level.
   --
   --  Read in bounded chunks and publish the staged file after its trailer.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives the gzip stream
   --  @param Level broad compression-effort policy
   --  @param Status set to Ok or a deterministic failure code

   procedure GZip_File
     (Input_Path  : String;
      Output_Path : String;
      Level       : Compression_Level;
      Metadata    : GZip_Metadata;
      Status      : out Status_Code);
   --  Encode a file as a gzip stream using broad compression Level and
   --  optional header metadata. Both header and body are streamed.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives the gzip stream
   --  @param Level broad compression-effort policy
   --  @param Metadata optional gzip header fields to emit
   --  @param Status set to Ok or a deterministic failure code

   procedure GZip_File
     (Input_Path  : String;
      Output_Path : String;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code);
   --  Encode a file as a deterministic minimal gzip stream using Mode. With no
   --  header metadata to emit this streams rather than buffering the input; see
   --  the Level-based overload above.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives the gzip stream
   --  @param Mode compression mode or Auto policy
   --  @param Status set to Ok or a deterministic failure code

   procedure GZip_File
     (Input_Path  : String;
      Output_Path : String;
      Mode        : Compression_Mode;
      Metadata    : GZip_Metadata;
      Status      : out Status_Code);
   --  Encode a file as a gzip stream using Mode and optional header metadata.
   --  Stream the header and body and publish the staged file on success.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives the gzip stream
   --  @param Mode compression mode or Auto policy
   --  @param Metadata optional gzip header fields to emit
   --  @param Status set to Ok or a deterministic failure code
   procedure GZip_File_Members
     (Input_Paths : Text_Array;
      Output_Path : String;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code);
   --  Encode each input file as one gzip member and concatenate the members
   --  into Output_Path. Missing inputs fail before writing output.
   --  @param Input_Paths file paths to encode as separate gzip members
   --  @param Output_Path path that receives concatenated gzip members
   --  @param Mode compression mode or Auto policy for each member
   --  @param Status set to Ok or a deterministic failure code
   function Deflate_Raw
     (Input  : Byte_Array;
      Mode   : Compression_Mode := Auto;
      Status : out Status_Code) return Byte_Array;
   --  Encode bytes as raw Deflate output when Mode => Stored, Fixed,
   --  Dynamic, or Auto. The output contains Deflate blocks only: no zlib
   --  header, no Adler-32 footer, no gzip header, no CRC32 trailer, and no
   --  ISIZE trailer. Auto uses the same deterministic block-local
   --  Stored/Fixed/Dynamic size-scoring policy as wrapped compression.
   --  @param Input uncompressed bytes
   --  @param Mode Stored, Fixed, Dynamic, or Auto for raw output
   --  @param Status set to Ok on success
   --  @return raw Deflate stream when Status is Ok; otherwise empty array

   function LZMA2_Raw_Compress
     (Input : Byte_Array; Status : out Status_Code; Options : XZ_Options := (others => <>);
      Tuning : XZ_Tuning := (others => <>);
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Preset : Byte_Array := []) return Byte_Array;
   --  Emit a terminated raw LZMA2 stream. The optional preset seeds history
   --  with its dictionary-sized suffix. Pass the same bytes to the decoder.
   --  @param Input source bytes
   --  @param Status Ok on success or the failure code
   --  @param Options compression level and dictionary settings
   --  @param Tuning literal contexts, search strategy and automatic filter selection
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @param Preset external initial history shared with the other endpoint
   --  @return terminated raw stream or an empty array on failure

   function LZMA2_Raw_Decompress
     (Input : Byte_Array; Max_Output_Bytes : Natural; Status : out Status_Code;
      Dictionary_Log : Positive := 16;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Preset : Byte_Array := []) return Byte_Array;
   --  Decode exactly one raw stream using an external dictionary log in 12 .. 30.
   --  Neither the dictionary identifier nor a checksum is stored in raw LZMA2.
   --  @param Input source bytes
   --  @param Max_Output_Bytes cumulative output byte limit
   --  @param Status Ok on success or the failure code
   --  @param Dictionary_Log base-two logarithm of the dictionary size in bytes
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @param Preset external initial history shared with the other endpoint
   --  @return decoded bytes or an empty array on failure

   function XZ_Arena_Size
     (Encoding : Boolean; Input_Bytes : Natural; Options : XZ_Options := (others => <>);
      Finder : XZ_Match_Finder := Hash_Chain;
      Filtered : Boolean := False; Preset_Bytes : Natural := 0) return Interfaces.Unsigned_64;
   --  Required scratch for XZ_Code_Into, including alignment. For encoding
   --  pass the largest block and set Filtered for explicit or automatic filters.
   --  @param Encoding True to encode, False to decode
   --  @param Input_Bytes source length in bytes
   --  @param Options compression level and dictionary settings
   --  @param Finder match search strategy
   --  @param Filtered reserve scratch for explicit prefilters
   --  @return required arena capacity in bytes
   --  @param Preset_Bytes raw LZMA2 dictionary length supplied on the first step

   procedure XZ_Code_Into
     (Encoding : Boolean; Input : Byte_Array; Output, Arena : in out Byte_Array;
      Written : out Natural; Status : out Status_Code; Options : XZ_Options := (others => <>);
      Tuning : XZ_Tuning := (others => <>); Check : XZ_Check := XZ_CRC32; Raw : Boolean := False;
      Filters : XZ_Filter_Array := []; Block_Bytes : XZ_Block_Size := XZ_Block_Size'Last;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Preset : Byte_Array := []);
   --  Allocation-free filtered XZ blocks or raw LZMA2. Block_Bytes splits encoding.
   --  XZ decoding accepts multiple blocks, padding and concatenated streams.
   --  Use disjoint buffers. Only consume Output's first Written bytes on Ok.
   --  Decoding infers the XZ check and dictionary. Raw decoding uses Options.
   --  @param Encoding True to encode, False to decode
   --  @param Input source bytes
   --  @param Output caller-owned result buffer
   --  @param Arena caller-owned scratch buffer separate from input and output
   --  @param Written number of bytes written to the supplied buffer
   --  @param Status Ok on success or the failure code
   --  @param Options compression level and dictionary settings
   --  @param Tuning literal contexts, search strategy and automatic filter selection
   --  @param Check block integrity algorithm
   --  @param Raw raw LZMA2 framing without a container
   --  @param Filters prefilters in encoding order
   --  @param Block_Bytes maximum plain bytes per block
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @param Preset external initial history shared with the other endpoint

   type XZ_Block_Metadata is record
      Stream_Number : Positive := 1;
      File_Offset, Plain_Offset, Unpadded_Bytes, Plain_Bytes : Interfaces.Unsigned_64 := 0;
      Dictionary_Bytes : Interfaces.Unsigned_64 := 0;
      Check : XZ_Check := XZ_None;
      Filter_Count : Natural range 0 .. 3 := 0;
      Filters : XZ_Filter_Array (1 .. 3) := [others => (XZ_Delta, 1, 0)];
   end record;
   --  Zero-based offsets. Filters lists the prefilters in encoding order.

   function XZ_Stream_Count (Index : XZ_Seek_Index) return Natural;
   --  Count streams, including streams with empty indexes.
   --  @param Index reusable XZ seek index
   --  @return number of indexed streams
   function XZ_Block_Count (Index : XZ_Seek_Index) return Natural;
   --  Count blocks across all streams in an open index.
   --  @param Index reusable XZ seek index
   --  @return number of indexed blocks
   procedure XZ_Inspect_Block
     (Index : in out XZ_Seek_Index; Number : Positive; Info : out XZ_Block_Metadata; Status : out Status_Code);
   --  Validate and inspect a one-based block header without decoding the payload.
   --  @param Index reusable XZ seek index
   --  @param Number one-based block number
   --  @param Info metadata for the selected entry
   --  @param Status Ok on success or the failure code

   procedure XZ_Recover_Tail
     (Block : Byte_Array; Output : in out Byte_Array; Written : out Natural; Status : out Status_Code;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := 67_108_864);
   --  Input starts at an XZ block header. Return only decoded provisional bytes from a truncated block.
   --  @param Block bytes starting at the block header
   --  @param Output caller-owned result buffer
   --  @param Written number of bytes written to the supplied buffer
   --  @param Status Ok on success or the failure code
   --  @param Max_Dictionary_Bytes maximum declared dictionary size in bytes
   type XZ_Confidence is (Missing, Provisional, Reconstructed, Verified);
   type XZ_Fragment_Extent is record
      File_Offset, Packed_Bytes, Plain_Offset, Plain_Bytes : Interfaces.Unsigned_64;
      Available : Boolean;
      Confidence : XZ_Confidence := Missing;
   end record;
   procedure XZ_Recover_Fragments
     (Index : in out XZ_Seek_Index; Number : Positive;
      Consumer : not null access procedure
        (File_Offset, Plain_Offset : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean);
      Recovered : out Natural; Status : out Status_Code;
      Max_Block_Bytes : XZ_Block_Size := 64 * 1_024 * 1_024;
      Report : access procedure (Extent : XZ_Fragment_Extent) := null; Known_Prefix : Byte_Array := []);
   --  Reconstruct damaged stored Delta chunk controls when the complete check passes.
   --  Otherwise fragments are provisional. Supply a known prefix through gaps for Delta.
   --  Resume after a damaged payload only at an independent dictionary reset.
   --  Offsets refer to the original input and decoded stream. Recovered counts bytes.
   --  @param Index reusable XZ seek index
   --  @param Number one-based block number
   --  @param Consumer synchronous receiver for decoded bytes
   --  @param Data unchecked chunk valid during the callback
   --  @param Continue clear in the callback to stop delivery
   --  @param Recovered number of unchecked bytes delivered
   --  @param Status Ok on success or the failure code
   --  @param Max_Block_Bytes maximum decoded size of one block
   --  @param Report ordered callback for available and missing ranges
   --  @param Known_Prefix known decoded bytes from the start of this block
   type XZ_Recovery_Policy is (Checked_Only, Include_Unchecked, Reject_Unchecked);
   procedure XZ_Recover
     (Input : Byte_Array; Max_Output_Bytes : Natural;
      Consumer : not null access procedure (File_Offset : Natural; Data : Byte_Array; Continue : in out Boolean);
      Recovered : out Natural; Status : out Status_Code; Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Policy : XZ_Recovery_Policy := Checked_Only);
   --  Scan aligned blocks. By default deliver only checksum-verified data. Recovered
   --  counts blocks. Success does not imply the complete file was recovered.
   --  @param Input source bytes
   --  @param Max_Output_Bytes cumulative output byte limit
   --  @param Consumer synchronous receiver for decoded bytes
   --  @param Data decoded slice valid during the callback
   --  @param Continue clear in the callback to stop delivery
   --  @param Recovered number of accepted blocks
   --  @param Status Ok on success or the failure code
   --  @param Max_Block_Bytes maximum decoded size of one block
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @param Policy handling of blocks without an integrity check

   type XZ_Recovery_Kind is (Verified_Block, Unchecked_Block, Skipped_Block, Damaged_Region);
   type XZ_Recovery_Event is record
      Kind : XZ_Recovery_Kind;
      File_Offset, Packed_Bytes, Recovered_Offset, Plain_Bytes : Interfaces.Unsigned_64;
      Reason : Status_Code;
   end record;
   --  Offsets are zero based. Recovered_Offset counts bytes already delivered.
   function XZ_JSON (Stats : XZ_Decode_Statistics) return String;
   --  @param Stats one block observation
   --  @return a JSON object with byte offsets, timing and status
   function XZ_JSON (Event : XZ_Recovery_Event) return String;
   --  @param Event one recovery event
   --  @return a JSON object with original and recovered extents
   function XZ_JSON (Extent : XZ_Fragment_Extent) return String;
   --  @param Extent one fragment report
   --  @return a JSON object with extent and confidence
   procedure XZ_Verify_All
     (Index : in out XZ_Seek_Index; Failures : out Natural; Status : out Status_Code;
      Report : not null access procedure (Location : XZ_Diagnostic; Reason : Status_Code);
      Max_Block_Bytes : Natural := 64 * 1_024 * 1_024; Workers : Compression_Workers := 1;
      Detail : access procedure (Location : XZ_Diagnostic; Reason : Status_Code; Stage : XZ_Failure_Stage) := null;
      Observe : access procedure (Stats : XZ_Decode_Statistics) := null);
   --  Bypass the cache and report each failed block. Status retains the first failure.
   --  @param Index reusable XZ seek index
   --  @param Failures number of failing blocks
   --  @param Status first failure in block order or Ok
   --  @param Report ordered callback for each failed block
   --  @param Reason status for the failed block
   --  @param Max_Block_Bytes maximum decoded size of one block
   --  @param Workers worker count for independent blocks
   --  @param Detail optional ordered callback identifying the failing codec stage
   --  @param Stage location of the failure in the decoding pipeline
   --  @param Observe ordered callback with timings, counts and detection positions

   procedure XZ_Recover_File
     (Path : String; Max_Output_Bytes : Interfaces.Unsigned_64;
      Consumer : not null access procedure
        (File_Offset : Interfaces.Unsigned_64; Data : Byte_Array; Continue : in out Boolean);
      Recovered : out Natural; Status : out Status_Code; Max_Block_Bytes : XZ_Block_Size := 64 * 1_024 * 1_024;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Policy : XZ_Recovery_Policy := Checked_Only;
      Report : access procedure (Event : XZ_Recovery_Event) := null; Byte_Scan : Boolean := False);
   --  Scan with a bounded candidate buffer. Reporting and nondefault policies first
   --  try the directory for precise offsets. Only Include_Unchecked accepts check zero.
   --  @param Path XZ source file path
   --  @param Max_Output_Bytes cumulative output byte limit
   --  @param Consumer synchronous receiver for decoded bytes
   --  @param Data decoded slice valid during the callback
   --  @param Continue clear in the callback to stop delivery
   --  @param Recovered number of accepted blocks
   --  @param Status Ok on success or the failure code
   --  @param Max_Block_Bytes maximum decoded size of one block
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @param Policy handling of blocks without an integrity check
   --  @param Report ordered recovery event callback
   --  @param Byte_Scan try every byte alignment and check method when stream metadata is lost

   function XZ_Rebuild_Index
     (Input : Byte_Array; Max_Output_Bytes : Natural; Recovered : out Natural; Status : out Status_Code;
      Max_Block_Bytes : Natural := 64 * 1_024 * 1_024;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64) return Boolean := null;
      Policy : XZ_Recovery_Policy := Checked_Only)
      return Byte_Array;
   --  Preserve verified compressed blocks and write fresh headers, indexes and
   --  footers. By default unchecked blocks are omitted. Check Recovered.
   --  @param Input source bytes
   --  @param Max_Output_Bytes cumulative output byte limit
   --  @param Recovered number of accepted blocks
   --  @param Status Ok on success or the failure code
   --  @param Max_Block_Bytes maximum decoded size of one block
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @param Policy handling of blocks without an integrity check
   --  @return rebuilt image or an empty array on failure
   procedure XZ_Rebuild_Index_File
     (Path, Destination : String; Max_Output_Bytes : Interfaces.Unsigned_64;
      Recovered : out Natural; Status : out Status_Code; Max_Block_Bytes : XZ_Block_Size := 64 * 1_024 * 1_024;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64) return Boolean := null;
      Policy : XZ_Recovery_Policy := Checked_Only;
      Report : access procedure (Event : XZ_Recovery_Event) := null; Strict : Boolean := False;
      Preserve_Layout : Boolean := False);
   --  Copy each accepted compressed block into a fresh XZ stream. Strict requires intact
   --  metadata and every block. Unchecked blocks require explicit opt-in.
   --  Preserve_Layout groups blocks by source stream and retains identifiable padding.
   --  @param Path XZ source file path
   --  @param Destination staged output file path
   --  @param Max_Output_Bytes cumulative output byte limit
   --  @param Recovered number of accepted blocks
   --  @param Status Ok on success or the failure code
   --  @param Max_Block_Bytes maximum decoded size of one block
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @param Policy handling of blocks without an integrity check
   --  @param Report ordered recovery event callback
   --  @param Strict require intact metadata and complete recovery
   --  @param Preserve_Layout keep identifiable stream boundaries and padding
   procedure XZ_Repair_File
     (Path, Destination : String; Max_Output_Bytes : Interfaces.Unsigned_64;
      Recovered : out Natural; Status : out Status_Code; Max_Block_Bytes : XZ_Block_Size := 64 * 1_024 * 1_024;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64) return Boolean := null;
      Policy : XZ_Recovery_Policy := Checked_Only;
      Report : access procedure (Event : XZ_Recovery_Event) := null; Strict : Boolean := False);
   --  Recompress recovered data into a staged CRC64 file. Commit only on Ok.
   --  @param Path XZ source file path
   --  @param Destination staged output file path
   --  @param Max_Output_Bytes cumulative output byte limit
   --  @param Recovered number of accepted blocks
   --  @param Status Ok on success or the failure code
   --  @param Max_Block_Bytes maximum decoded size of one block
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @param Policy handling of blocks without an integrity check
   --  @param Report ordered recovery event callback
   --  @param Strict require intact metadata and complete recovery
   type XZ_Block_Statistics is record
      Plain_Bytes, Encoded_Bytes, Stored_Bytes, Literals, Matches, Repeated_Matches,
        Short_Reps, Matched_Bytes, Unfiltered_Bytes : Natural := 0;
      Ratio : Long_Float := 0.0;
   end record;
   type XZ_Block_Observer is access procedure
     (Number : Interfaces.Unsigned_64; Stats : XZ_Block_Statistics);
   --  Called in order by the encoder after each published XZ block.
   type XZ_Worker_Pool is limited private;
   type XZ_Batch_Job is record
      Input_Bytes, Output_Capacity : Natural;
      Written : Natural := 0;
      Status : Status_Code := Ok;
   end record;
   type XZ_Batch is array (Positive range <>) of XZ_Batch_Job;
   procedure XZ_Prepare (Pool : in out XZ_Worker_Pool; Workers : Compression_Workers; Status : out Status_Code);
   --  @param Pool reusable worker pool
   --  @param Workers worker count for independent blocks
   --  @param Status Ok on success or the failure code
   procedure XZ_Release (Pool : in out XZ_Worker_Pool);
   --  Prepare once before allocation-free batches. Release also occurs at scope exit.
   --  @param Pool reusable worker pool
   procedure XZ_Run_Batch
     (Pool : in out XZ_Worker_Pool; Encoding : Boolean; Jobs : in out XZ_Batch;
      Input : Byte_Array; Output, Arena : in out Byte_Array; Status : out Status_Code;
      Options : XZ_Options := (others => <>); Tuning : XZ_Tuning := (others => <>); Check : XZ_Check := XZ_CRC32);
   --  Each job codes an independent image. Concatenate input slices, output
   --  capacities and XZ_Arena_Size scratch slices in job order. Buffers must be
   --  disjoint. Only consume results on Ok. A pool has one caller at a time.
   --  @param Pool reusable worker pool
   --  @param Encoding True to encode, False to decode
   --  @param Jobs ordered input lengths, output capacities and per-job results
   --  @param Input source bytes
   --  @param Output caller-owned result buffer
   --  @param Arena caller-owned scratch buffer separate from input and output
   --  @param Status Ok on success or the failure code
   --  @param Options compression level and dictionary settings
   --  @param Tuning literal contexts, search strategy and automatic filter selection
   --  @param Check block integrity algorithm
   function XZ_Parallel_Size
     (Encoding : Boolean; Workers : Compression_Workers; Block_Bytes : XZ_Block_Size;
      Max_Index_Bytes : Positive := 65_536; Options : XZ_Options := (others => <>);
      Tuning : XZ_Tuning := (others => <>); Filtered : Boolean := False) return Interfaces.Unsigned_64;
   --  @param Encoding True to encode, False to decode
   --  @param Workers worker count for independent blocks
   --  @param Block_Bytes maximum plain bytes per block
   --  @param Max_Index_Bytes maximum encoded index size in bytes per stream
   --  @param Options compression level and dictionary settings
   --  @param Tuning literal contexts, search strategy and automatic filter selection
   --  @return required shared arena capacity in bytes
   --  @param Filtered reserve scratch for explicit prefilters
   type XZ_Parallel_Checkpoint is record
      Partial : Boolean := False;
      Encoding : Boolean := False;
      Input_Bytes, Output_Bytes, Streams : Interfaces.Unsigned_64 := 0;
   end record;
   --  Reposition both callbacks to the recorded byte counts. A partial checkpoint
   --  also requires the original Checkpoint_Data and matching stream settings.
   function XZ_Parallel_Checkpoint_Size
     (Block_Bytes : XZ_Block_Size; Max_Index_Bytes : Positive := 65_536) return Interfaces.Unsigned_64;
   --  Bound for Checkpoint_Data, including an incomplete block and index.
   --  @param Block_Bytes maximum plain bytes per block
   --  @param Max_Index_Bytes maximum encoded index size in bytes per stream
   --  @return minimum bytes for the checkpoint buffer
   procedure XZ_Parallel_Stream
     (Pool : in out XZ_Worker_Pool; Encoding : Boolean;
      Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array); Arena : in out Byte_Array;
      Block_Bytes : XZ_Block_Size; Status : out Status_Code; Max_Index_Bytes : Positive := 65_536;
      Options : XZ_Options := (others => <>); Tuning : XZ_Tuning := (others => <>);
      Check : XZ_Check := XZ_CRC32; Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Cancel : access function return Boolean := null; Filters : XZ_Filter_Array := [];
      Blocks_Per_Stream : Natural := 0;
      Checkpoint : access procedure (Point : XZ_Parallel_Checkpoint; Continue : in out Boolean) := null;
      Resume : XZ_Parallel_Checkpoint := (others => <>);
      Pause_At : Interfaces.Unsigned_64 := 0; Checkpoint_Data : access Byte_Array := null;
      Raw : Boolean := False);
   --  Decode concatenated streams. Prepare the pool first. Use XZ_Parallel_Size
   --  with the pool width. No allocation by the codec during transfer.
   --  Checkpoint runs after complete streams and at Pause_At inside a framed block.
   --  Clear Continue to return Cancelled. Raw mode uses independent dictionary groups without checkpoints.
   --  Resume counts are cumulative including earlier streams. Rewind any callback lookahead.
   --  @param Pool reusable worker pool
   --  @param Encoding True to encode, False to decode
   --  @param Read source callback that fills a prefix of each buffer
   --  @param Count bytes supplied by Read, zero at EOF
   --  @param Write synchronous receiver for output slices
   --  @param Arena caller-owned scratch buffer separate from input and output
   --  @param Block_Bytes maximum plain bytes per block
   --  @param Status Ok on success or the failure code
   --  @param Max_Index_Bytes maximum encoded index size in bytes per stream
   --  @param Options compression level and dictionary settings
   --  @param Tuning literal contexts, search strategy and automatic filter selection
   --  @param Check block integrity algorithm
   --  @param Max_Output_Bytes cumulative output byte limit
   --  @param Cancel optional predicate returning True to cancel
   --  @param Filters prefilters in encoding order
   --  @param Blocks_Per_Stream start another stream after this many blocks, zero for one stream
   --  @param Checkpoint ordered callback at boundaries and requested pauses
   --  @param Continue clear in the callback to stop delivery
   --  @param Resume previous checkpoint after repositioning both callbacks
   --  @param Pause_At absolute input position for an in-block pause
   --  @param Checkpoint_Data caller-owned storage for an unfinished block and index
   --  @param Raw raw LZMA2 framing without a container
   type XZ_Step_State is (Need_Input, Need_Output, Stream_Done, Step_Error);
   type XZ_Filter_State is limited private;
   type XZ_Decoder_Workspace is limited private;
   function XZ_Filter_Size
     (Encoding : Boolean; Block_Bytes : XZ_Block_Size; Max_Index_Bytes : Positive := 65_536;
      Options : XZ_Options := (others => <>); Tuning : XZ_Tuning := (others => <>);
      Raw : Boolean := False; Filtered : Boolean := False; Profile : XZ_Profile := (others => <>);
      Early_Output : Boolean := False; Preset_Bytes : Natural := 0)
      return Interfaces.Unsigned_64;
   --  Total arena capacity for the bounded push filter including pending output.
   --  @param Encoding True to encode, False to decode
   --  @param Block_Bytes maximum plain bytes per block
   --  @param Max_Index_Bytes maximum encoded index size in bytes per stream
   --  @param Options compression level and dictionary settings
   --  @param Tuning literal contexts, search strategy and automatic filter selection
   --  @param Raw raw LZMA2 framing without a container
   --  @param Filtered reserve scratch for explicit prefilters
   --  @param Profile XZ effort goal and adaptive settings
   --  @param Early_Output deliver provisional XZ chunks before the block check
   --  @return required step arena capacity in bytes
   --  @param Preset_Bytes raw LZMA2 dictionary length supplied on the first step
   procedure XZ_Filter_Start
     (State : in out XZ_Filter_State; Encoding : Boolean; Block_Bytes : XZ_Block_Size;
      Max_Index_Bytes : Positive := 65_536; Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Options : XZ_Options := (others => <>); Tuning : XZ_Tuning := (others => <>); Check : XZ_Check := XZ_CRC32;
      Raw : Boolean := False; Single_Stream : Boolean := False; Filters : XZ_Filter_Array := [];
      Profile : XZ_Profile := (others => <>); Padding_Bytes : Natural := 0; Early_Output : Boolean := False);
   --  Early_Output on XZ decoding delivers provisional chunks before the block
   --  check. Discard them on failure. Options.Dictionary_Log caps retained history.
   --  Start or reset. Supply the same disjoint arena on every step until done.
   --  Raw selects terminated LZMA2 with an external dictionary log. For XZ encoding
   --  Single_Stream shares an index. Include explicit filters in sizing with Filtered => True.
   --  @param State resumable codec state
   --  @param Encoding True to encode, False to decode
   --  @param Block_Bytes maximum plain bytes per block
   --  @param Max_Index_Bytes maximum encoded index size in bytes per stream
   --  @param Max_Output_Bytes cumulative output byte limit
   --  @param Max_Dictionary_Bytes maximum declared dictionary size in bytes
   --  @param Options compression level and dictionary settings
   --  @param Tuning literal contexts, search strategy and automatic filter selection
   --  @param Check block integrity algorithm
   --  @param Raw raw LZMA2 framing without a container
   --  @param Single_Stream share one XZ index across blocks
   --  @param Filters prefilters in encoding order
   --  @param Profile XZ effort goal and adaptive settings
   --  @param Padding_Bytes trailing stream padding in multiples of four
   --  @param Early_Output deliver provisional XZ chunks before the block check
   procedure XZ_Step
     (State : in out XZ_Filter_State; Input : Byte_Array; Output, Arena : in out Byte_Array;
      Consumed, Written : out Natural; Result : out XZ_Step_State; Status : out Status_Code;
      Finish : Boolean := False; End_Stream : Boolean := False; Preset : Byte_Array := []);
   --  End_Stream closes the current encoder stream and resets at Stream_Done.
   --  Repeat End_Stream while draining. Padding_Bytes must be divisible by four.
   --  Resubmit unconsumed input. Finish marks the final fragment. Drain pending
   --  output with further calls until Stream_Done. Restart after Step_Error.
   --  @param State resumable codec state
   --  @param Input source bytes
   --  @param Output caller-owned result buffer
   --  @param Arena caller-owned scratch buffer separate from input and output
   --  @param Consumed bytes taken from this input slice
   --  @param Written number of bytes written to the supplied buffer
   --  @param Result input, output or completion state after this step
   --  @param Status Ok on success or the failure code
   --  @param Finish mark the last input fragment and drain pending output
   --  @param End_Stream close the current XZ stream while keeping the encoder active
   --  @param Preset raw history on the first step only
   function XZ_Checkpoint_Size (State : XZ_Filter_State) return Interfaces.Unsigned_64;
   --  @param State resumable codec state
   --  @return snapshot capacity in bytes, zero when inactive
   procedure XZ_Save_State
     (State : XZ_Filter_State; Arena : Byte_Array; Snapshot : in out Byte_Array;
      Written : out Natural; Status : out Status_Code);
   --  @param State resumable codec state
   --  @param Arena caller-owned scratch buffer separate from input and output
   --  @param Snapshot destination for the trusted version 2 checkpoint
   --  @param Written number of bytes written to the supplied buffer
   --  @param Status Ok on success or the failure code
   procedure XZ_Restore_State
     (State : in out XZ_Filter_State; Arena : in out Byte_Array; Snapshot : Byte_Array;
      Consumed, Produced : out Interfaces.Unsigned_64; Status : out Status_Code);
   --  Version 2 uses little-endian fields. Save between steps and only restore trusted snapshots.
   --  Restore into a disjoint arena. Counts are cumulative byte positions.
   --  @param State resumable codec state
   --  @param Arena caller-owned scratch buffer separate from input and output
   --  @param Snapshot trusted version 2 checkpoint bytes
   --  @param Consumed cumulative input position at the checkpoint
   --  @param Produced cumulative output position at the checkpoint
   --  @param Status Ok on success or the failure code
   procedure XZ_Read_Checkpoint
     (Snapshot : Byte_Array; Read_At : not null XZ_Read_At; Offset : Interfaces.Unsigned_64;
      Output, Arena : in out Byte_Array; Status : out Status_Code);
   --  Resume a decoder and read at an absolute decoded offset. An early-output
   --  checkpoint can stop inside a block. Its bytes remain provisional.
   --  @param Snapshot trusted version 2 checkpoint bytes
   --  @param Read_At positional data source with zero-based compressed offsets
   --  @param Offset zero-based position in the decoded data
   --  @param Output decoded range to fill starting at Offset
   --  @param Arena caller-owned scratch buffer separate from input and output
   --  @param Status Ok on success or the failure code
   procedure XZ_Verified_Into
     (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array); Temporary, Arena : in out Byte_Array;
      Block_Bytes : XZ_Block_Size; Status : out Status_Code; Max_Index_Bytes : Positive := 65_536;
      Options : XZ_Options := (others => <>); Cancel : access function return Boolean := null);
   --  No codec allocations. Use XZ_Filter_Size for early decoding. Temporary holds the full verified result.
   --  @param Read source callback that fills a prefix of each buffer
   --  @param Count bytes supplied by Read, zero at EOF
   --  @param Write synchronous receiver for output slices
   --  @param Temporary caller storage for all decoded bytes
   --  @param Arena caller-owned scratch buffer separate from input and output
   --  @param Block_Bytes maximum plain bytes per block
   --  @param Status Ok on success or the failure code
   --  @param Max_Index_Bytes maximum encoded index size in bytes per stream
   --  @param Options compression level and dictionary settings
   --  @param Cancel optional predicate returning True to cancel
   procedure XZ_Verified_Stream
     (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array);
      Max_Temporary_Bytes : Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := 67_108_864;
      Max_Index_Bytes : Natural := 4_194_304; Cancel : access function return Boolean := null);
   --  Deliver only after all streams, indexes and checks pass. The temporary
   --  file contains at most Max_Temporary_Bytes of decoded data.
   --  @param Read source callback that fills a prefix of each buffer
   --  @param Count bytes supplied by Read, zero at EOF
   --  @param Write synchronous receiver for output slices
   --  @param Max_Temporary_Bytes decoded byte limit for temporary storage
   --  @param Status Ok on success or the failure code
   --  @param Max_Dictionary_Bytes maximum declared dictionary size in bytes
   --  @param Max_Index_Bytes maximum encoded index size in bytes per stream
   --  @param Cancel optional predicate returning True to cancel
   procedure XZ_Build_Checkpoints
     (Path, Directory : String; Spacing : Positive; Max_Output_Bytes, Max_Directory_Bytes : Interfaces.Unsigned_64;
      Status : out Status_Code; Dictionary_Log : Positive := 16; Max_Index_Bytes : Positive := 65_536;
      Cancel : access function return Boolean := null;
      Source_Read : XZ_Read_At := null; Source_Size : Interfaces.Unsigned_64 := 0;
      Directory_Write : access procedure (Data : Byte_Array) := null; Incremental : Boolean := False);
   --  Stage sparse snapshots every Spacing decoded bytes. Publish the
   --  directory file only after validation. Keep it private with its immutable source.
   --  Using the same file for source and directory returns Invalid_Header.
   --  @param Path XZ source file path
   --  @param Directory private checkpoint file path
   --  @param Spacing decoded bytes between checkpoints
   --  @param Max_Output_Bytes cumulative output byte limit
   --  @param Max_Directory_Bytes checkpoint file size limit
   --  @param Status Ok on success or the failure code
   --  @param Dictionary_Log base-two logarithm of the dictionary size in bytes
   --  @param Max_Index_Bytes maximum encoded index size in bytes per stream
   --  @param Cancel optional predicate returning True to cancel
   --  @param Source_Read optional random-access source callback
   --  @param Source_Size remote source length
   --  @param Directory_Write receiver for the validated directory
   --  @param Incremental store changes between periodic full snapshots
   type XZ_Checkpoint_Reader is limited private;
   --  Validate an immutable source once. Concurrent range reads share the last expanded snapshot.
   procedure XZ_Open_Checkpoints
     (Reader : in out XZ_Checkpoint_Reader; Path, Directory : String; Max_Memory_Bytes : Interfaces.Unsigned_64;
      Status : out Status_Code; Source_Read, Directory_Read : XZ_Read_At := null;
      Source_Size, Directory_Size : Interfaces.Unsigned_64 := 0; Cache : Boolean := True);
   --  Use empty paths for callback sources. Keep both objects stable until all readers finish.
   --  @param Reader reusable reader bound to immutable source and directory
   --  @param Path XZ source file path
   --  @param Directory private checkpoint file path
   --  @param Max_Memory_Bytes combined memory budget in bytes
   --  @param Status Ok on success or the failure code
   --  @param Source_Read optional random-access source callback
   --  @param Directory_Read optional directory callback
   --  @param Source_Size remote source length
   --  @param Directory_Size remote directory length
   --  @param Cache retain the last expanded snapshot if memory permits
   procedure XZ_Close_Checkpoints (Reader : in out XZ_Checkpoint_Reader);
   --  Wait for range calls to finish before closing or reopening.
   --  @param Reader reusable reader bound to immutable source and directory
   procedure XZ_Read_Saved_Range
     (Reader : in out XZ_Checkpoint_Reader; Offset : Interfaces.Unsigned_64;
      Output : in out Byte_Array; Status : out Status_Code);
   --  Read with a private decoder and a shared memory limit.
   --  @param Reader reusable reader bound to immutable source and directory
   --  @param Offset zero-based position in the decoded data
   --  @param Output caller-owned result buffer
   --  @param Status Ok on success or the failure code
   procedure XZ_Read_Saved_Range
     (Path, Directory : String; Offset : Interfaces.Unsigned_64; Output : in out Byte_Array;
      Max_Memory_Bytes : Interfaces.Unsigned_64; Status : out Status_Code);
   --  Jump to the nearest preceding checkpoint in a trusted directory.
   --  Verify the full source SHA-256 before inspecting the requested snapshot. Keep the source immutable.
   --  @param Path XZ source file path
   --  @param Directory private checkpoint file path
   --  @param Offset zero-based position in the decoded data
   --  @param Output caller-owned result buffer
   --  @param Max_Memory_Bytes combined memory budget in bytes
   --  @param Status Ok on success or the failure code
   procedure XZ_Decode_Step
     (State : in out XZ_Filter_State; Input : Byte_Array; Output : in out Byte_Array;
      Workspace : in out XZ_Decoder_Workspace; Consumed, Written : out Natural;
      Result : out XZ_Step_State; Status : out Status_Code; Finish : Boolean := False;
      Preset : Byte_Array := []);
   --  Reuse one growing allocation across independent decodes. Use one workspace per active decoder.
   --  @param State resumable codec state
   --  @param Input source bytes
   --  @param Output caller-owned result buffer
   --  @param Workspace reusable codec storage
   --  @param Consumed bytes taken from this input slice
   --  @param Written number of bytes written to the supplied buffer
   --  @param Result input, output or completion state after this step
   --  @param Status Ok on success or the failure code
   --  @param Finish mark the last input fragment and drain pending output
   --  @param Preset external initial history shared with the other endpoint
   type XZ_Reset_Policy is (Reset_Dictionary, Reset_Models, Reset_Models_And_Properties);
   type XZ_Session is limited private;
   function XZ_Usage (Session : XZ_Session) return XZ_Statistics;
   --  Includes the last finished operation. Peak_Buffer_Bytes measures retained
   --  input and history capacity, excluding temporary worker and model storage.
   --  @param Session push session and its owned resources
   --  @return cumulative session resource and transfer statistics
   procedure XZ_Start
     (Session : in out XZ_Session; Encoding : Boolean;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Block_Bytes : XZ_Block_Size := 65_536; Options : XZ_Options := (others => <>);
      Tuning : XZ_Tuning := (others => <>); Filters : XZ_Filter_Array := []; Check : XZ_Check := XZ_CRC32;
      Max_Index_Bytes : Positive := 4_194_304;
      Single_Stream : Boolean := False; Raw : Boolean := False; Store_Sizes : Boolean := False;
      Workers : Compression_Workers := 1; Profile : XZ_Profile := (others => <>);
      Raw_Reset : XZ_Reset_Policy := Reset_Dictionary; Spill_Threshold : Natural := 0;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Padding_Bytes : Natural := 0; Preset : Byte_Array := []; Observe : XZ_Block_Observer := null;
      Target_Rate : Interfaces.Unsigned_64 := 0; Trial_Budget : Interfaces.Unsigned_64 := 8_388_608;
      Trial_Interval : Positive := 16; Exhaustive : Boolean := False;
      Adaptive_Workers : Boolean := False);
   --  Single_Stream shares one final XZ index. Store_Sizes includes both
   --  optional sizes. Raw selects terminated LZMA2 without XZ framing.
   --  Block_Bytes limits XZ decoding and sets the encoder flush threshold.
   --  Preset applies to raw history only. Observe applies to framed encoding
   --  only and must remain callable until the session closes.
   --  Raw workers can encode with preset or retained history and decode independent resets.
   --  Use one worker for raw decoding with an external preset.
   --  Target_Rate enables periodic trials on framed input. Explicit tuning or filter changes stop them.
   --  @param Session push session and its owned resources
   --  @param Encoding True to encode, False to decode
   --  @param Max_Output_Bytes cumulative output byte limit
   --  @param Block_Bytes maximum plain bytes per block
   --  @param Options compression level and dictionary settings
   --  @param Tuning literal contexts, search strategy and automatic filter selection
   --  @param Filters prefilters in encoding order
   --  @param Check block integrity algorithm
   --  @param Max_Index_Bytes maximum encoded index size in bytes per stream
   --  @param Single_Stream share one XZ index across blocks
   --  @param Raw raw LZMA2 framing without a container
   --  @param Store_Sizes include both optional sizes in each XZ block header
   --  @param Workers worker count for independent blocks
   --  @param Profile XZ effort goal and adaptive settings
   --  @param Raw_Reset history and model reset policy for raw encoding
   --  @param Spill_Threshold index record bytes to buffer before spilling, zero to disable
   --  @param Max_Dictionary_Bytes maximum declared dictionary size in bytes
   --  @param Padding_Bytes trailing stream padding in multiples of four
   --  @param Preset initial history for raw LZMA2 only
   --  @param Observe optional ordered XZ block statistics callback
   --  @param Target_Rate bytes per second for automatic retuning, zero disables it
   --  @param Trial_Budget maximum trial scratch and output bytes
   --  @param Trial_Interval blocks between automatic trials
   --  @param Exhaustive try every supported chain of zero to three filter kinds
   --  @param Adaptive_Workers adjust the active batch width to approach Target_Rate
   function XZ_Active_Workers (Session : XZ_Session) return Compression_Workers;
   --  @param Session active push session
   --  @return current batch width, bounded by the initial worker count

   procedure XZ_Set_Tuning
     (Session : in out XZ_Session; Options : XZ_Options; Tuning : XZ_Tuning;
      Profile : XZ_Profile := (others => <>));
   --  Change settings between XZ encoder blocks. Queued work keeps its original settings.
   --  @param Session push session and its owned resources
   --  @param Options compression level and dictionary settings
   --  @param Tuning literal contexts, search strategy and automatic filter selection
   --  @param Profile XZ effort goal and adaptive settings
   procedure XZ_Set_Filters (Session : in out XZ_Session; Filters : XZ_Filter_Array);
   --  Change the next block's chain at an encoder block boundary.
   --  @param Session push session and its owned resources
   --  @param Filters prefilters in encoding order
   procedure XZ_Update
     (Session : in out XZ_Session; Input : Byte_Array; Write : not null access procedure (Data : Byte_Array);
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null);
   --  Consume a fragment. XZ output is verified per block. Raw output is
   --  delivered per chunk. A cancelled call closes the session and raises Zlib_Error.
   --  @param Session push session and its owned resources
   --  @param Input source bytes
   --  @param Write synchronous receiver for output slices
   --  @param Progress optional cumulative progress callback returning False to cancel
   procedure XZ_Flush (Session : in out XZ_Session; Write : not null access procedure (Data : Byte_Array);
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null);
   --  Finish a pending encoder block. Incomplete decoder input stays buffered.
   --  @param Session push session and its owned resources
   --  @param Write synchronous receiver for output slices
   --  @param Progress optional cumulative progress callback returning False to cancel
   procedure XZ_End_Stream
     (Session : in out XZ_Session; Write : not null access procedure (Data : Byte_Array));
   --  Complete the current XZ stream. Further updates start a new one.
   --  @param Session push session and its owned resources
   --  @param Write synchronous receiver for output slices
   procedure XZ_Finish (Session : in out XZ_Session; Write : not null access procedure (Data : Byte_Array);
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null);
   --  Emit remaining input or verify the final trailer. Close the session.
   --  @param Session push session and its owned resources
   --  @param Write synchronous receiver for output slices
   --  @param Progress optional cumulative progress callback returning False to cancel
   procedure XZ_Close (Session : in out XZ_Session);
   --  Release state without completing the stream. Safe to repeat.
   --  @param Session push session and its owned resources

   type XZ_Workspace is limited private;
   --  Reusable match tables, allocated on first use and released automatically.
   --  Use a separate workspace for each concurrent operation.
   procedure XZ_Optimize
     (Sample : Byte_Array; Target_Bytes_Per_Second, Budget : Interfaces.Unsigned_64;
      Options : out XZ_Options; Tuning : out XZ_Tuning; Chain : out XZ_Block_Metadata;
      Measured_Rate : out Interfaces.Unsigned_64; Status : out Status_Code; Exhaustive : Boolean := False);
   --  Measure trial encodes on up to 64 KiB. Prefer the smallest meeting the target, otherwise the fastest.
   --  @param Sample bytes used to estimate compressibility
   --  @param Target_Bytes_Per_Second preferred minimum measured throughput
   --  @param Budget available workspace bytes
   --  @param Options compression level and dictionary settings
   --  @param Tuning literal contexts, search strategy and automatic filter selection
   --  @param Chain selected filters and dictionary
   --  @param Measured_Rate observed bytes per second for the selected trial
   --  @param Status Ok on success or the failure code
   --  @param Exhaustive try every supported chain of zero to three filter kinds

   function XZ_Last_Block (Workspace : XZ_Workspace) return XZ_Block_Statistics;
   --  Read after a successful workspace encode. Ratio is framed bytes per input byte, zero for empty input.
   --  @param Workspace reusable codec storage
   --  @return statistics of the last encoded block
   procedure XZ_Analyze_Block
     (Input : Byte_Array; Stats : out XZ_Block_Statistics; Status : out Status_Code;
      Options : XZ_Options := (others => <>); Filters : XZ_Filter_Array := [];
      Check : XZ_Check := XZ_CRC32; Tuning : XZ_Tuning := (others => <>);
      Profile : XZ_Profile := (others => <>));
   --  Encode twice to measure filter savings. Only this call populates Unfiltered_Bytes.
   --  @param Input source bytes
   --  @param Stats encoding counts and filter comparison
   --  @param Status Ok on success or the failure code
   --  @param Options compression level and dictionary settings
   --  @param Filters prefilters in encoding order
   --  @param Check block integrity algorithm
   --  @param Tuning literal contexts, search strategy and automatic filter selection
   --  @param Profile XZ effort goal and adaptive settings

   function XZ_LZMA2
     (Input : Byte_Array; Workspace : in out XZ_Workspace; Status : out Status_Code;
      Options : XZ_Options := (others => <>); Filters : XZ_Filter_Array := [];
      Check : XZ_Check := XZ_CRC32; Tuning : XZ_Tuning := (others => <>);
      Store_Sizes : Boolean := False;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null; Profile : XZ_Profile := (others => <>);
      Workers : Compression_Workers := 1) return Byte_Array;
   --  Encode one XZ block with reusable match tables. Each call resets the history.
   --  @param Input uncompressed bytes
   --  @param Workspace caller-owned reusable storage
   --  @param Status Ok on success or the failure code
   --  @param Tuning literal contexts, search strategy and automatic filter selection
   --  @param Options search effort and dictionary size
   --  @param Filters up to three prefilters in encoding order
   --  @param Check block integrity algorithm
   --  @return encoded bytes on success or an empty array on failure
   --  @param Store_Sizes include both optional sizes in each XZ block header
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @param Profile XZ effort goal and adaptive settings
   --  @param Workers parallel chunks sharing one block

   function XZ_LZMA2
     (Input : Byte_Array; Filters : XZ_Filter_Array; Check : XZ_Check; Status : out Status_Code;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array;
   --  Apply up to three prefilters before LZMA2. Branch offsets default to zero.
   --  Delta uses Distance and requires a zero Start_Offset. Branch start
   --  offsets must align to the instruction size (Thumb and RISC-V 2, IA64 16, x86 1,
   --  other supported architectures 4). Misalignment returns Unsupported_Method.
   --  @param Input source bytes
   --  @param Filters prefilters in encoding order
   --  @param Check block integrity algorithm
   --  @param Status Ok on success or the failure code
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @return encoded bytes on success or an empty array on failure

   function XZ_LZMA2
     (Input : Byte_Array; Check : XZ_Check; Status : out Status_Code;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array;
   --  Write an XZ stream with the selected block integrity check.
   --  @param Input source bytes
   --  @param Check block integrity algorithm
   --  @param Status Ok on success or the failure code
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @return encoded bytes on success or an empty array on failure

   function XZ_LZMA2
     (Input : Byte_Array; Status : out Status_Code;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null) return Byte_Array;
   --  Encode bytes as a single-stream, single-block XZ file with one LZMA2
   --  filter and CRC32 stream check. This is the fixture/public counterpart
   --  to XZ's supported native decode subset.
   --  @param Input uncompressed bytes
   --  @param Status set to Ok on success or a deterministic failure code
   --  @param Progress optional cumulative progress callback returning False to cancel
   --  @return XZ stream when Status is Ok; otherwise empty array

   function Deflate_Raw_Bound (Input_Length : Natural) return Natural
     with SPARK_Mode => On;
   --  Return a conservative upper bound for raw Deflate output produced by
   --  this package's Deflate_Raw APIs for an input of Input_Length bytes. The
   --  value covers Deflate blocks only and saturates at Natural'Last if the
   --  arithmetic would overflow.
   --  @param Input_Length number of uncompressed input bytes
   --  @return conservative raw Deflate output size bound

   function Deflate_Raw
     (Input : Byte_Array; Level : Compression_Level; Status : out Status_Code)
      return Byte_Array;
   --  Encode bytes as raw Deflate using broad compression Level. Level 0
   --  emits stored-compatible raw Deflate, level 1 emits fixed-Huffman raw
   --  Deflate, levels 2 .. 3 use greedy raw Auto, levels 4 .. 7 use
   --  conservative lazy raw Auto, and levels 8 .. 9 use bounded-optimal raw
   --  Auto.
   --  @param Input uncompressed bytes
   --  @param Level broad compression-effort policy
   --  @param Status set to Ok or a deterministic failure code
   --  @return raw Deflate stream when Status is Ok; otherwise empty array
   procedure Deflate_Raw_File
     (Input_Path  : String;
      Output_Path : String;
      Level       : Compression_Level;
      Status      : out Status_Code);
   --  Encode a file as raw Deflate output using broad compression Level.
   --  Encoding streams through the corresponding *_Streaming helper, so the
   --  file size is not bounded by the calling task's stack; the emitted bytes
   --  are unchanged.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives raw Deflate output
   --  @param Level broad compression-effort policy
   --  @param Status set to Ok, file error, or Unsupported_Method

   procedure Deflate_Raw_File
     (Input_Path  : String;
      Output_Path : String;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code);
   --  Encode a file as raw Deflate Stored, Fixed, Dynamic, or Auto output.
   --  Encoding streams through the corresponding *_Streaming helper, so the
   --  file size is not bounded by the calling task's stack; the emitted bytes
   --  are unchanged.
   --  Compression failures are reported through Status and do not write output.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives raw Deflate output
   --  @param Mode Stored, Fixed, Dynamic, or Auto for raw output
   --  @param Status set to Ok, file error, or Unsupported_Method

   procedure Inflate_File_Streaming
     (Input_Path  : String;
      Output_Path : String;
      Header      : Header_Type := Zlib_Header;
      Status      : out Status_Code);
   --  Decode a compressed file through the streaming inflate API using
   --  bounded internal buffers. Header selects zlib, gzip, or raw Deflate.
   --  Inflate_File delegates here, so it is bounded the same way; this entry
   --  point remains the one that names its wrapper explicitly. Use
   --  Inflate_File_With_Dictionary_Streaming for zlib streams that require the
   --  preset-dictionary FDICT mechanism.
   --  @param Input_Path path to the compressed input file
   --  @param Output_Path path that receives inflated bytes
   --  @param Header wrapper/header mode to decode
   --  @param Status set to Ok or a deterministic failure code
   procedure Inflate_File_With_Dictionary_Streaming
     (Input_Path  : String;
      Output_Path : String;
      Dictionary  : Byte_Array;
      Status      : out Status_Code);
   --  Decode a zlib-wrapped compressed file through the streaming inflate API
   --  with an explicit preset dictionary. The helper is zlib-header-only;
   --  gzip and raw Deflate do not use the zlib FDICT wrapper mechanism.
   --  @param Input_Path path to the zlib stream requiring a preset dictionary
   --  @param Output_Path path that receives inflated bytes
   --  @param Dictionary preset dictionary bytes supplied by the caller
   --  @param Status set to Ok or a deterministic failure code
   procedure Inflate_Raw_File_Streaming
     (Input_Path : String; Output_Path : String; Status : out Status_Code);
   --  Decode a raw Deflate file through Inflate_File_Streaming with
   --  Header => Raw_Deflate, preserving bounded-memory behavior.
   --  @param Input_Path path to the raw Deflate input file
   --  @param Output_Path path that receives inflated bytes
   --  @param Status set to Ok or a deterministic failure code
   procedure Deflate_File_Streaming
     (Input_Path  : String;
      Output_Path : String;
      Header      : Header_Type := Zlib_Header;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code);
   --  Encode a file through the streaming compression API using bounded
   --  internal buffers. Header selects zlib, gzip, or raw Deflate output.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives compressed output
   --  @param Header wrapper/header mode to emit
   --  @param Mode compression mode or Auto policy
   --  @param Status set to Ok or a deterministic failure code
   procedure Deflate_File_With_Dictionary_Streaming
     (Input_Path  : String;
      Output_Path : String;
      Dictionary  : Byte_Array;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code);
   --  Encode a file as a zlib-wrapped Deflate stream with the FDICT preset
   --  dictionary mechanism through the streaming compression API.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives zlib-wrapped compressed output
   --  @param Dictionary preset bytes whose last 32 KiB seed the compression history
   --  @param Mode compression mode or Auto policy
   --  @param Status set to Ok or a deterministic failure code
   procedure GZip_File_Streaming
     (Input_Path  : String;
      Output_Path : String;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code);
   --  Encode a file as gzip through Deflate_File_Streaming.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives the gzip stream
   --  @param Mode compression mode or Auto policy
   --  @param Status set to Ok or a deterministic failure code
   procedure Deflate_Raw_File_Streaming
     (Input_Path  : String;
      Output_Path : String;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code);
   --  Encode a file as raw Deflate through Deflate_File_Streaming.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives raw Deflate output
   --  @param Mode compression mode or Auto policy
   --  @param Status set to Ok or a deterministic failure code

   procedure Deflate_Raw_File_Size
     (Input_Path      : String;
      Mode            : Compression_Mode := Auto;
      Compressed_Size : out Interfaces.Unsigned_64;
      Status          : out Status_Code);
   --  Encode a file as raw Deflate and report the exact byte count without
   --  writing the compressed bytes. This is intended for container metadata
   --  planning when a format needs sizes before payload emission.
   --  @param Input_Path path to the uncompressed input file
   --  @param Mode Stored, Fixed, Dynamic, or Auto for raw output
   --  @param Compressed_Size exact raw Deflate byte count when Ok
   --  @param Status set to Ok, Input_File_Error, or deterministic compression failure

   function Stored_Raw_Deflate_Size
     (Uncompressed_Size : Interfaces.Unsigned_64;
      Compressed_Size   : out Interfaces.Unsigned_64) return Boolean;
   --  Predict the exact byte count emitted by
   --  Deflate_Raw_Stored_File_To_Stream for an input of Uncompressed_Size
   --  bytes. The result includes Deflate stored-block headers only; there is
   --  no zlib or gzip wrapper.
   --  @param Uncompressed_Size uncompressed input byte count
   --  @param Compressed_Size exact raw stored-Deflate byte count when True
   --  @return False if the size cannot be represented

   procedure Deflate_Raw_File_To_Stream
     (Input_Path      : String;
      Output          : in out Ada.Streams.Stream_IO.File_Type;
      Mode            : Compression_Mode := Auto;
      Compressed_Size : out Interfaces.Unsigned_64;
      Status          : out Status_Code);
   --  Encode a file as raw Deflate into an already-open stream. This helper
   --  is intended for container formats such as ZIP that own the surrounding
   --  file layout and need the exact emitted payload size.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output open output stream that receives raw Deflate bytes
   --  @param Mode Stored, Fixed, Dynamic, or Auto for raw output
   --  @param Compressed_Size number of raw Deflate bytes written when Ok
   --  @param Status set to Ok, Input_File_Error, Output_File_Error, or a
   --  deterministic compression failure code

   procedure Deflate_Raw_Stored_File_To_Stream
     (Input_Path       : String;
      Output           : in out Ada.Streams.Stream_IO.File_Type;
      Compressed_Size  : out Interfaces.Unsigned_64;
      Status           : out Status_Code);
   --  Encode a file as raw stored Deflate into an already-open stream. This
   --  helper is intended for container formats such as ZIP that own the
   --  surrounding file layout and need the exact emitted payload size.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output open output stream that receives raw Deflate bytes
   --  @param Compressed_Size number of raw Deflate bytes written when Ok
   --  @param Status set to Ok, Input_File_Error, Output_File_Error, or a
   --  deterministic compression failure code

   type Archive_Limits is record
      Max_Input_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Entries : Natural := Natural'Last;
      Max_Metadata_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Entry_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Temporary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
   end record;
   --  Operation limits for ZIP, 7z, CAB and RAR. Metadata counts name and metadata
   --  string bytes. Memory limits include codec and worker reservations.
   --  Max_Temporary_Bytes limits intermediate writer and extraction spools.
   --  The pending output file uses the separate entry and output budgets.

   type ZIP_Method is
     (ZIP_Store, ZIP_Deflate, ZIP_BZip2, ZIP_LZMA, ZIP_Zstandard, ZIP_PPMd,
      ZIP_Shrink, ZIP_Reduce_1, ZIP_Reduce_2, ZIP_Reduce_3, ZIP_Reduce_4,
      ZIP_Implode, ZIP_Deflate64, ZIP_XZ, ZIP_Zstandard_Legacy);
   --  ZIP_Zstandard_Legacy selects the deprecated method number 20 for older readers.
   --  The four Reduce variants select factors 1 through 4. Implode uses two trees.
   type ZIP_Method_Array is array (Positive range <>) of ZIP_Method;
   --  Methods 0, 8, 12, 14, 93 and 98. Deflate uses the Auto policy.

   function ZIP
     (Input : Byte_Array; Entry_Name : String; Method : ZIP_Method; Status : out Status_Code;
      Password : String := "") return Byte_Array;
   --  Write one ZIP32 member with an explicit compression method.
   --  A nonempty Password encrypts each file with WinZip AES-256 (AE-2).
   --  @param Password password bytes, or empty for unencrypted output
   --  @param Input source bytes
   --  @param Entry_Name safe relative path inside the archive
   --  @param Method compression method for the file
   --  @param Status Ok on success or the failure code
   --  @return encoded bytes on success or an empty array on failure

   procedure ZIP_File
     (Input_Path, Output_Path, Entry_Name : String; Method : ZIP_Method; Status : out Status_Code;
      Password : String := "");
   --  Archive one file with an explicit compression method.
   --  A nonempty Password encrypts each file with WinZip AES-256 (AE-2).
   --  @param Password password bytes, or empty for unencrypted output
   --  @param Input_Path file to read
   --  @param Output_Path destination file replaced on successful completion
   --  @param Entry_Name safe relative path inside the archive
   --  @param Method compression method for the file
   --  @param Status Ok on success or the failure code

   procedure ZIP_Files
     (Input_Paths : Text_Array; Output_Path : String; Entry_Names : Text_Array;
      Status : out Status_Code; Methods : ZIP_Method_Array;
      Force_ZIP64 : Boolean := False; Directory_Names : Text_Array := [];
      Workers : Compression_Workers := 1; Limits : Archive_Limits := (others => <>);
      Cancel : access function return Boolean := null;
      Password : String := ""; Preserve_POSIX : Boolean := False);
   --  Preserve_POSIX adds Linux ownership, user xattrs, ACLs and hard-link groups.
   --  Methods correspond positionally to the files. Directories always use Stored.
   --  Up to Workers members are prepared in parallel and published in input order.
   --  Each worker spools its encoded payload beside the staged archive.
   --  A nonempty Password encrypts each file with WinZip AES-256 (AE-2).
   --  @param Password password bytes, or empty for unencrypted output
   --  @param Input_Paths files to read in archive order
   --  @param Output_Path destination file replaced on successful completion
   --  @param Entry_Names safe archive names corresponding to Input_Paths
   --  @param Status Ok on success or the failure code
   --  @param Methods compression method for each input path
   --  @param Force_ZIP64 emit ZIP64 records even for small archives
   --  @param Directory_Names additional directory entries stored without compression
   --  @param Workers maximum concurrent jobs, one for serial processing
   --  @param Limits operation quotas, including scratch and worker reservations
   --  @param Cancel optional cancellation predicate
   --  @param Preserve_POSIX store Linux numeric ownership, user xattrs, ACLs and hard-link groups

   function ZIP
     (Input      : Byte_Array;
      Entry_Name : String;
      Mode       : Compression_Mode := Auto;
      Status     : out Status_Code) return Byte_Array;
   --  Encode bytes as a single-entry ZIP32 archive using method 0 Stored or
   --  method 8 Deflate. Entry_Name must be a safe relative ZIP path: non-empty,
   --  no NUL, no absolute path, no "." or ".." segment, no backslash, and no
   --  drive-style colon. The archive uses deterministic zero DOS timestamps.
   --  @param Input uncompressed entry bytes
   --  @param Entry_Name safe relative ZIP entry name
   --  @param Mode Stored, Fixed, Dynamic, or Auto compression policy
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return complete ZIP archive when Status is Ok; otherwise an empty array

   procedure ZIP_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Mode        : Compression_Mode := Auto;
      Status      : out Status_Code);
   --  Encode one input file as a single-entry ZIP32 archive.
   --  @param Input_Path path to the uncompressed input file
   --  @param Output_Path path that receives the ZIP archive
   --  @param Entry_Name safe relative ZIP entry name
   --  @param Mode Stored, Fixed, Dynamic, or Auto compression policy
   --  @param Status set to Ok, file error, or deterministic compression failure

   procedure ZIP_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Mode        : Compression_Mode := Auto;
      Force_ZIP64 : Boolean := False;
      Status      : out Status_Code);
   --  Encode several files as one ZIP archive. Input_Paths and
   --  Entry_Names are parallel arrays and must have the same nonzero length.
   --  Entry names must be safe relative ZIP paths with distinct destinations.
   --  A file cannot be a parent of another entry. The archive
   --  uses method 0 Stored or method 8 Deflate. File-based ZIP and 7z writers
   --  preserve available source modification times and Unix permissions.
   --  Symbolic links store the target text without reading the referent.
   --  When Force_ZIP64 is True, ZIP64 local/central extra fields
   --  plus ZIP64 end-of-central-directory records are emitted even for small
   --  test archives; otherwise ZIP32 records are emitted while values fit the
   --  public in-memory/file-size limits of this implementation.
   --  @param Input_Paths source files to archive
   --  @param Output_Path path that receives the ZIP archive
   --  @param Entry_Names safe relative ZIP entry names
   --  @param Mode Stored, Fixed, Dynamic, or Auto compression policy
   --  @param Force_ZIP64 force ZIP64 metadata emission
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure ZIP_Files
     (Input_Paths     : Text_Array;
      Output_Path     : String;
      Entry_Names     : Text_Array;
      Directory_Names : Text_Array;
      Mode            : Compression_Mode := Auto;
      Force_ZIP64     : Boolean := False;
      Status          : out Status_Code);
   --  Encode several files and directories as one ZIP archive.
   --  As the overload above, plus one member per Directory_Names element,
   --  written after the files: a zero-length Stored member named with a
   --  trailing "/" (give the name without it), the UTF-8 name flag (bit 11)
   --  set, and the DOS directory attribute (16#10#) in its central record's
   --  external attributes. Directory names must be safe relative ZIP paths,
   --  distinct from each other and from every entry name. Input_Paths may be
   --  empty when Directory_Names is not, giving a directories-only archive.
   --  @param Input_Paths source files to archive
   --  @param Output_Path path that receives the ZIP archive
   --  @param Entry_Names safe relative ZIP entry names, parallel to Input_Paths
   --  @param Directory_Names safe relative directory names, without the "/"
   --  @param Mode Stored, Fixed, Dynamic, or Auto compression policy for files
   --  @param Force_ZIP64 force ZIP64 metadata emission
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   ----------------------------------------------------------------------------
   --  Archive catalog and ZIP extraction
   ----------------------------------------------------------------------------

   type Archive_Entry is record
      Name              : Ada.Strings.Unbounded.Unbounded_String;
      Is_Directory      : Boolean := False;
      Compression       : Interfaces.Unsigned_16 := 0;
      Uncompressed_Size : Interfaces.Unsigned_64 := 0;
      Compressed_Size   : Interfaces.Unsigned_64 := 0;
      CRC_32            : Interfaces.Unsigned_32 := 0;
      Metadata          : Ada.Strings.Unbounded.Unbounded_String;
   end record;
   --  One catalogued archive member, shared by the ZIP and 7z listing APIs.
   --  Compression is the raw ZIP method id (0 Stored, 8 Deflate, ...) for ZIP
   --  entries and 0 for 7z entries (whose coder is folder-level, not per file).
   --  Metadata carries format-specific fields the core record has no column for
   --  (owner, mode, timestamps, a header offset, ...) as a ";"-separated
   --  "key=value" string. ZIP and 7z use decimal mtime (Unix seconds),
   --  ticks (additional 100 ns units), mode (low nine Unix permission bits),
   --  readonly (1 for read-only) and link (1 for a symbolic link).
   --  Optional numeric uid and gid accompany a hexadecimal posix record.
   --  Missing fields are omitted.

   type Archive_Entry_Array is array (Positive range <>) of Archive_Entry;
   --  A catalogue of archive members, in stored order.

   function List_ZIP_Entries
     (Archive_Image : Byte_Array;
      Status        : out Status_Code) return Archive_Entry_Array;
   --  Empty ZIP archives yield an empty catalogue with status Ok.
   --  Catalogue every member of a ZIP archive from its central directory
   --  (ZIP32 and ZIP64), without decompressing payloads. Listing and
   --  extraction account for a prefix before the first local record.
   --  The end record and its declared comment must end at the input boundary.
   --  @param Archive_Image complete ZIP archive image
   --  @param Status Ok on success, otherwise a deterministic failure code
   --  @return one Archive_Entry per central-directory record when Status is Ok

   function List_Seven_Zip_Entries
     (Archive_Image : Byte_Array;
      Status        : out Status_Code) return Archive_Entry_Array;
   --  Validate both header CRCs and catalogue every member of a .7z archive.
   --  A valid empty 7z yields an empty catalogue with status Ok. Directory
   --  extraction of an empty ZIP or 7z succeeds without writing files.
   --  Supply 7z passwords as UTF-8 for both header and payload encryption.
   --  Return names as UTF-8 strings. Encoded headers can span multiple
   --  folders and supported coder chains. Stream counts must match the files
   --  with data. Recover each file's name, directory flag,
   --  uncompressed size and CRC32. This includes external folder and name streams,
   --  partial CRC masks and inherited folder checksums. Use List_Archive_Entries with Password for
   --  encrypted 7z headers. Compression is left 0 (7z coders are folder-level,
   --  not per file).
   --  @param Archive_Image complete .7z archive image
   --  @param Status Ok on success, otherwise a deterministic failure code
   --  @return one Archive_Entry per file when Status is Ok

   function Discover_Archive_Volumes
     (First_Path : String; Status : out Status_Code; Max_Volumes : Positive := 65_536) return Text_Array;
   --  Find numbered siblings or match .cab siblings by set ID and cabinet index.
   --  For split ZIP the final .zip path can also be supplied. No archive names are trusted.
   --  @param First_Path existing first part or final .zip
   --  @param Status Ok on success, Input_File_Error for a missing required file
   --  @param Max_Volumes maximum number of paths to return
   --  @return paths in disk order, empty on failure

   procedure Split_ZIP_File
     (Archive_Path, Output_Path : String; Volume_Size : Positive; Status : out Status_Code);
   --  Split a single ZIP or ZIP64 file into sibling .z01, .z02, ... and .zip files.
   --  Existing outputs are refused. Retain catalogue order, prefixes and ZIP64
   --  extensible data. A split executable is a set of archive disks.
   --  @param Archive_Path existing single-volume ZIP
   --  @param Output_Path new final file with .zip suffix
   --  @param Volume_Size maximum part size in bytes. Each header and the end records must fit.
   --  @param Status result of the operation

   function List_ZIP_File_Entries
     (Volume_Paths : Text_Array; Status : out Status_Code) return Archive_Entry_Array;
   --  Read the central directory across ordered split or byte-segmented ZIP files.
   --  The reader uses a bounded record window. The returned list holds all entries.
   --  @param Volume_Paths all disks from first to last
   --  @param Status result of the operation
   --  @return the catalogue, empty on failure

   procedure Extract_ZIP_File_Entry_To_File
     (Volume_Paths : Text_Array; Entry_Name, Output_Path : String; Status : out Status_Code;
      Password : String := "");
   --  Stream one member across disk boundaries.
   --  @param Volume_Paths all disks from first to last
   --  @param Entry_Name central directory name
   --  @param Output_Path destination file
   --  @param Status result of the operation
   --  @param Password optional decryption password

   procedure Extract_ZIP_File_To_Directory
     (Volume_Paths : Text_Array; Destination_Dir : String; Status : out Status_Code;
      Password : String := ""; Limits : Archive_Limits := (others => <>));
   --  Extract a complete split ZIP using the usual path and resource checks.
   --  @param Volume_Paths all disks from first to last
   --  @param Destination_Dir output directory
   --  @param Status result of the operation
   --  @param Password optional decryption password
   --  @param Limits archive and workspace budgets

   function List_CAB_Entries
     (Volume_Paths : Text_Array;
      Status        : out Status_Code; Limits : Archive_Limits := (others => <>)) return Archive_Entry_Array;
   --  Supply the complete ordered cabinet set. Embedded volume names are never opened.
   --  @param Volume_Paths paths in cabinet order
   --  @param Limits archive and workspace budgets
   --  @param Status Ok on success or the failure code
   --  @return combined catalogue

   function List_CAB_Entries
     (Archive_Image : Byte_Array;
      Status        : out Status_Code) return Archive_Entry_Array;
   --  Catalogue every member of a Microsoft Cabinet (.cab / MSCF) archive,
   --  without decompressing payloads. Store, MSZIP, Quantum and LZX folders can
   --  span multiple blocks. For split cabinets use Volume_Paths.
   --  Compression is 0 for Store, 8 for MSZIP, 2 for Quantum and 3 for LZX.
   --  The per-file CRC32 is left 0 (a cabinet checksums each
   --  data block, not each file).
   --  @param Archive_Image complete .cab archive image
   --  @param Status Ok on success, otherwise a deterministic failure code
   --  @return one Archive_Entry per file when Status is Ok

   procedure Restore_POSIX_Attributes
     (Destination_Dir : String; Entries : Archive_Entry_Array; Status : out Status_Code);
   --  On Linux only, apply trusted ownership, POSIX ACLs, user extended
   --  attributes and hard links after extracting the same archive into a
   --  private directory. Use the complete catalogue from List_Archive_Entries
   --  or List_Archive_File_Entries. Ordinary extraction never applies these.
   --  @param Destination_Dir directory containing the verified files
   --  @param Entries trusted archive listing for that directory
   --  @param Status Ok, Unsupported_Method, Invalid_Header or a resource or output failure

   function List_Archive_Entries
     (Archive_Image : Byte_Array;
      Password      : String;
      Status        : out Status_Code) return Archive_Entry_Array;
   --  Auto-detect ZIP or 7z, including archives with a prepended stub.
   --  Catalogue every member without
   --  decompressing payloads. Password is used only to decode 7z encrypted
   --  headers; pass "" when not needed.
   --  @param Archive_Image complete ZIP or .7z archive image
   --  @param Password archive password, or "" if not needed
   --  @param Status Ok on success, otherwise a deterministic failure code
   --  @return one Archive_Entry per member when Status is Ok

   procedure Extract_Archive_File_Entry_To_File
     (Archive_Path : String;
      Entry_Name   : String;
      Output_Path  : String;
      Password     : String;
      Status       : out Status_Code);
   --  Write one named member of an archive file to Output_Path.
   --  Restore available timestamps and permissions on a best-effort basis.
   --  Relative symbolic link targets must stay under the output parent.
   --
   --  ZIP extraction reads the central directory and the selected member.
   --  Supported ZIP methods stream to a staged file. Encrypted members
   --  use a temporary compressed stream. AES is verified before decoding.
   --
   --  Native 7z extraction reads the header and selected folder. It spools
   --  the decoded folder beside the destination, then verifies and publishes
   --  the selected member. Complex graphs spool intermediate streams.
   --
   --  An encrypted member is decrypted with Password whatever its compression
   --  method, and costs that member rather than the archive. A wrong password
   --  is reported as Invalid_Checksum. Password is used for 7z and for encrypted ZIP
   --  members; pass "" when not needed.
   --
   --  The member is written to a temporary beside Output_Path
   --  (Output_Path & ".zlib-partial-<n>", created exclusively) and renamed
   --  over Output_Path only once complete and verified, replacing any file
   --  there. A call that fails leaves no partly written output and no
   --  temporary, and a file already at Output_Path is left intact. A file
   --  system refusal -- the temporary cannot be created, written or closed, or
   --  cannot be renamed over Output_Path (a directory, an unwritable folder) --
   --  is Output_File_Error, never an archive fault. A ZIP whose central
   --  directory breaks off before reaching Entry_Name (with or without a
   --  password) is Invalid_Header; Unsupported_Method means a sound directory
   --  has no such member.
   --  @param Archive_Path path to a .zip or .7z file
   --  @param Entry_Name archive entry name to extract
   --  @param Output_Path file that receives the decoded member
   --  @param Password archive password, or "" if not needed
   --  @param Status Ok on success, otherwise a deterministic failure code

   function List_Archive_File_Entries
     (Archive_Path : String;
      Password     : String;
      Status       : out Status_Code) return Archive_Entry_Array;
   --  Catalogue every member of an archive file without decompressing
   --  payloads.
   --
   --  A ZIP is catalogued from its central directory alone, and a .7z from its
   --  signature and next headers plus any encoded or external metadata streams.
   --  Both 7z header CRCs are verified. Password is used for encrypted 7z
   --  metadata. Pass "" when not needed.
   --  @param Archive_Path path to a .zip or .7z file
   --  @param Password archive password, or "" if not needed
   --  @param Status Ok on success, otherwise a deterministic failure code
   --  @return one Archive_Entry per member when Status is Ok

   procedure Count_ZIP_File_Entries
     (Archive_Path : String;
      Count        : out Natural;
      Capped       : out Boolean;
      Status       : out Status_Code);
   --  The number of members a ZIP archive file states, read from its end of
   --  central directory record (the ZIP64 record when the archive has one)
   --  using the file tail and ZIP64 locator. A displaced ZIP64 record can
   --  require scanning backwards through the extensible data in bounded chunks.
   --
   --  The last end record whose comment fits the file and whose central
   --  directory lies before it is the archive's: a "PK 5 6" in a comment or
   --  in member data, or a stored inner archive's record, is passed over. A
   --  ZIP64 record moved by data in front of the archive (a self-extracting
   --  stub) is found right before its locator. A count above Natural'Last is
   --  saturated and reported through Capped.
   --  @param Archive_Path path to the ZIP file (.zip, .docx, .jar, ...)
   --  @param Count the stated member count when Status is Ok, otherwise 0
   --  @param Capped True when the stated count did not fit Natural
   --  @param Status Ok when an end record was found; Invalid_Header when there
   --    is none (truncated, or not a ZIP); Input_File_Error when Archive_Path
   --    is not an ordinary file or cannot be read

   function Entry_Path_Name (Name : String) return String;
   --  An archive member's name as the relative path it is extracted to:
   --  '\' read as the separator when the name holds no '/' -- as Windows
   --  tools wrote ZIP names (.NET's ZipFile before 4.6.1, PowerShell 5's
   --  Compress-Archive), against the format's own rule -- and as it is
   --  otherwise, where a '\' beside a '/' is not taken to separate anything.
   --  @param Name a member's name as the archive lists it
   --  @return the '/'-separated path

   function Safe_Entry_Path (Path : String) return Boolean;
   --  Whether an extracted member's path (Entry_Path_Name, without a
   --  directory's trailing '/') stays inside the folder it is extracted to
   --  and names what it says: relative, with no empty, "." or ".." segment,
   --  no NUL and no '\' left in it, and no ':' where the host reads one as
   --  path syntax (a drive, or an NTFS stream, on Windows). Elsewhere ':' is
   --  a name's own character ("Meeting 10:30.txt"); a caller writing onto a
   --  volume that refuses it checks that itself.
   --  @param Path the member's relative path
   --  @return True when it may be extracted

   procedure Extract_Archive_To_Directory
     (Archive_Image : Byte_Array; Destination_Dir, Password : String;
      Limits : Archive_Limits; Status : out Status_Code);
   --  Reject oversized images and catalogues before writing any member.
   --  A limit violation returns Insufficient_Memory.
   --  @param Archive_Image source archive bytes
   --  @param Destination_Dir extraction root
   --  @param Password decryption password or the empty string
   --  @param Limits operation quotas, including scratch and worker reservations
   --  @param Status Ok on success or the failure code

   procedure Extract_Archive_To_Directory
     (Archive_Image   : Byte_Array;
      Destination_Dir : String;
      Password        : String;
      Status          : out Status_Code);
   --  Auto-detect ZIP or 7z, enumerate every member, and write each file under
   --  Destination_Dir (creating subdirectories), recreating directory entries.
   --  Both image and file directory extraction restore available modification
   --  times and ordinary Unix permissions where supported. Directories are
   --  restored after their children. On Windows, modes without owner write
   --  permission map to read-only. Filesystem metadata updates are best effort.
   --  Symbolic links require relative targets confined to the extraction tree.
   --  Confined link chains are allowed in targets. Output paths through
   --  links and unsafe targets return Unsupported_Method. Modification
   --  times apply to the link itself when the host supports it.
   --  Use a private destination to prevent concurrent changes to checked paths.
   --  Entry paths (Entry_Path_Name) are validated as safe relative paths
   --  (Safe_Entry_Path: no absolute, "..", or Windows drive or stream) before
   --  any file is written. An empty Destination_Dir returns Output_File_Error.
   --  Both forms reject duplicate destinations after Entry_Path_Name conversion
   --  and files used as parent directories. Windows also folds ASCII case.
   --  Pass Password for encrypted 7z data or headers, otherwise pass "".
   --  @param Archive_Image complete ZIP or .7z archive image
   --  @param Destination_Dir directory to extract into
   --  @param Password archive password, or "" if not encrypted
   --  @param Status Ok on success, otherwise a deterministic failure code

   procedure Extract_Archive_File_To_Directory
     (Archive_Path, Destination_Dir, Password : String;
      Limits : Archive_Limits; Status : out Status_Code);
   --  Apply catalogue limits while preserving seek-based ZIP and 7z reads.
   --  Extra ZIP member records beyond the declared count return Invalid_Header before extraction.
   --  @param Archive_Path archive file to read
   --  @param Destination_Dir extraction root
   --  @param Password decryption password or the empty string
   --  @param Limits operation quotas, including scratch and worker reservations
   --  @param Status Ok on success or the failure code

   procedure Extract_Archive_File_To_Directory
     (Archive_Path    : String;
      Destination_Dir : String;
      Password        : String;
      Status          : out Status_Code);
   --  Read an archive file and Extract_Archive_To_Directory it.
   --
   --  The seekable ZIP reader holds the directory and streams
   --  Stored, Shrink, Reduce, Implode, Deflate, Deflate64, BZip2, LZMA, XZ, Zstandard and PPMd8 members to staged
   --  output. Codec memory depends on block, model and dictionary sizes.
   --
   --  Native 7z extraction caches the current decoded folder on disk for
   --  consecutive members. Single-coder folders and linear branch, Swap2, Swap4 and Delta
   --  filters use bounded chunks, including a leading AES coder before Copy,
   --  Deflate, Deflate64, BZip2, LZMA, LZMA2 or PPMd. BCJ2 and other supported
   --  multi-stage graphs spool intermediate streams and merge bounded chunks.
   --
   --  Encrypted ZIP extraction spools compressed data. Missing credentials
   --  report Password_Required. Wrong passwords may produce Invalid_Password
   --  or Invalid_Checksum, depending on the available verification fields.
   --
   --  A member's declared uncompressed size bounds what is written for it. A
   --  streamed ZIP member whose data decodes to more than it declares is
   --  refused with Invalid_Checksum before the excess is written, so a member
   --  that declares 1 KB and inflates to gigabytes cannot fill the
   --  destination volume; a member decoded in memory is checked against its
   --  declared size before it is written at all. A streamed member whose
   --  data ends short of its declared size is Unexpected_End_Of_Input, and
   --  one whose CRC-32 does not match is Invalid_Checksum. Deflate must end
   --  at the declared compressed size. A missing final block is
   --  Unexpected_End_Of_Input and trailing member bytes are Invalid_Header.
   --
   --  Each member is written to a temporary beside its target (the target's
   --  name & ".zlib-partial-<n>", created exclusively) and renamed over the
   --  target only once complete and verified, replacing any file there. A
   --  member that fails (any Status but Ok) leaves neither a partly written
   --  file nor its temporary, and a file that was already at its target is
   --  left intact; members extracted before it stay. A file system refusal
   --  (a member or its folder cannot be created, written, closed or renamed
   --  into place) is Output_File_Error. A ZIP central directory that breaks
   --  off before the member count its end record declares is Invalid_Header,
   --  never Ok over the members before the break.
   --
   --  This form cannot be cancelled; the overload below takes a Cancel
   --  callback.
   --  @param Archive_Path path to a .zip or .7z file
   --  @param Destination_Dir directory to extract into
   --  @param Password archive password, or "" if not encrypted
   --  @param Status Ok on success, otherwise a deterministic failure code

   procedure Extract_Archive_File_To_Directory
     (Archive_Path    : String;
      Destination_Dir : String;
      Password        : String;
      Cancel          : not null access function return Boolean;
      Status          : out Status_Code);
   --  Extract_Archive_File_To_Directory, stopping early when Cancel answers
   --  True.
   --
   --  Poll before members, including directories, and during streamed ZIP
   --  transfers and 7z folder reads and writes. Image-based fallback decoders
   --  can finish the current member before the next poll. Keep Cancel cheap.
   --
   --  When Cancel answers True extraction stops and Status is Cancelled.
   --  Members already written stay below Destination_Dir; the member being
   --  streamed is not kept -- its temporary is removed and its target left as
   --  it was, as for a member that fails -- so no partly written member is
   --  left. A caller that wants nothing on cancel extracts into a staging
   --  folder and discards it.
   --  @param Archive_Path path to a .zip or .7z file
   --  @param Destination_Dir directory to extract into
   --  @param Password archive password, or "" if not encrypted
   --  @param Cancel answers True when the caller wants extraction to stop
   --  @param Status Ok on success, Cancelled when Cancel stopped it, otherwise
   --  a deterministic failure code

   function Extract_ZIP
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code) return Byte_Array;
   --  Extract one ZIP entry by name. Methods 0 through 6, 8, 9 and 95
   --  are decoded directly. Other supported methods use the codec bridge
   --  (Extract_ZIP_External_Entry). Encrypted entries fail closed. The
   --  uncompressed CRC32 is verified.
   --  @param Archive_Image complete ZIP archive image
   --  @param Entry_Name central-directory entry name to extract
   --  @param Status Ok on success, otherwise a deterministic failure code
   --  @return extracted payload when Status is Ok

   procedure Extract_CAB
     (Volume_Paths : Text_Array; Entry_Name : String;
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Status : out Status_Code; Limits : Archive_Limits := (others => <>));
   --  Read one cabinet member in bounded chunks across cabinet boundaries.
   --  @param Volume_Paths paths in cabinet order, starting with the first
   --  @param Entry_Name member to extract
   --  @param Consumer receives decoded file bytes in order
   --  @param Continue set False to stop delivery
   --  @param Status Ok on success or the failure code
   --  @param Limits archive and workspace budgets

   function Extract_CAB
     (Volume_Paths : Text_Array;
      Entry_Name    : String;
      Status        : out Status_Code; Limits : Archive_Limits := (others => <>)) return Byte_Array;
   --  Supply the complete ordered cabinet set. Embedded volume names are never opened.
   --  @param Volume_Paths paths in cabinet order
   --  @param Limits archive and workspace budgets
   --  @param Entry_Name member to extract
   --  @param Status Ok on success or the failure code
   --  @return decoded file bytes

   function Extract_CAB
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code) return Byte_Array;
   --  Extract one .cab member by name, decoding Store, MSZIP, Quantum or LZX in
   --  process (MSZIP is raw Deflate behind a 'CK' block signature). MSZIP
   --  retains up to 32 KiB of history between blocks of the same folder.
   --  @param Archive_Image complete .cab archive image
   --  @param Entry_Name member name to extract
   --  @param Status Ok on success, otherwise a deterministic failure code
   --  @return extracted payload when Status is Ok

   function List_Ar_File_Entries
     (Archive_Path : String;
      Status       : out Status_Code) return Archive_Entry_Array;
   --  Catalogue every member of a Unix "ar" archive (the "!<arch>" common
   --  variant behind .a static libraries and .deb packages) by reading only
   --  the 60-byte member headers from the file on disk, so a large archive is
   --  not held in memory. GNU "//" long names, BSD "#1/" in-band long names,
   --  and the "/" symbol table are resolved. Members are stored uncompressed,
   --  so Compression is 0 and the two size columns are equal; the per-member
   --  CRC32 is left 0. Metadata carries "ar.size", "ar.header_offset", and the
   --  header's mtime/uid/gid/mode; the symbol and long-name records also carry
   --  "ar.record=1".
   --  @param Archive_Path path to an .ar / .a / .deb-style archive file
   --  @param Status Ok on success, otherwise a deterministic failure code
   --  @return one Archive_Entry per member when Status is Ok

   procedure Extract_Ar_File_Entry
     (Archive_Path : String;
      Entry_Name   : String;
      Consumer     : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Status       : out Status_Code);
   --  Stream one named "ar" member's bytes to Consumer straight from the file,
   --  without holding the member in memory. The member is located by the same
   --  header walk List_Ar_File_Entries uses; an unknown name fails closed with
   --  Invalid_Header. Setting Continue to False stops delivery and leaves
   --  Status Ok, since a caller-requested stop is not an error.
   --  @param Archive_Path path to an .ar / .a / .deb-style archive file
   --  @param Entry_Name member name to stream
   --  @param Consumer callback that receives payload byte chunks in order
   --  @param Continue callback flag; set False to stop delivery
   --  @param Status Ok on success, otherwise a deterministic failure code

   function List_Cpio_File_Entries
     (Archive_Path : String;
      Status       : out Status_Code) return Archive_Entry_Array;
   --  Catalogue every member of a cpio archive in the "new ASCII" formats
   --  ("070701" newc and "070702" CRC) by reading only the 110-byte ASCII-hex
   --  headers from the file on disk, so a large archive is not held in memory.
   --  The "TRAILER!!!" sentinel ends the archive. Members are stored
   --  uncompressed, so Compression is 0 and the two size columns are equal; the
   --  per-member CRC32 is left 0. Is_Directory is set for directory members;
   --  every member's file type lives in its mode, preserved in Metadata as
   --  "cpio.mode" alongside "cpio.uid", "cpio.gid", "cpio.mtime", "cpio.links",
   --  "cpio.check", and "cpio.header_offset".
   --  @param Archive_Path path to a cpio (newc / CRC) archive file
   --  @param Status Ok on success, otherwise a deterministic failure code
   --  @return one Archive_Entry per member when Status is Ok

   procedure Extract_Cpio_File_Entry
     (Archive_Path : String;
      Entry_Name   : String;
      Consumer     : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Status       : out Status_Code);
   --  Stream one named cpio member's bytes to Consumer straight from the file.
   --  Only regular files carry payload bytes; a directory, symlink, device,
   --  FIFO, or socket member reports Unsupported_Method, and an unknown name
   --  reports Invalid_Header. Setting Continue to False stops delivery and
   --  leaves Status Ok, since a caller-requested stop is not an error.
   --  @param Archive_Path path to a cpio (newc / CRC) archive file
   --  @param Entry_Name member name to stream
   --  @param Consumer callback that receives payload byte chunks in order
   --  @param Continue callback flag; set False to stop delivery
   --  @param Status Ok on success, otherwise a deterministic failure code

   function List_Iso_File_Entries
     (Archive_Path : String;
      Status       : out Status_Code) return Archive_Entry_Array;
   --  Catalogue every file and directory of an ISO 9660 ("CD001") image by
   --  walking the directory tree from the root record in the primary volume
   --  descriptor, reading only the directory extents (2 KiB metadata sectors)
   --  from the file on disk. Only the plain ISO 9660 name is read (Rock Ridge
   --  and Joliet are ignored), and the ";version" suffix is stripped. Names are
   --  full "/"-joined paths; Is_Directory marks directories. Members are stored
   --  uncompressed, so Compression is 0, the two size columns are equal, and the
   --  per-member CRC32 is left 0. Metadata is "iso9660".
   --  @param Archive_Path path to an ISO 9660 image file
   --  @param Status Ok on success, otherwise a deterministic failure code
   --  @return one Archive_Entry per file and directory when Status is Ok

   procedure Extract_Iso_File_Entry
     (Archive_Path : String;
      Entry_Name   : String;
      Consumer     : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Status       : out Status_Code);
   --  Stream one named ISO 9660 file's bytes to Consumer straight from its data
   --  extent. A directory member reports Unsupported_Method and an unknown name
   --  reports Invalid_Header. Setting Continue to False stops delivery and
   --  leaves Status Ok, since a caller-requested stop is not an error.
   --  @param Archive_Path path to an ISO 9660 image file
   --  @param Entry_Name full "/"-joined member path to stream
   --  @param Consumer callback that receives payload byte chunks in order
   --  @param Continue callback flag; set False to stop delivery
   --  @param Status Ok on success, otherwise a deterministic failure code

   function List_Rar_File_Entries
     (Volume_Paths : Text_Array;
      Status       : out Status_Code; Password : String := "";
      Limits : Archive_Limits := (others => <>)) return Archive_Entry_Array;
   --  Supply all RAR volumes in order. Links never access the host filesystem.
   --  Hard links and copies resolve earlier members. Symbolic links and
   --  junctions deliver their target names as UTF-8 bytes.
   --  @param Volume_Paths paths in volume order starting with the first RAR volume
   --  @param Limits archive input, catalogue, decoded size and workspace budgets
   --  @param Password password for encrypted headers and payloads
   --  @param Status Ok on success or the failure code
   --  @return combined catalogue

   function List_Rar_File_Entries
     (Archive_Path : String;
      Status       : out Status_Code; Password : String := "";
      Limits : Archive_Limits := (others => <>)) return Archive_Entry_Array;
   --  Catalogue every file header of a RAR 4.x or RAR5 archive by walking its block
   --  chain on disk (marker, headers, End_Of_Archive), reading only the
   --  headers. Compression is 0 for a stored ("Store", method 0x30) member and
   --  the raw RAR method id (0x31..0x35) for a compressed one; CRC_32 is the
   --  header's file CRC. Metadata carries "rar.version", "rar.method", and
   --  "rar.header_offset", plus "rar.encrypted=1" for an encrypted member.
   --  RAR5 uses its own method numbers and verifies header CRC32 values.
   --  Redirection metadata includes rar.redirect, rar.directory_target and
   --  rar.target. Target text is untrusted and occupies the rest of Metadata.
   --  Supply Password for encrypted RAR 4.x and RAR5 headers. A visible
   --  catalogue can be listed without decrypting its members. Use Volume_Paths for split archives.
   --  @param Limits archive input, catalogue, decoded size and workspace budgets
   --  @param Password UTF-8 password for encrypted headers or file data
   --  @param Archive_Path path to a RAR 4.x or RAR5 archive file
   --  @param Status Ok on success, otherwise a deterministic failure code
   --  @return one Archive_Entry per file header when Status is Ok

   procedure Extract_Rar_File_Entry
     (Volume_Paths : Text_Array;
      Entry_Name   : String;
      Consumer     : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Status       : out Status_Code; Password : String := "";
      Max_Temporary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Limits : Archive_Limits := (others => <>);
      Allow_Unverified : Boolean := False);
   --  Supply all RAR volumes in order. Links never access the host filesystem.
   --  Hard links and copies resolve earlier members. Symbolic links and
   --  junctions deliver their target names as UTF-8 bytes.
   --  @param Volume_Paths paths in volume order starting with the first RAR volume
   --  @param Entry_Name member to extract
   --  @param Consumer receives file bytes or the symbolic link target text
   --  @param Continue set False to stop delivery
   --  @param Allow_Unverified accept encrypted data lacking both password check and CRC.
   --  A wrong password can then yield incorrect bytes with Ok. Available checks always run.
   --  @param Max_Temporary_Bytes upper bound for encrypted output staged before delivery
   --  @param Limits archive input, catalogue, decoded size and workspace budgets
   --  @param Password password for encrypted headers and payloads
   --  @param Status Ok on success or the failure code

   procedure Extract_Rar_File_Entry
     (Archive_Path : String;
      Entry_Name   : String;
      Consumer     : not null access procedure
        (Bytes    : Byte_Array;
         Continue : in out Boolean);
      Status       : out Status_Code; Password : String := "";
      Max_Temporary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Limits : Archive_Limits := (others => <>);
      Allow_Unverified : Boolean := False);
   --  Deliver one RAR member to Consumer. Encrypted output is staged in a
   --  temporary file until password and available CRC checks succeed.
   --  Supports Store, RAR 4.x LZ and PPMd (unpack versions 29 through 36)
   --  and RAR5 compression versions 0 and 1, including solid history and Delta,
   --  E8, E8E9 and ARM filters. Legacy RAR filters include Delta, x86,
   --  RGB, audio and Itanium. Overlapping ranges apply in stream order.
   --  File copies and hard links read earlier members. Symbolic links and
   --  junctions deliver target bytes. Custom VM programs and unsupported
   --  compression versions return Unsupported_Method. A missing name returns
   --  Invalid_Header. Continue set to False stops delivery with Ok and
   --  skips the remaining CRC check for unencrypted data.
   --  @param Allow_Unverified accept encrypted data lacking both password check and CRC.
   --  A wrong password can then yield incorrect bytes with Ok. Available checks always run.
   --  @param Max_Temporary_Bytes upper bound for encrypted output staged before delivery
   --  @param Limits archive input, catalogue, decoded size and workspace budgets
   --  @param Password UTF-8 password for encrypted headers or file data
   --  @param Archive_Path path to a RAR 4.x or RAR5 archive file
   --  @param Entry_Name member name to stream
   --  @param Consumer callback that receives payload byte chunks in order
   --  @param Continue callback flag; set False to stop delivery
   --  @param Status Ok on success, otherwise a deterministic failure code

   type Filter_Type is limited private;
   --  Streaming inflate filter state. The lifecycle contract is:
   --  Closed before initialization, Open after Inflate_Init, Failed after a
   --  fatal decompression error, and Ended after wrapper-validated stream end.
   --  Failed and Ended filters remain open until Close is called. Filter
   --  objects are mutable and are not internally synchronized; use one filter
   --  per task or protect shared access externally.

   type Flush_Mode is
     (No_Flush,
      --  Make normal progress without forcing a stream boundary.
      Sync_Flush,
      --  For compression, emit a byte-aligned sync flush marker.
      Full_Flush,
      --  For compression, emit a byte-aligned full flush marker.
      Finish);
      --  Require or emit final stream completion and wrapper validation.
   --  Streaming flush request. No_Flush never treats missing additional input as an
   --  error. Sync_Flush and Full_Flush force pending compression output to a byte
   --  boundary without ending the stream; streaming inflate treats them like
   --  No_Flush. Finish requires the stream to complete through wrapper trailer
   --  validation and raises Zlib_Error for truncated input.

   Zlib_Error : exception;
   --  Streaming exception for malformed, truncated, unsupported, or
   --  checksum/size-invalid compressed data.

   Status_Error : exception;
   --  Streaming exception for public API lifecycle misuse, such as using a
   --  closed filter or closing an unopened filter without Ignore_Error.

   type Zstd_Mode is (Zstd_Encode, Zstd_Decode);
   --  Direction of a resumable Zstandard filter.

   type Zstd_Async is limited private;
   --  Single-owner background worker. Finalization waits for pending work.

   procedure Zstd_Submit
     (Job : in out Zstd_Async; Mode : Zstd_Mode; Input : Byte_Array;
      Level : Zstd_Level := 3; Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Options : Zstd_Options := (others => <>));
   --  Copy input and queue one operation. Submitting twice raises Status_Error.
   --  @param Job reusable worker with no uncollected result
   --  @param Mode compression or decompression
   --  @param Input complete source bytes
   --  @param Level compression effort
   --  @param Max_Output_Bytes total decoded byte limit
   --  @param Options codec settings including a task-safe cancellation callback

   function Zstd_Ready (Job : Zstd_Async) return Boolean;
   --  Poll a background operation.
   --  @param Job worker to poll
   --  @return True when a result can be collected

   function Zstd_Wait (Job : in out Zstd_Async; Status : out Status_Code) return Byte_Array;
   --  Collect one operation. An idle worker raises Status_Error.
   --  @param Job worker with a pending result
   --  @param Status result of the background operation
   --  @return encoded or decoded bytes, empty on failure

   type Zstd_Filter is limited private;
   --  One caller-driven stream. Use a separate object per concurrent stream.

   procedure Zstd_Init
     (Filter : in out Zstd_Filter;
      Mode : Zstd_Mode;
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Max_Window_Bytes : Positive := 8 * 1_024 * 1_024;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Options : Zstd_Options := (others => <>));
   --  Open or reset a stream. The filter copies the dictionary. Level applies
   --  to encoding and both limits apply to decoding.
   --  @param Filter Zstandard filter
   --  @param Mode compression or decompression
   --  @param Level native search level, negative for fast mode
   --  @param Dictionary optional raw history or formatted Zstandard dictionary
   --  @param Max_Window_Bytes maximum retained match history
   --  @param Max_Output_Bytes total decoded byte budget across all frames
   --  @param Options Zstandard format, tuning and processing limits

   procedure Zstd_Translate
     (Filter : in out Zstd_Filter;
      Input : Byte_Array;
      Consumed : out Natural;
      Output : out Byte_Array;
      Produced : out Natural;
      Flush : Flush_Mode := No_Flush) with Inline;
   --  Consume and produce prefixes of the supplied buffers. Resubmit unconsumed
   --  input. Repeat a flush until drained. Finish validates end of input.
   --  Misuse raises Status_Error and codec errors raise Zlib_Error.
   --  @param Filter Zstandard filter
   --  @param Input input bytes
   --  @param Consumed number of input bytes accepted
   --  @param Output caller-owned destination buffer
   --  @param Produced number of valid bytes at the start of Output
   --  @param Flush flush request to apply after consuming Input

   procedure Zstd_Flush
     (Filter : in out Zstd_Filter;
      Output : out Byte_Array;
      Produced : out Natural;
      Flush : Flush_Mode := Finish);
   --  Translate with empty input. Sync_Flush emits a partial block. Full_Flush
   --  also clears the match finder. Finish ends the frame.
   --  @param Filter Zstandard filter
   --  @param Output caller-owned destination buffer
   --  @param Produced number of valid bytes at the start of Output
   --  @param Flush flush request to apply after consuming Input

   function Zstd_Stream_End (Filter : Zstd_Filter) return Boolean with Inline;
   --  Check completion without changing filter state.
   --  @param Filter Zstandard filter
   --  @return True after Finish and delivery of all pending output

   procedure Zstd_Close
     (Filter : in out Zstd_Filter;
      Ignore_Error : Boolean := False);
   --  Release state. An unfinished stream raises Zlib_Error and closing an
   --  unopened filter raises Status_Error unless Ignore_Error is True.
   --  @param Filter Zstandard filter
   --  @param Ignore_Error discard an incomplete or failed stream silently

   procedure Inflate_Init
     (Filter : in out Filter_Type; Header : Header_Type := Default);
   --  Reset and open Filter for a streaming inflate session. Header => Default
   --  auto-detects zlib, gzip multi-member, or raw Deflate input. Concrete
   --  headers select strict zlib, gzip multi-member, or raw Deflate decoding.
   --  Use the overload with GZip_Mode => Single_Member to reject concatenated
   --  gzip input.
   --  @param Filter inflate filter object to initialize
   --  @param Header wrapper/header mode to decode

   procedure Inflate_Init
     (Filter    : in out Filter_Type;
      Header    : Header_Type;
      GZip_Mode : GZip_Member_Mode);
   --  Reset and open Filter for a streaming inflate session with explicit
   --  gzip member policy. GZip_Mode is used for Header => GZip and for gzip
   --  streams detected through Header => Default.
   --  @param Filter inflate filter object to initialize
   --  @param Header wrapper/header mode to decode
   --  @param GZip_Mode gzip single-member or multi-member policy

   procedure Inflate_Set_Dictionary
     (Filter : in out Filter_Type; Dictionary : Byte_Array);
   --  Provide the preset dictionary required by a streaming zlib inflate
   --  session that reached Unsupported_Preset_Dictionary.
   --  @param Filter open streaming inflate filter awaiting a dictionary
   --  @param Dictionary preset dictionary bytes to validate and seed

   function Is_Open (Filter : Filter_Type) return Boolean
     with SPARK_Mode => On;
   --  Return True after Inflate_Init and before Close, including Failed and
   --  Ended states that still require explicit Close.
   --  @param Filter filter object to inspect
   --  @return True when Filter is open

   procedure Translate
     (Filter   : in out Filter_Type;
      In_Data  : Ada.Streams.Stream_Element_Array;
      In_Last  : out Ada.Streams.Stream_Element_Offset;
      Out_Data : out Ada.Streams.Stream_Element_Array;
      Out_Last : out Ada.Streams.Stream_Element_Offset;
      Flush    : Flush_Mode := No_Flush);
   --  Feed input and receive inflated output. This procedure always
   --  initializes In_Last and Out_Last before any exception. It consumes as
   --  much input as useful, produces at most Out_Data'Length bytes, and may
   --  return with no progress when more input or more output space is needed.
   --  Zlib_Error denotes invalid/truncated compressed data or validation
   --  failure; Status_Error denotes lifecycle misuse.
   --  @param Filter open filter
   --  @param In_Data input bytes
   --  @param In_Last last consumed input index, or the no-consumption marker
   --  @param Out_Data output buffer
   --  @param Out_Last last produced output index, or the no-output marker
   --  @param Flush flush request

   procedure Flush
     (Filter   : in out Filter_Type;
      Out_Data : out Ada.Streams.Stream_Element_Array;
      Out_Last : out Ada.Streams.Stream_Element_Offset;
      Flush    : Flush_Mode := No_Flush);
   --  Drain pending decoded output without adding new input. No_Flush may
   --  return normally before stream end. Finish requires Stream_End to be
   --  reached after pending output is drained and raises Zlib_Error otherwise.
   --  @param Filter open filter
   --  @param Out_Data output buffer
   --  @param Out_Last last produced output index, or the no-output marker
   --  @param Flush flush request

   function Stream_End (Filter : Filter_Type) return Boolean;
   --  Return True after the Deflate final block, all pending output, and any
   --  active wrapper trailer are complete. For GZip with Multi_Member, this
   --  means the complete logical concatenated gzip stream is complete, not
   --  merely that one member trailer has been validated.
   --  @param Filter filter object to inspect
   --  @return True only for a completed and validated streaming inflate session

   procedure Close
     (Filter : in out Filter_Type; Ignore_Error : Boolean := False);
   --  Close a filter and release/reset owned state. Unopened/closed filters
   --  raise Status_Error unless Ignore_Error is True. Open incomplete or Failed
   --  filters raise Zlib_Error unless Ignore_Error is True. State is cleared
   --  even when Close reports Zlib_Error.
   --  @param Filter filter object to close
   --  @param Ignore_Error suppress close-time lifecycle/data completion
   --  errors when True; useful during exception cleanup

   type Compression_Filter_Type is limited private;
   --  Streaming compression filter state. Supports zlib-wrapped and
   --  gzip-wrapped stored-block, fixed-Huffman, and dynamic-Huffman Deflate
   --  output for Header => Default/Zlib_Header/GZip. Header => Raw_Deflate
   --  supports Mode => Stored/Fixed/Dynamic/Auto and emits Deflate blocks only.
   --  Mode => Auto is deterministic and uses block-local Stored/Fixed/Dynamic
   --  size scoring with the documented Stored, Fixed, Dynamic tie-breaker. Level-based
   --  initialization maps level 0 to Stored, level 1 to Fixed, levels 2 .. 3
   --  to greedy Auto, levels 4 .. 7 to lazy Auto, and levels 8 .. 9 to
   --  bounded-optimal Auto without changing wrapper semantics. Compression
   --  filter objects are mutable and are not internally synchronized; use one
   --  filter per task or protect shared access externally.

   procedure Deflate_Init
     (Filter : in out Compression_Filter_Type;
      Header : Header_Type := Zlib_Header;
      Mode   : Compression_Mode := Auto);
   --  Reset and open Filter for a streaming compression session using Mode.
   --  Header selects zlib, gzip, or raw Deflate output.
   --  @param Filter compression filter object to initialize
   --  @param Header wrapper/header mode to emit
   --  @param Mode compression mode or Auto policy

   procedure Deflate_Init
     (Filter : in out Compression_Filter_Type;
      Header : Header_Type := Zlib_Header;
      Level  : Compression_Level);
   --  Reset and open Filter for a streaming compression session using broad
   --  compression Level. Header selects zlib, gzip, or raw Deflate output.
   --  @param Filter compression filter object to initialize
   --  @param Header wrapper/header mode to emit
   --  @param Level broad compression-effort policy

   procedure Deflate_Init
     (Filter   : in out Compression_Filter_Type;
      Header   : Header_Type := Zlib_Header;
      Mode     : Compression_Mode := Auto;
      Metadata : GZip_Metadata);
   --  Reset and open Filter for a streaming compression session using Mode
   --  and optional gzip metadata. Metadata is used only for Header => GZip.
   --  @param Filter compression filter object to initialize
   --  @param Header wrapper/header mode to emit
   --  @param Mode compression mode or Auto policy
   --  @param Metadata optional gzip header fields for Header => GZip

   procedure Deflate_Set_Dictionary
     (Filter : in out Compression_Filter_Type; Dictionary : Byte_Array);
   --  Provide a preset dictionary for a streaming zlib compression session.
   --  The dictionary must be set before input data is compressed.
   --  @param Filter open compression filter before compressed data starts
   --  @param Dictionary preset bytes whose last 32 KiB seed the compression history

   procedure Deflate_Init
     (Filter   : in out Compression_Filter_Type;
      Header   : Header_Type := Zlib_Header;
      Level    : Compression_Level;
      Metadata : GZip_Metadata);
   --  Reset and open Filter for a streaming compression session using a
   --  broad compression-effort Level and optional gzip metadata.
   --  @param Filter compression filter object to initialize
   --  @param Header wrapper/header mode to prepare for
   --  @param Level broad compression-effort policy to map onto a strategy
   --  @param Metadata optional gzip metadata for Header => GZip

   function Is_Open (Filter : Compression_Filter_Type) return Boolean
     with SPARK_Mode => On;
   --  Return True after Deflate_Init and before Compress_Close, including a
   --  failed compression filter that still requires explicit close.
   --  @param Filter compression filter object to inspect
   --  @return True when Filter is open

   procedure Compress
     (Filter   : in out Compression_Filter_Type;
      In_Data  : Ada.Streams.Stream_Element_Array;
      In_Last  : out Ada.Streams.Stream_Element_Offset;
      Out_Data : out Ada.Streams.Stream_Element_Array;
      Out_Last : out Ada.Streams.Stream_Element_Offset;
      Flush    : Flush_Mode := No_Flush);
   --  Feed input and receive compressed output. Supported zlib modes emit a
   --  zlib header, Deflate blocks, and a big-endian Adler-32 footer. Supported
   --  gzip modes emit the deterministic minimal gzip header, raw Deflate
   --  blocks, and a little-endian CRC32/ISIZE trailer. Stored mode emits
   --  stored blocks; Fixed mode emits fixed-Huffman blocks with bounded matches;
   --  Dynamic mode emits bounded dynamic-Huffman blocks using the internal
   --  LZ77 matcher. Raw Stored, Raw Fixed, Raw Dynamic, and Raw Auto emit Deflate blocks only
   --  with no wrapper checksum. Auto
   --  finalizes each pending block by choosing the smallest valid Stored, Fixed,
   --  or Dynamic representation; it never changes zlib/gzip wrapper semantics and does
   --  not imply compression levels or whole-stream buffering. The compressor
   --  is resumable with small input and output buffers,
   --  including one-byte output buffers. After Compress_Stream_End is True,
   --  empty input is idempotent and non-empty input raises Status_Error.
   --  @param Filter open compression filter
   --  @param In_Data input bytes
   --  @param In_Last last consumed input index, or the no-consumption marker
   --  @param Out_Data output buffer
   --  @param Out_Last last produced output index, or the no-output marker
   --  @param Flush flush request

   procedure Compress_Flush
     (Filter   : in out Compression_Filter_Type;
      Out_Data : out Ada.Streams.Stream_Element_Array;
      Out_Last : out Ada.Streams.Stream_Element_Offset;
      Flush    : Flush_Mode := No_Flush);
   --  Drain pending compressed output without adding input. No_Flush does not
   --  force a partial block. Sync_Flush and Full_Flush emit a non-final Deflate
   --  flush marker and keep the stream open. Finish emits the final Deflate
   --  block and the active wrapper trailer: Adler-32 for zlib, CRC32/ISIZE for
   --  gzip, or no trailer for raw Deflate. After Compress_Stream_End is True,
   --  No_Flush/Finish are idempotent and Sync_Flush/Full_Flush raise
   --  Status_Error.
   --  @param Filter open compression filter
   --  @param Out_Data output buffer
   --  @param Out_Last last produced output index, or the no-output marker
   --  @param Flush flush request

   function Compress_Stream_End
     (Filter : Compression_Filter_Type) return Boolean
     with SPARK_Mode => On;
   --  Return True only after the final Deflate block and any active wrapper
   --  trailer have been fully emitted and drained to caller output by a
   --  streaming compression session.
   --  @param Filter compression filter object to inspect
   --  @return True only for a completed streaming compression session

   procedure Compress_Close
     (Filter       : in out Compression_Filter_Type;
      Ignore_Error : Boolean := False);
   --  Close a compression filter. Unopened/closed filters raise Status_Error
   --  unless Ignore_Error is True. Open incomplete or failed filters raise
   --  Zlib_Error unless Ignore_Error is True. State is cleared even when
   --  Compress_Close reports Zlib_Error.
   --  @param Filter compression filter object to close
   --  @param Ignore_Error suppress close-time lifecycle/finalization errors
   --  when True; useful during exception cleanup

   function Is_ZIP_External_Method
     (Method : Interfaces.Unsigned_16) return Boolean
     with SPARK_Mode => On;
   --  Return True for ZIP compression method ids handled by the non-Deflate
   --  ZIP codec bridge: bzip2 (12), LZMA (14), Zstandard (20/93), and PPMd
   --  (98). BZip2 ZIP creation and unencrypted extraction, ZIP-LZMA
   --  normal-distance creation/extraction, Zstandard ZIP creation and
   --  unencrypted extraction, and restart and cut-off PPMd8 decoding,
   --  including ZIP64 size metadata, are handled in-process. Use the
   --  password-aware extractor for encrypted entries.
   --  @param Method ZIP compression method id
   --  @return True when Extract_ZIP_External_Entry can attempt this method

   function ZIP_External_Method_Name
     (Method : Interfaces.Unsigned_16) return String
     with SPARK_Mode => On;
   --  Return the canonical method name for a ZIP method id handled by the
   --  non-Deflate ZIP codec bridge: "BZip2" for 12, "LZMA" for 14, "ZSTD"
   --  for 20/93, and "PPMd" for 98. Return the empty string for methods
   --  outside this bridge.
   --  @param Method ZIP compression method id
   --  @return canonical method name for Compress_ZIP_External_File, or ""

   function Extract_ZIP_External_Entry
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Password      : String;
      Status        : out Status_Code) return Byte_Array;
   --  Extract one ZIP entry for ZIP methods that are outside Deflate. BZip2
   --  entries are decoded in-process when they use classic or ZIP64 size
   --  metadata. ZIP-LZMA entries emitted by this library, Zstandard entries,
   --  and restart or cut-off ZIP PPMd8 entries are also decoded in-process when
   --  they use classic or ZIP64 size metadata. Traditional PKZIP encryption is
   --  supported for those methods when Password is supplied. WinZip-AES
   --  (method 99) entries are also decrypted when Password is supplied: the
   --  0x9901 extra field selects the key strength and real compression method,
   --  the payload is authenticated with its truncated HMAC-SHA1, and a wrong
   --  password or corrupt body fails closed (Invalid_Password / Invalid_Checksum).
   --  An image with no end-of-central-directory record, or whose central
   --  directory breaks off before Entry_Name is reached, is Invalid_Header;
   --  Unsupported_Method is kept for a member a sound directory does not hold
   --  or a method no path decodes.
   --  @param Archive_Image complete logical ZIP archive image
   --  @param Entry_Name archive entry path to extract
   --  @param Password optional ZIP password for encrypted entries
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return extracted bytes when Status is Ok; otherwise an empty array

   procedure ZIP_Member_Decompress_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Method : Interfaces.Unsigned_16;
      Uncompressed_Size : Interfaces.Unsigned_64;
      Decoded_Size : out Interfaces.Unsigned_64;
      Status : out Status_Code;
      Flags : Interfaces.Unsigned_16 := 0;
      Max_Window_Bytes : Positive := Positive'Last);
   --  Decode the compressed content of one ZIP member with bounded memory, for
   --  callers that read the ZIP container themselves. Accepts the methods for
   --  which Is_ZIP_External_Method is True: BZip2, LZMA, Zstandard and PPMd8.
   --  Decrypt the content first. Check the CRC-32 after success. Output can
   --  precede a failure. Callback exceptions can propagate or set Status.
   --  @param Read fills the supplied slice and sets Count
   --  @param Bytes callback buffer
   --  @param Count number of bytes read, zero at the end of the member
   --  @param Consumer receives consecutive nonempty output slices
   --  @param Continue clear to stop early with Ok, without checking the rest
   --  @param Method ZIP compression method id
   --  @param Uncompressed_Size size from the directory. A wrong size fails, except
   --  that LZMA without an end marker stops at a size that is too small. Only
   --  the CRC-32 shows that error
   --  @param Decoded_Size number of bytes delivered
   --  @param Status Ok on success or the failure code
   --  @param Flags general purpose flags of the member; bit 1 marks an LZMA
   --  stream that has an end marker
   --  @param Max_Window_Bytes maximum LZMA dictionary, Zstandard window or
   --  PPMd8 model size in bytes

   function Compress_ZIP_External_File
     (Input_Path        : String;
      Method_Name       : String;
      Method            : out Interfaces.Unsigned_16;
      Crc32             : out Interfaces.Unsigned_32;
      Uncompressed_Size : out Interfaces.Unsigned_64;
      Status            : out Status_Code) return Byte_Array;
   --  Compress Input_Path as one ZIP entry and return only the compressed
   --  member payload. BZip2, ZIP-LZMA normal-distance streams, Zstandard, and
   --  default-parameter PPMd are compressed in-process. Unsupported method
   --  names fail closed with Unsupported_Method. Method_Name is the ZIP method
   --  name, for example BZip2.
   --  @param Input_Path source file to compress
   --  @param Method_Name ZIP method name
   --  @param Method parsed ZIP compression method id
   --  @param Crc32 parsed ZIP CRC32 for the uncompressed payload
   --  @param Uncompressed_Size parsed uncompressed payload size
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return compressed ZIP member payload when Status is Ok

   procedure Compress_ZIP_External_File_To_File
     (Input_Path        : String;
      Output_Path       : String;
      Method_Name       : String;
      Method            : out Interfaces.Unsigned_16;
      Crc32             : out Interfaces.Unsigned_32;
      Uncompressed_Size : out Interfaces.Unsigned_64;
      Compressed_Size   : out Interfaces.Unsigned_64;
      Status            : out Status_Code);
   --  Compress Input_Path as one ZIP entry and write only the compressed
   --  member payload to Output_Path. This is the file-backed equivalent of
   --  Compress_ZIP_External_File for callers that must not retain the
   --  compressed payload as an application-level carrier.
   --  @param Input_Path source file to compress
   --  @param Output_Path destination file for the compressed ZIP member payload
   --  @param Method_Name ZIP method name
   --  @param Method parsed ZIP compression method id
   --  @param Crc32 parsed ZIP CRC32 for the uncompressed payload
   --  @param Uncompressed_Size parsed uncompressed payload size
   --  @param Compressed_Size written compressed payload size
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_PPMd_File
     (Input_Path  : String;
      Output_Path : String;
      Status      : out Status_Code);
   --  Create a .7z archive using the PPMd method. This helper is native-only:
   --  it reads the input file or emits a header-only directory entry and writes
   --  a deterministic in-process PPMd stream selected from verified candidates
   --  accepted by this crate's native extractor. It does not call a local 7z
   --  executable.
   --  @param Input_Path source file or directory to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_PPMd_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code);
   --  Create a .7z archive using the PPMd method and an explicit entry name.
   --  This helper is native-only: it reads the input file or emits a
   --  header-only directory entry and writes a deterministic in-process PPMd
   --  stream selected from verified candidates accepted by this crate's native
   --  extractor. It does not call a local 7z executable.
   --  @param Input_Path source file or directory to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   type Seven_Zip_Entry_Metadata is record
      Is_Directory           : Boolean := False;
      Has_Modification_Time  : Boolean := False;
      Modification_Time      : Interfaces.Unsigned_64 := 0;
      Has_Windows_Attributes : Boolean := False;
      Windows_Attributes     : Interfaces.Unsigned_32 := 0;
   end record;
   --  Metadata decoded for a selected 7z entry. Modification_Time is the
   --  raw Windows FILETIME value from the archive. Windows_Attributes is the
   --  raw attribute mask; file extraction currently applies the read-only
   --  bit when it is present.

   No_Seven_Zip_Entry_Metadata : constant Seven_Zip_Entry_Metadata :=
     (Is_Directory           => False,
      Has_Modification_Time  => False,
      Modification_Time      => 0,
      Has_Windows_Attributes => False,
      Windows_Attributes     => 0);
   --  Empty 7z metadata value.

   function Seven_Zip_Stored
     (Input      : Byte_Array;
      Entry_Name : String;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z archive containing one stored file entry.
   --  Supply 7z entry names as UTF-8. Writers encode them as UTF-16LE
   --  including surrogate pairs. Readers compare names without normalization.
   --  This writer is fully in-process and does not invoke a local 7z
   --  executable. This release supports the 7z container with the Copy coder,
   --  Deflate, Deflate64, BZip2, LZMA, LZMA2 chunks, and the native
   --  native PPMd writer. Explicit metadata overloads emit supported
   --  modification times and Windows attributes for file entries; the stored
   --  metadata overload also emits header-only directory entries. Solid
   --  blocks and encryption are not emitted yet.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_Deflate
     (Input      : Byte_Array;
      Entry_Name : String;
      Mode       : Compression_Mode;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z archive containing one Deflate-compressed
   --  file entry. The archive container is written in-process and the payload
   --  uses the library raw-Deflate compressor. This is not LZMA/LZMA2. Solid
   --  blocks and encryption are not emitted. Metadata overloads emit
   --  header-only directory entries when Metadata.Is_Directory is True.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Mode raw-Deflate compression mode for the packed payload
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_Deflate
     (Input      : Byte_Array;
      Entry_Name : String;
      Mode       : Compression_Mode;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z Deflate archive and emit supported file
   --  metadata. When Metadata.Is_Directory is True, Input is ignored and a
   --  header-only directory entry is emitted.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Mode raw-Deflate compression mode for the packed payload
   --  @param Metadata optional file metadata emitted into the 7z file record
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_Deflate
     (Input      : Byte_Array;
      Entry_Name : String;
      Level      : Compression_Level;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z archive containing one Deflate-compressed
   --  file entry using broad compression Level.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Level broad raw-Deflate compression-effort policy
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_Deflate
     (Input      : Byte_Array;
      Entry_Name : String;
      Level      : Compression_Level;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z Deflate archive using broad compression
   --  Level and emit supported file metadata. When Metadata.Is_Directory is
   --  True, Input is ignored and a header-only directory entry is emitted.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Level broad raw-Deflate compression-effort policy
   --  @param Metadata optional file metadata emitted into the 7z file record
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_Deflate
     (Input      : Byte_Array;
      Entry_Name : String;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z archive containing one Deflate-compressed
   --  file entry using Auto compression mode.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_Deflate
     (Input      : Byte_Array;
      Entry_Name : String;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z Deflate archive using Auto compression mode
   --  and emit supported file metadata. When Metadata.Is_Directory is True,
   --  Input is ignored and a header-only directory entry is emitted.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Metadata optional file metadata emitted into the 7z file record
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_LZMA
     (Input      : Byte_Array;
      Entry_Name : String;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z archive containing one LZMA-coded file
   --  entry. The archive container and LZMA payload are written in-process
   --  using the native LZMA coder with the library default lc/lp/pb and
   --  dictionary properties.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_LZMA
     (Input      : Byte_Array;
      Entry_Name : String;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z LZMA archive and emit supported file
   --  metadata. When Metadata.Is_Directory is True, Input is ignored and a
   --  header-only directory entry is emitted.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Metadata optional file metadata emitted into the 7z file record
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_BZip2
     (Input      : Byte_Array;
      Entry_Name : String;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z archive containing one BZip2-coded file
   --  entry. The archive container and BZip2 payload are written in-process
   --  without a local 7z executable.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_BZip2
     (Input      : Byte_Array;
      Entry_Name : String;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z BZip2 archive and emit supported file
   --  metadata. When Metadata.Is_Directory is True, Input is ignored and a
   --  header-only directory entry is emitted.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Metadata optional file metadata emitted into the 7z file record
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_LZMA2
     (Input      : Byte_Array;
      Entry_Name : String;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z archive containing one LZMA2-coded file
   --  entry. The LZMA2 stream is written in-process using valid LZMA2 chunks,
   --  including compressed chunks for payloads that benefit from them, so the
   --  archive uses the native LZMA2 coder without a local 7z executable. The
   --  native extractor accepts reset/properties, state-reset, and
   --  state-continuing LZMA2 chunks with supported lc/lp/pb properties in the
   --  single-folder layout. The native extractor skips common archive/file
   --  metadata while extracting supported payload layouts. Explicit metadata
   --  overloads emit supported modification times and Windows attributes for
   --  file entries and header-only directory entries. Solid blocks and
   --  encryption are not emitted.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_LZMA2
     (Input      : Byte_Array;
      Entry_Name : String;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z LZMA2 archive and emit supported file
   --  metadata. When Metadata.Is_Directory is True, Input is ignored and a
   --  header-only directory entry is emitted.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Metadata optional file metadata emitted into the 7z file record
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_PPMd
     (Input      : Byte_Array;
      Entry_Name : String;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z archive containing one PPMd-coded file
   --  entry. The archive container and PPMd payload are written in-process
   --  using a deterministic PPMd stream selected from verified candidates
   --  accepted by this crate's native extractor. The generated archive is self-verified with the
   --  native extractor before Ok is returned. This function does not call a
   --  local 7z executable.
   --  Explicit metadata overloads emit supported modification times and
   --  Windows attributes for file entries and header-only directory entries.
   --  Solid blocks and encryption are not emitted.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_PPMd
     (Input      : Byte_Array;
      Entry_Name : String;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z PPMd archive and emit supported file
   --  metadata. When Metadata.Is_Directory is True, Input is ignored and a
   --  header-only directory entry is emitted.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Metadata optional file metadata emitted into the 7z file record
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_Filtered
     (Input      : Byte_Array;
      Entry_Name : String;
      Filter     : Seven_Zip_Filter_Method;
      Codec      : Seven_Zip_Codec_Method := Seven_Zip_Codec_LZMA;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native single-entry .7z archive whose folder is a
   --  non-encrypted two-coder chain: terminal compression Codec followed by
   --  the reversible 7z Filter. This produces compressed filtered archives
   --  such as BCJ+LZMA, BCJ+LZMA2, or Delta+Deflate without calling a local 7z
   --  executable. For Seven_Zip_Filter_Delta this overload uses distance 1.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Filter reversible 7z pre-filter to apply before compression
   --  @param Codec terminal compression coder for the filtered bytes
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_Filtered
     (Input          : Byte_Array;
      Entry_Name     : String;
      Filter         : Seven_Zip_Filter_Method;
      Codec          : Seven_Zip_Codec_Method;
      Delta_Distance : Positive;
      Metadata       : Seven_Zip_Entry_Metadata;
      Status         : out Status_Code) return Byte_Array;
   --  Metadata and Delta-distance overload for Seven_Zip_Filtered. The
   --  Delta_Distance parameter is used only for Seven_Zip_Filter_Delta and
   --  must be in 1 .. 256; other filters ignore it. When Metadata.Is_Directory
   --  is True, Input and the filter chain are ignored and a header-only
   --  directory entry is emitted.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Filter reversible 7z pre-filter to apply before compression
   --  @param Codec terminal compression coder for the filtered bytes
   --  @param Delta_Distance Delta filter distance, 1 .. 256
   --  @param Metadata optional file metadata emitted into the 7z file record
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_Compress_Graph
     (Input : Byte_Array;
      Entry_Name : String;
      Coders : Seven_Zip_Graph_Coder_Array;
      Bind_Pairs : Seven_Zip_Bind_Pair_Array;
      Status : out Status_Code;
      Metadata : Seven_Zip_Entry_Metadata := No_Seven_Zip_Entry_Metadata) return Byte_Array;
   --  Execute a connected folder graph in reverse from its single unbound output.
   --  The writer infers packed stream order, lengths and checksums from the plain bytes.
   --  @param Input uncompressed entry
   --  @param Entry_Name archive path
   --  @param Coders decoder descriptors in folder order
   --  @param Bind_Pairs zero-based decoder input and output connections
   --  @param Status Ok on success, Unsupported_Method for invalid graphs, or a codec error
   --  @param Metadata optional entry metadata, directories ignore the graph
   --  @return complete archive on success or an empty array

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
      Status         : out Status_Code) return Byte_Array;
   --  Write a native single-entry .7z archive from a caller-supplied
   --  non-encrypted method graph and already packed stream bytes. This is a
   --  low-level container writer: it emits the 7z folder, bind pairs, packed
   --  stream indices, sizes, CRCs, file metadata, and signature/start headers;
   --  callers are responsible for supplying Packed_Data that actually matches
   --  the declared graph. Coder properties are the same defaults used by the
   --  built-in writers, except Delta_Distance on Delta coders. When
   --  Metadata.Is_Directory is True, graph data is ignored and a header-only
   --  directory entry is emitted.
   --  @param Packed_Data concatenated packed streams, in PackInfo order
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Coders ordered folder coder graph
   --  @param Bind_Pairs zero-based 7z bind pairs to emit
   --  @param Packed_Streams zero-based packed stream indices to emit
   --  @param Pack_Sizes size of each packed stream in Packed_Data order
   --  @param Unpack_Sizes one unpack size for each coder output stream
   --  @param Unpacked_CRC CRC32 of the final uncompressed entry payload
   --  @param Metadata optional file metadata emitted into the 7z file record
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   procedure Seven_Zip_Stored_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code);
   --  Encode one file or directory as a native .7z archive containing a stored
   --  file entry or a header-only directory entry.
   --  The archive is written in-process with the same Copy-coder limitations
   --  as Seven_Zip_Stored.
   --  @param Input_Path source file or directory to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_Deflate_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Mode        : Compression_Mode;
      Status      : out Status_Code);
   --  Encode one file or directory as a native .7z archive containing a
   --  Deflate-compressed file entry or a header-only directory entry.
   --  @param Input_Path source file or directory to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Mode raw-Deflate compression mode for the packed payload
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_Deflate_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Level       : Compression_Level;
      Status      : out Status_Code);
   --  Encode one file or directory as a native .7z archive containing a
   --  Deflate-compressed file entry or a header-only directory entry using
   --  broad compression Level.
   --  @param Input_Path source file or directory to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Level broad raw-Deflate compression-effort policy
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_Deflate_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code);
   --  Encode one file or directory as a native .7z archive containing a
   --  Deflate-compressed file entry or a header-only directory entry using Auto
   --  compression mode.
   --  @param Input_Path source file or directory to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_LZMA_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code);
   --  Encode one file or directory as a native .7z archive containing an
   --  LZMA-coded file entry or a header-only directory entry.
   --  @param Input_Path source file or directory to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_BZip2_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code);
   --  Encode one file or directory as a native .7z archive containing a
   --  BZip2-coded file entry or a header-only directory entry.
   --  @param Input_Path source file or directory to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_LZMA2_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code);
   --  Encode one file or directory as a native .7z archive containing an
   --  LZMA2-coded file entry or a header-only directory entry using valid LZMA2
   --  chunks, including compressed chunks when useful.
   --  @param Input_Path source file or directory to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_Stored_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code);
   --  Encode several paths as one native .7z archive containing stored file
   --  entries and no-stream directory entries. Input_Paths and Entry_Names
   --  are parallel arrays and must have the same nonzero length, and entry
   --  names must identify distinct paths after Entry_Path_Name conversion.
   --  Only directories may end in a path separator. Files cannot be parents
   --  of other entries. Ordinary files are written in-process as one
   --  solid 7z Copy-coder folder with one substream per file; compressed
   --  LZMA/LZMA2 and encryption are not emitted by this writer. Supported
   --  source modification times and Windows attributes are preserved when
   --  available.
   --  @param Input_Paths source files or directories to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Names archive entry names, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Codec       : Seven_Zip_Codec_Method;
      Status      : out Status_Code;
      Workers     : Compression_Workers := 1; Limits : Archive_Limits := (others => <>);
      Cancel      : access function return Boolean := null; Preserve_POSIX : Boolean := False);
   --  Write independent folders in input order. Each worker spools its packed
   --  output until the ordered merge. The header and catalogue stay in memory.
   --  @param Input_Paths files to read in archive order
   --  @param Output_Path destination file replaced on successful completion
   --  @param Entry_Names safe archive names corresponding to Input_Paths
   --  @param Codec compression method for each 7z folder
   --  @param Status Ok on success or the failure code
   --  @param Workers maximum concurrent jobs, one for serial processing
   --  @param Limits operation quotas, including scratch and worker reservations
   --  @param Cancel optional cancellation predicate checked between batches and before publication
   --  @param Preserve_POSIX store Linux numeric ownership, user xattrs, ACLs and hard-link groups

   procedure Seven_Zip_Deflate_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Mode        : Compression_Mode;
      Status      : out Status_Code);
   --  Encode several paths as one native .7z archive containing Deflate-packed
   --  file entries and no-stream directory entries. Input_Paths and
   --  Entry_Names are parallel arrays and must have the same nonzero length,
   --  and entry names must be distinct. Each ordinary file is packed
   --  independently with raw Deflate; solid compression and encryption are
   --  not emitted. Supported source modification times and Windows attributes
   --  are preserved when available.
   --  @param Input_Paths source files or directories to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Names archive entry names, without NUL characters
   --  @param Mode raw-Deflate compression mode for each packed payload
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_Deflate_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Level       : Compression_Level;
      Status      : out Status_Code);
   --  Encode several paths as one native .7z archive containing Deflate-packed
   --  file entries and no-stream directory entries using broad compression
   --  Level. Supported source metadata is preserved like the Compression_Mode
   --  overload.
   --  @param Input_Paths source files or directories to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Names archive entry names, without NUL characters
   --  @param Level broad raw-Deflate compression-effort policy
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_Deflate_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code);
   --  Encode several paths as one native .7z archive containing Deflate-packed
   --  file entries and no-stream directory entries using Auto compression
   --  mode. Supported source metadata is preserved like the Compression_Mode
   --  overload.
   --  @param Input_Paths source files or directories to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Names archive entry names, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_BZip2_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code);
   --  Encode several paths as one native .7z archive containing BZip2-packed
   --  file entries and no-stream directory entries. Input_Paths and
   --  Entry_Names are parallel arrays and must have the same nonzero length,
   --  and entry names must be distinct. Each ordinary file is packed
   --  independently with BZip2; solid compression and encryption are not
   --  emitted. Supported source modification times and Windows attributes are
   --  preserved when available.
   --  @param Input_Paths source files or directories to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Names archive entry names, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_LZMA_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code);
   --  Encode several paths as one native .7z archive containing LZMA-coded
   --  file entries and no-stream directory entries. Input_Paths and
   --  Entry_Names are parallel arrays and must have the same nonzero length,
   --  and entry names must be distinct. Each ordinary file is packed
   --  independently with the native LZMA coder using the library default
   --  lc/lp/pb and dictionary properties; solid compression and encryption
   --  are not emitted. Supported source modification times and Windows
   --  attributes are preserved when available.
   --  @param Input_Paths source files or directories to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Names archive entry names, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_LZMA2_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code);
   --  Encode several paths as one native .7z archive containing LZMA2-coded
   --  file entries and no-stream directory entries. Input_Paths and
   --  Entry_Names are parallel arrays and must have the same nonzero length,
   --  and entry names must be distinct. Each ordinary file is packed
   --  independently with valid LZMA2 chunks, including compressed chunks when
   --  useful; solid compression and encryption are not emitted. Supported
   --  source modification times and Windows attributes are preserved when
   --  available.
   --  @param Input_Paths source files or directories to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Names archive entry names, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_PPMd_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code);
   --  Encode several paths as one native .7z archive containing PPMd-coded
   --  file entries and no-stream directory entries. Input_Paths and
   --  Entry_Names are parallel arrays and must have the same nonzero length,
   --  and entry names must be distinct. Each ordinary file is packed
   --  independently with the deterministic verified PPMd writer accepted by this
   --  crate's extractor. The writer selects among verified stock-compatible
   --  PPMd candidates, repeated/periodic PPMd forms, and a verified native root
   --  context fallback; solid compression and encryption are not emitted.
   --  Supported source modification times and
   --  Windows attributes are preserved when available.
   --  @param Input_Paths source files or directories to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Names archive entry names, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_LZMA_Solid_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code);
   --  Like Seven_Zip_LZMA_Files but SOLID: all ordinary files are
   --  concatenated and compressed into a single LZMA folder, with per-file
   --  substream sizes and CRCs, for a better ratio across many small files.
   --  Stock 7z reads the result and our extractor round-trips it.
   --  @param Input_Paths source files or directories to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Names archive entry names, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_LZMA2_Solid_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code);
   --  Solid LZMA2 multi-file archive (see Seven_Zip_LZMA_Solid_Files).
   --  @param Input_Paths source files or directories to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Names archive entry names, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_PPMd_Solid_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Status      : out Status_Code);
   --  Solid PPMd multi-file archive (see Seven_Zip_LZMA_Solid_Files). PPMd
   --  benefits most from solid mode since its model carries across files.
   --  @param Input_Paths source files or directories to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Names archive entry names, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_LZMA_Encrypted_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Password    : String;
      Status      : out Status_Code);
   --  Solid, AES-256-encrypted multi-file .7z: all ordinary files are
   --  concatenated, LZMA-compressed, and AES-256 encrypted into one
   --  [AES -> LZMA] folder with per-file substream sizes and CRCs. Read by
   --  stock 7z (and Extract_Seven_Zip) with the password.
   --  @param Input_Paths source files or directories to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Names archive entry names, without NUL characters
   --  @param Password the archive password
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_LZMA2_Encrypted_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Password    : String;
      Status      : out Status_Code);
   --  Solid AES-256-encrypted LZMA2 multi-file .7z
   --  (see Seven_Zip_LZMA_Encrypted_Files).
   --  @param Input_Paths source files or directories to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Names archive entry names, without NUL characters
   --  @param Password the archive password
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Seven_Zip_PPMd_Encrypted_Files
     (Input_Paths : Text_Array;
      Output_Path : String;
      Entry_Names : Text_Array;
      Password    : String;
      Status      : out Status_Code);
   --  Solid AES-256-encrypted PPMd multi-file .7z
   --  (see Seven_Zip_LZMA_Encrypted_Files).
   --  @param Input_Paths source files or directories to archive
   --  @param Output_Path path that receives the .7z archive
   --  @param Entry_Names archive entry names, without NUL characters
   --  @param Password the archive password
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   function Seven_Zip_Stored
     (Input      : Byte_Array;
      Entry_Name : String;
      Metadata   : Seven_Zip_Entry_Metadata;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a native .7z Copy-coder entry with supported per-entry
   --  metadata. This overload emits modification FILETIME and raw Windows
   --  attributes when the corresponding Has_* fields are True. When
   --  Metadata.Is_Directory is True, it emits a header-only directory entry
   --  and ignores Input.
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Metadata metadata to emit for the file entry
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Extract_Seven_Zip_Stored
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code) return Byte_Array;
   --  Extract one file from a native .7z archive that uses the Copy-coder
   --  layout emitted by Seven_Zip_Stored/Seven_Zip_Stored_Files or the
   --  Deflate layout emitted by Seven_Zip_Deflate/Seven_Zip_Deflate_Files,
   --  Deflate64 streams, native BZip2 streams, native LZMA streams, native LZMA2
   --  compressed/uncompressed chunk streams, and the supported native PPMd
   --  extraction subset for empty streams with or without range headers,
   --  repeated-symbol, simple root-symbol, periodic-prefix, stock-7z
   --  non-solid multi-block streams with LZMA encoded headers, stock-7z
   --  no-stream empty-file entries, stock-7z BCJ+PPMd filter chains, and
   --  BCJ2 graphs with Copy, PPMd, or supported main pre-coders. Broader PPMd entries
   --  fail closed with a non-Ok status. The PPMd model table is allocated
   --  from the archive's declared PPMd memory and requested output size rather
   --  than a fixed stream-independent context cap. Supported extraction
   --  also accepts encoded headers, solid substreams, BCJ2 graph layouts with
   --  supported main-stream pre-coders, and bounded linear filter chains made
   --  from supported single-input coders and supported branch/Delta filters,
   --  including standard zero-based,
   --  reverse-linear, reordered zero-based, and legacy one-based linear bind
   --  pairs.
   --  Header CRC, packed CRC, unpacked CRC, method, size, and UTF-16LE entry
   --  names are verified.
   --  Archives with duplicate matching entry names are rejected. Broader non-PPMd
   --  7z archives fail closed with a non-Ok status. Byte-array extraction
   --  returns payload bytes only; file helpers restore supported per-entry
   --  directories, modification times, and read-only attributes.
   --  @param Archive_Image complete .7z archive image
   --  @param Entry_Name expected archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return extracted payload when Status is Ok

   function Extract_Seven_Zip
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code) return Byte_Array;
   --  Neutral extractor name. It extracts the supported native Copy-coder,
   --  Deflate, Deflate64, BZip2, LZMA, LZMA2, supported native PPMd, solid substream,
   --  multiple connected BCJ2 merges with supported coders before and after them,
   --  and linear filter chains.
   --  The reader resolves external folder and file metadata and partial CRC masks.
   --  The supported bindings include
   --  standard zero-based, reverse-linear, reordered zero-based, and legacy
   --  one-based linear bind pairs. Broader
   --  unsupported 7z methods fail closed with a non-Ok status.
   --  @param Archive_Image complete .7z archive image
   --  @param Entry_Name expected archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return extracted payload when Status is Ok

   function Seven_Zip_BCJ2
     (Input      : Byte_Array;
      Entry_Name : String;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a one-file .7z using the BCJ2 x86 branch filter
   --  (method 0303011B), stored uncompressed as the four BCJ2 streams, exactly
   --  as stock "7z a -m0=BCJ2". Read back by stock 7z and by Extract_Seven_Zip.
   --  @param Input uncompressed file payload (typically x86 machine code)
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Seven_Zip_LZMA_Encrypted
     (Input      : Byte_Array;
      Entry_Name : String;
      Password   : String;
      Status     : out Status_Code) return Byte_Array;
   --  Encode Input as a one-file .7z whose payload is LZMA-compressed then
   --  AES-256 (7zAES) encrypted with the given UTF-8 password. The result is read by
   --  stock 7z (and by Extract_Seven_Zip with the password).
   --  @param Input uncompressed file payload
   --  @param Entry_Name archive entry name, without NUL characters
   --  @param Password the archive password
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return .7z archive image when Status is Ok

   function Extract_Seven_Zip
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Password      : String;
      Status        : out Status_Code) return Byte_Array;
   --  As Extract_Seven_Zip, but supplies a password for AES-256 (7zAES)
   --  encrypted folders. A wrong password surfaces as Invalid_Checksum.
   --  @param Archive_Image complete .7z archive image
   --  @param Entry_Name expected archive entry name, without NUL characters
   --  @param Password the archive password
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return extracted payload when Status is Ok

   function Read_Seven_Zip_Volumes
     (First_Volume_Path : String;
      Status            : out Status_Code) return Byte_Array;
   --  Join a multi-volume .7z: read First_Volume_Path (e.g. "a.7z.001") and
   --  successive volumes (.002, .003, ...) and return the concatenated archive
   --  image, ready for Extract_Seven_Zip.
   --  @param First_Volume_Path path of the first volume (suffix ".001")
   --  @param Status Ok on success, otherwise a deterministic failure code
   --  @return the reassembled .7z image when Status is Ok

   procedure Write_Seven_Zip_Volumes
     (Archive     : Byte_Array;
      Base_Path   : String;
      Volume_Size : Positive;
      Status      : out Status_Code);
   --  Split a .7z archive image into fixed-size volumes Base_Path & ".001",
   --  ".002", ... (the 7z multi-volume layout that stock 7z reads).
   --  @param Archive the complete .7z image
   --  @param Base_Path output base path (e.g. "out.7z"); volumes append .NNN
   --  @param Volume_Size maximum bytes per volume
   --  @param Status Ok on success, otherwise a deterministic failure code

   function List_Seven_Zip_Volumes
     (Volume_Paths : Text_Array; Password : String; Status : out Status_Code) return Archive_Entry_Array;
   --  Read the catalogue across volume boundaries.
   --  @param Volume_Paths all parts in order
   --  @param Password archive password or empty
   --  @param Status result of the operation
   --  @return archive catalogue

   procedure Extract_Seven_Zip_Volumes_To_File
     (Volume_Paths : Text_Array; Entry_Name, Output_Path, Password : String; Status : out Status_Code);
   --  Extract a member from an ordered set without joining the volumes.
   --  @param Volume_Paths all parts in order
   --  @param Entry_Name archive member name
   --  @param Output_Path staged destination file
   --  @param Password archive password or empty
   --  @param Status result of the operation

   function Extract_Seven_Zip_Volumes
     (First_Volume_Path : String;
      Entry_Name        : String;
      Password          : String;
      Status            : out Status_Code) return Byte_Array;
   --  Seek across numbered volumes and return only the selected member.
   --  Pass "" as Password for unencrypted archives.
   --  @param First_Volume_Path path of the first volume (suffix ".001")
   --  @param Entry_Name expected archive entry name
   --  @param Password archive password, or "" if not encrypted
   --  @param Status Ok on success, otherwise a deterministic failure code
   --  @return extracted payload when Status is Ok

   function Encrypt_Seven_Zip_Header
     (Archive  : Byte_Array;
      Password : String;
      Status   : out Status_Code) return Byte_Array;
   --  Re-wrap any .7z image so its header is AES-256 encrypted (7z "mhe=on"):
   --  the plain header is LZMA-compressed then AES-encrypted into a
   --  kEncodedHeader [AES -> LZMA] folder, hiding file names and structure.
   --  Composes with every writer (e.g. Seven_Zip_LZMA_Encrypted output).
   --  Stock 7z and Extract_Seven_Zip (with the password) read the result.
   --  @param Archive a complete .7z image produced by one of the writers
   --  @param Password the archive password (also used for the data, by convention)
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return the .7z image with an encrypted header when Status is Ok

   procedure Encrypt_Seven_Zip_File_Header
     (Archive_Path : String;
      Password     : String;
      Status       : out Status_Code);
   --  Encrypt_Seven_Zip_Header for an archive file of any size, in its place:
   --  the packed data stays where it is and only the header is read and
   --  written anew. A failure part way leaves a file that is no archive, so
   --  call it for one that is not published yet.
   --  @param Archive_Path a complete .7z file with a plain header
   --  @param Password the archive password (also used for the data, by convention)
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   function Extract_Seven_Zip_Metadata
     (Archive_Image : Byte_Array;
      Entry_Name    : String;
      Status        : out Status_Code) return Seven_Zip_Entry_Metadata;
   --  Decode metadata for one selected entry using the same native 7z parser
   --  and verification policy as Extract_Seven_Zip. Status is Ok only when
   --  the entry is supported and verified. On failure, return
   --  No_Seven_Zip_Entry_Metadata.
   --  @param Archive_Image complete .7z archive image
   --  @param Entry_Name expected archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code
   --  @return decoded 7z entry metadata when Status is Ok

   procedure Extract_Seven_Zip_Stored_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code);
   --  Extract one file from a supported native Copy-coder, Deflate, Deflate64, BZip2,
   --  LZMA, LZMA2, or supported native PPMd .7z archive into Output_Path. This
   --  is the file helper for Extract_Seven_Zip_Stored. Directory entries
   --  create Output_Path as a directory. Missing parent directories for
   --  Output_Path are created before writing files or directories. If the
   --  archive entry has supported modification time or read-only metadata,
   --  Output_Path receives it.
   --  @param Input_Path source .7z archive
   --  @param Output_Path path that receives the extracted payload
   --  @param Entry_Name expected archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Extract_Seven_Zip_Stored_Files
     (Input_Path   : String;
      Output_Dir   : String;
      Entry_Names  : Text_Array;
      Status       : out Status_Code);
   --  Extract selected entries from a supported native Copy-coder, Deflate,
   --  BZip2, LZMA, LZMA2, or supported native PPMd .7z archive into Output_Dir.
   --  Output_Dir must be non-empty.
   --  Entry_Names are interpreted as relative output paths and must be distinct; absolute
   --  paths, empty path segments, "." segments, ".." segments, backslashes,
   --  and drive-style names are rejected before any extraction. Requested
   --  payloads are all verified before any output file is written. Needed
   --  parent directories below Output_Dir are created. Supported per-entry
   --  directories, modification times, and read-only attributes are restored
   --  after each output path is created.
   --  @param Input_Path source .7z archive
   --  @param Output_Dir destination directory
   --  @param Entry_Names archive entry names to extract
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Extract_Seven_Zip_File
     (Input_Path  : String;
      Output_Path : String;
      Entry_Name  : String;
      Status      : out Status_Code);
   --  Neutral file extractor name. It uses Extract_Seven_Zip semantics;
   --  missing parent directories for Output_Path are created before writing
   --  files or directories. Unsupported 7z methods fail closed with a non-Ok
   --  status.
   --  @param Input_Path source .7z archive
   --  @param Output_Path path that receives the extracted payload
   --  @param Entry_Name expected archive entry name, without NUL characters
   --  @param Status set to Ok on success, otherwise a deterministic failure code

   procedure Extract_Seven_Zip_Files
     (Input_Path   : String;
      Output_Dir   : String;
      Entry_Names  : Text_Array;
      Status       : out Status_Code);
   --  Neutral file-list extractor name. It uses Extract_Seven_Zip semantics
   --  for each selected entry; unsupported 7z methods fail closed with a
   --  non-Ok status. All entries are checked before any is written, so a list
   --  that spans several folders decodes each of them twice. Memory use does
   --  not grow with the archive or the files; the current folder is spooled to
   --  a temporary file.
   --  @param Input_Path source .7z archive
   --  @param Output_Dir destination directory
   --  @param Entry_Names archive entry names to extract
   --  @param Status set to Ok on success, otherwise a deterministic failure code

private
   Invalid_Read_Count : exception;
   procedure Check_Read_Count (Count, Capacity : Natural);
   type XZ_Session_Data;
   type XZ_Session_Access is access XZ_Session_Data;
   type XZ_Session is new Ada.Finalization.Limited_Controlled with record
      Stats : XZ_Statistics;
      Data : XZ_Session_Access;
   end record;
   overriding procedure Finalize (Session : in out XZ_Session);
   type XZ_Block_Info is record
      Stream : Positive;
      Start, Position, Packed, Plain : Interfaces.Unsigned_64;
      Check : Byte;
   end record;
   type XZ_Buffer is access Byte_Array;
   type XZ_Scan_State is record
      Next, Plain, Unpadded : Natural := 0;
   end record;

   type XZ_Pool_Data;
   type XZ_Pool_Access is access XZ_Pool_Data;
   type XZ_Worker_Pool is new Ada.Finalization.Limited_Controlled with record
      Data : XZ_Pool_Access;
   end record;
   overriding procedure Finalize (Pool : in out XZ_Worker_Pool);
   type XZ_Filter_Phase is
     (Inactive, Header, Block_Data, Chunk_Data, Check_Data, Index_Data, Between_Streams, Compressing, Raw_Done);
   type XZ_Filter_State is record
      Seed_Length : Natural := 0;
      Early : Boolean := False;
      Input_Total, Output_Total, Decoded : Interfaces.Unsigned_64 := 0;
      Alignment_Skip : Natural range 0 .. 15 := 0;
      Phase : XZ_Filter_Phase := Inactive;
      Raw, Single, Closing, Boundary, Index_Output : Boolean := False;
      Padding, Zeros, First, Header_Size, Window, Filter_Count : Natural := 0;
      Packed, Expected_Packed, Expected_Plain : Interfaces.Unsigned_64 := 0;
      Filters : XZ_Filter_Array (1 .. 3) := [others => (XZ_Delta, 1, 0)];
      Profile : XZ_Profile;
      Settings : XZ_Options;
      Tuning : XZ_Tuning;
      Check : XZ_Check := XZ_CRC32;
      Block_Size : XZ_Block_Size := 1;
      Index_Size : Positive := 1;
      Remaining, Dictionary_Limit : Interfaces.Unsigned_64 := 0;
      Used, Need, Pending, Sent, Records, Count : Natural := 0;
      Scan : XZ_Scan_State;
      Id : Byte := 0;
      Base : System.Address := System.Null_Address;
   end record;
   type XZ_Decoder_Workspace is new Ada.Finalization.Limited_Controlled with record
      Buffer : XZ_Buffer;
   end record;
   overriding procedure Finalize (Workspace : in out XZ_Decoder_Workspace);

   type XZ_Buffers is array (Compression_Workers) of XZ_Buffer;
   type XZ_Stamps is array (Compression_Workers) of Interfaces.Unsigned_64;
   type XZ_Cache_Keys is array (Compression_Workers) of Natural;
   protected type XZ_Index_Lock is
      entry Lock;
      procedure Unlock;
   private
      Busy : Boolean := False;
   end XZ_Index_Lock;
   type XZ_Checkpoint_Reader is new Ada.Finalization.Limited_Controlled with record
      Source, Table : Ada.Streams.Stream_IO.File_Type;
      Source_Read, Directory_Read : XZ_Read_At;
      Lock : XZ_Index_Lock;
      Ready, Incremental : Boolean := False;
      Cache : XZ_Buffer;
      Slot : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Size, Bytes, Step, Total, Records, Source_Size, Budget, Reserved : Interfaces.Unsigned_64 := 0;
   end record;
   overriding procedure Finalize (Reader : in out XZ_Checkpoint_Reader);
   type XZ_Seek_Index is new Ada.Finalization.Limited_Controlled with record
      File : Ada.Streams.Stream_IO.File_Type;
      Blocks : XZ_Table_Access;
      Directory : XZ_Stream_Access;
      Disk : Ada.Streams.Stream_IO.File_Type;
      Disk_Mutex, Mutex : XZ_Index_Lock;
      Paged : Boolean := False;
      Row_Start, Last_End : Interfaces.Unsigned_64 := 0;
      Ahead : Natural := 0;
      Readers : Natural := 0;
      Reserved : Interfaces.Unsigned_64 := 0;
      Snapshot : XZ_Buffer;
      Borrowed : Boolean := False;
      Remote : XZ_Read_At;
      Storage : XZ_Cache_Buffer;
      Policy : XZ_Eviction := FIFO;
      Clock : Interfaces.Unsigned_64 := 0;
      Stamps : XZ_Stamps := [others => 0];
      Slots : Compression_Workers := 16;
      Streams : Natural := 0;
      History, Cache : XZ_Buffers;
      Keys : XZ_Cache_Keys := [others => 0];
      Cache_Limit, Cached : Interfaces.Unsigned_64 := 0;
      Stats : XZ_Statistics;
      Reading : Boolean := False;
      Count : Natural := 0;
      Total, Budget : Interfaces.Unsigned_64 := 0;
      Ready : Boolean := False;
   end record;
   overriding procedure Finalize (Index : in out XZ_Seek_Index);

   --  A binary tree needs two links per position plus the hash table.
   subtype XZ_Link_Index is Long_Long_Integer range 0 .. Long_Long_Integer'Last;
   type XZ_Positions is array (XZ_Link_Index range <>) of Natural;
   type XZ_Positions_Access is access XZ_Positions;
   type XZ_Work_Access is access XZ_Workspace;
   type XZ_Part_Work is array (Compression_Workers) of XZ_Work_Access;
   type XZ_Workspace is new Ada.Finalization.Limited_Controlled with record
      Stats : XZ_Block_Statistics;
      Children : XZ_Part_Work;
      Positions : XZ_Positions_Access;
      Models : XZ_Buffer;
   end record;
   overriding procedure Finalize (Workspace : in out XZ_Workspace);

   procedure XZ_Wide_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Interfaces.Unsigned_64; Decoded_Size : out Interfaces.Unsigned_64;
      Status : out Status_Code;
      Max_Block_Bytes : Interfaces.Unsigned_64; Max_Index_Bytes : Natural := Natural'Last;
      History : access Byte_Array := null;
      Expected : Interfaces.Unsigned_64 := 0; Check_Id : Byte := 0;
      Workers : Compression_Workers := 1; Cancel : access function return Boolean := null;
      Progress : access function (Input_Bytes, Output_Bytes : Interfaces.Unsigned_64)
        return Boolean := null;
      Max_Dictionary_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Diagnostic : access XZ_Diagnostic := null;
      Failure_Stage : access XZ_Failure_Stage := null;
      Counters : access XZ_Decode_Counters := null);
   type Zstd_Context is abstract tagged limited null record;
   type Zstd_Context_Access is access Zstd_Context'Class;
   type Zstd_Dictionary_Set is new Ada.Finalization.Controlled with record
      Head : Zstd_Context_Access;
   end record;
   overriding procedure Adjust (Dictionaries : in out Zstd_Dictionary_Set);
   overriding procedure Finalize (Dictionaries : in out Zstd_Dictionary_Set);
   type Zstd_Seek_Index is new Ada.Finalization.Limited_Controlled with record
      Context : Zstd_Context_Access;
   end record;
   overriding procedure Finalize (Index : in out Zstd_Seek_Index);

   type Zstd_Workspace is new Ada.Finalization.Limited_Controlled with record
      Context : Zstd_Context_Access;
   end record;
   overriding procedure Finalize (Workspace : in out Zstd_Workspace);

   type Zstd_Async is new Ada.Finalization.Limited_Controlled with record
      Context : Zstd_Context_Access;
   end record;
   overriding procedure Finalize (Job : in out Zstd_Async);

   type Filter_Phase is (Filter_Active, Filter_Draining, Filter_Ended, Filter_Failed);
   type Zstd_Filter is new Ada.Finalization.Limited_Controlled with record
      Context : Zstd_Context_Access;
      Phase : Filter_Phase := Filter_Active;
      --  Borrow the decoder's pending slice until the next transfer.
      --  Next is inclusive, Stop exclusive. Both are zero without a view.
      History : access constant Byte_Array;
      Next, Stop : Natural := 0;
   end record;
   overriding procedure Finalize (Filter : in out Zstd_Filter);
   function Zstd_Stream_End (Filter : Zstd_Filter) return Boolean is (Filter.Phase = Filter_Ended);

   type GZip_Metadata is record
      Has_Name    : Boolean := False;
      Has_Comment : Boolean := False;
      Has_MTime   : Boolean := False;
      Has_OS      : Boolean := False;
      Has_XFL     : Boolean := False;
      Has_Extra   : Boolean := False;
      Header_CRC  : Boolean := False;
      Name        : Ada.Strings.Unbounded.Unbounded_String;
      Comment     : Ada.Strings.Unbounded.Unbounded_String;
      Extra       : Ada.Strings.Unbounded.Unbounded_String;
      MTime       : Interfaces.Unsigned_32 := 0;
      OS          : Byte := 255;
      XFL         : Byte := 0;
      Header_Len  : Natural := 0;
      Valid       : Boolean := True;
   end record;

   type Compression_Filter_State is
     (Compression_Closed,
      Compression_Open,
      Compression_Failed,
      Compression_Ended);

   Max_Compress_Block_Size  : constant Natural := 65_535;
   Max_Dynamic_Pending_Bits : constant Natural := 700_000;

   type Dynamic_Bit_Buffer is
     array (Natural range 0 .. Max_Dynamic_Pending_Bits - 1) of Boolean;
   --  A bit each: 87.5 KiB, where a byte each made every compression filter
   --  700 KiB -- most of a 1 MiB thread stack -- and each block clear 700 KiB.
   for Dynamic_Bit_Buffer'Component_Size use 1;

   History_Size : constant := 32_768;
   type Compression_Scratch (First : Positive) is record
      Block : Byte_Array (First .. History_Size + Max_Compress_Block_Size);
      Dynamic_Bits : Dynamic_Bit_Buffer;
   end record;
   type Scratch_Access is access Compression_Scratch;

   --  SPARK helpers inspect the filter's scalar state only. Hide controlled
   --  storage behind a limited view so they can still use the full filter.
   package Scratch_Storage with SPARK_Mode => On is
      type Scratch_Owner is tagged limited private;
      function Data (Owner : Scratch_Owner) return Scratch_Access with SPARK_Mode => Off, Inline;
      procedure Ensure_Allocated (Owner : in out Scratch_Owner; History : Boolean := False)
        with SPARK_Mode => Off;
      procedure Release (Owner : in out Scratch_Owner) with SPARK_Mode => Off;
   private
      pragma SPARK_Mode (Off);
      type Scratch_Owner is new Ada.Finalization.Limited_Controlled with record
         Buffer : Scratch_Access;
      end record;
      overriding procedure Finalize (Owner : in out Scratch_Owner);
   end Scratch_Storage;

   type Stored_Compress_State is
     (Need_Zlib_Header_0,
      Need_Zlib_Header_1,
      Need_Zlib_DICTID_0,
      Need_Zlib_DICTID_1,
      Need_Zlib_DICTID_2,
      Need_Zlib_DICTID_3,
      Need_GZip_ID1,
      Need_GZip_ID2,
      Need_GZip_CM,
      Need_GZip_FLG,
      Need_GZip_MTIME_0,
      Need_GZip_MTIME_1,
      Need_GZip_MTIME_2,
      Need_GZip_MTIME_3,
      Need_GZip_XFL,
      Need_GZip_OS,
      Need_GZip_XLEN_0,
      Need_GZip_XLEN_1,
      Need_GZip_Extra,
      Need_GZip_Name,
      Need_GZip_Name_NUL,
      Need_GZip_Comment,
      Need_GZip_Comment_NUL,
      Need_GZip_HCRC_0,
      Need_GZip_HCRC_1,
      Collecting_Block,
      Emit_Block_Header,
      Emit_Flush_Block_Header,
      Emit_Len_0,
      Emit_Len_1,
      Emit_NLen_0,
      Emit_NLen_1,
      Emit_Block_Data,
      Fixed_Collecting_Block,
      Fixed_Emit_Block_Header,
      Fixed_Emit_Literals,
      Fixed_Emit_EOB,
      Fixed_Flush_Final_Byte,
      Dynamic_Collecting_Block,
      Dynamic_Emit_Pending_Bits,
      Dynamic_Flush_Final_Byte,
      Emit_Adler_0,
      Emit_Adler_1,
      Emit_Adler_2,
      Emit_Adler_3,
      Emit_GZip_CRC_0,
      Emit_GZip_CRC_1,
      Emit_GZip_CRC_2,
      Emit_GZip_CRC_3,
      Emit_GZip_ISIZE_0,
      Emit_GZip_ISIZE_1,
      Emit_GZip_ISIZE_2,
      Emit_GZip_ISIZE_3,
      Done);

   type Compression_Filter_Type is limited record
      State                : Compression_Filter_State := Compression_Closed;
      Header               : Header_Type := Zlib_Header;
      Mode                 : Compression_Mode := Auto;
      Level                : Compression_Level := Default_Level;
      Stored_Next          : Stored_Compress_State := Need_Zlib_Header_0;
      Scratch              : Scratch_Storage.Scratch_Owner;
      History_Count        : Natural range 0 .. History_Size := 0;
      Block_Count          : Natural := 0;
      Data_Index           : Natural := 0;
      Current_Final        : Boolean := False;
      Finish_Requested     : Boolean := False;
      Flush_Marker_Pending : Boolean := False;
      Adler_A              : Interfaces.Unsigned_32 := 1;
      Adler_B              : Interfaces.Unsigned_32 := 0;
      Dictionary_Set       : Boolean := False;
      Dictionary_ID        : Interfaces.Unsigned_32 := 0;
      CRC                  : Interfaces.Unsigned_32 := 16#FFFF_FFFF#;
      ISIZE                : Interfaces.Unsigned_32 := 0;
      Metadata             : GZip_Metadata :=
        (Has_Name    => False,
         Has_Comment => False,
         Has_MTime   => False,
         Has_OS      => False,
         Has_XFL     => False,
         Has_Extra   => False,
         Header_CRC  => False,
         Name        => Ada.Strings.Unbounded.Null_Unbounded_String,
         Comment     => Ada.Strings.Unbounded.Null_Unbounded_String,
         Extra       => Ada.Strings.Unbounded.Null_Unbounded_String,
         MTime       => 0,
         OS          => 255,
         XFL         => 0,
         Header_Len  => 0,
         Valid       => True);
      GZip_Header_CRC      : Interfaces.Unsigned_32 := 16#FFFF_FFFF#;
      Metadata_Index       : Natural := 1;
      Bit_Byte             : Ada.Streams.Stream_Element := 0;
      Bit_Index            : Natural range 0 .. 7 := 0;
      Pending_Bit_Byte     : Ada.Streams.Stream_Element := 0;
      Pending_Bit_Valid    : Boolean := False;
      Symbol_Code          : Natural := 0;
      Symbol_Bits_Left     : Natural := 0;
      Dynamic_Bit_Count    : Natural := 0;
      Dynamic_Bit_Index    : Natural := 0;
   end record;

   type Filter_State is (Closed, Open, Failed, Ended);

   type Filter_Type is limited record
      State       : Filter_State := Closed;
      Header      : Header_Type := Default;
      Input_Bits  : System.Address := System.Null_Address;
      Output      : System.Address := System.Null_Address;
      Decoder     : System.Address := System.Null_Address;
      GZip_Mode   : GZip_Member_Mode := Single_Member;
      Last_Status : Status_Code := Ok;
   end record;
end Zlib;
