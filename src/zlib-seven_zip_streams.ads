with Zlib.Seven_Zip_Container;
with Interfaces;
with Zlib.Seven_Zip_Digests;

--  Support level: private internal implementation.
--  Shared grammar for listing and extraction. Keep method support checks
--  in extraction so unknown methods can still be catalogued.
private package Zlib.Seven_Zip_Streams is
   subtype U64 is Interfaces.Unsigned_64;
   type Layout is record
      Offset, Packed_Bytes : U64 := 0;
      Streams, Folders : Natural := 0;
   end record;

   --  Read MainStreamsInfo through the folder count. Listing can discard
   --  packed sizes. Extraction receives each size without an extra table.
   function Read_Layout
     (Header : Byte_Array; P : in out Natural; Info : out Layout;
      Save : access procedure (Index : Positive; Size : U64) := null;
      CRCs : out Seven_Zip_Digests.Checks.Vector) return Boolean;

   type Coder is record
      ID : Byte_Array (1 .. 15);
      Length : Natural;
      Explicit_Ports, Properties : Boolean;
      Inputs, Outputs : U64;
   end record;
   --  Leave P at the optional property length. The caller can skip or
   --  interpret properties without retaining a second copy of the header.
   function Read_Coder (Header : Byte_Array; P : in out Natural; Item : out Coder) return Boolean;

   function End_Section
     (Header : Byte_Array; P : in out Natural; Count : Natural;
      CRCs : out Seven_Zip_Digests.Checks.Vector) return Boolean;

   --  Consume optional SubStreamsInfo and the MainStreamsInfo terminator.
   --  Both callers retain their own tables and discard partial results on failure.
   function Parse_Substreams
     (Header : Byte_Array; P : in out Natural; Folders : Positive;
      Size_Of : not null access function (F : Positive) return U64;
      CRC_Of : not null access function (F : Positive) return Seven_Zip_Digests.Digest;
      Save_Size : not null access procedure (Index, Folder : Positive; Size : U64);
      Save_CRC : not null access procedure (Index : Positive; Value : Seven_Zip_Digests.Digest);
      Total : out Natural) return Boolean;

   type Folder_Indices is array (Positive range <>) of Natural;
   --  Resolve substream sizes and inherited digests through the FilesInfo
   --  count. All arrays are one-based and owned by the extraction tables.
   function Read_Substreams
     (Archive_Image : Byte_Array; Pos : in out Natural; Folder_Count : Positive;
      Unpack_Sizes : Seven_Zip_Container.U64_Array; Unpack_CRCs : Seven_Zip_Container.U32_Array;
      Unpack_CRC_Defined : Seven_Zip_Container.Boolean_Array;
      Substream_Sizes : in out Seven_Zip_Container.U64_Array; Substream_Folders : in out Folder_Indices;
      Substream_CRCs : in out Seven_Zip_Container.U32_Array;
      Substream_CRC_Defined : in out Seven_Zip_Container.Boolean_Array;
      Substream_Count : out Natural; Value : out U64) return Boolean;
end Zlib.Seven_Zip_Streams;
