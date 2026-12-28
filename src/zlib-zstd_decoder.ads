with Interfaces;
with Zlib.Heap_Bytes;
with Zlib.Zstd_Dictionaries;
with Zlib.Zstd_XXH64;
with Zlib.Zstd_Huffman;

package Zlib.Zstd_Decoder is
   --  Support level: private internal implementation.
   --  Pure-Ada zstd frame decoder.

   procedure Zstd_Decompress_Arena
     (Input : Byte_Array; Output : out Byte_Array; Arena : aliased in out Byte_Array;
      Produced : out Natural; Status : out Status_Code; Options : Zstd_Options := (others => <>));
   procedure Isolated_Block
     (Source : Byte_Array; Header : Natural; Window : Interfaces.Unsigned_64; Limit : Positive;
      SIMD : Boolean; Plain : out Byte_Array; Used : out Natural; Status : out Status_Code);

   procedure Inspect
     (Input : Byte_Array;
      Info : out Zstd_Frame_Info;
      Status : out Status_Code;
      Magicless : Boolean := False;
      Header_Only : Boolean := False);
   type State is limited private;
   procedure Prepare (D : in out State; Capacity : Positive; Spare_Blocks : Boolean := False);
   procedure Restart (D : in out State; Limit : Interfaces.Unsigned_64; Options : Zstd_Options);
   procedure Initialize
     (D : in out State; Max_Window_Bytes : Positive; Max_Output_Bytes : Interfaces.Unsigned_64;
      Dictionary : Byte_Array; Status : out Status_Code;
      Options : Zstd_Options := (others => <>));
   function Needed (D : State) return Natural with Inline_Always;
   function Complete (D : State) return Boolean;
   --  Process exactly Needed bytes. Output has room for a 128 KiB block.
   procedure Step
     (D : in out State; Data : Byte_Array; Output : out Byte_Array;
      Used : out Natural; Status : out Status_Code);

   --  A nonzero Start selects Used bytes in History until the next
   --  step. Otherwise the decoded bytes are in Fallback.
   function History (D : State) return access constant Byte_Array with Inline_Always;
   procedure Stream_Step
     (D : in out State; Data : Byte_Array; Fallback : out Byte_Array;
      Start, Used : out Natural; Status : out Status_Code);

   --  Write a whole block directly into Output when possible. Written
   --  advances only on success. Pending bytes still need to be copied
   --  from History or Fallback as for Stream_Step. A filter may
   --  supply Hash_On_Drain. When set, it must pass all pending bytes
   --  to Drain_Checked in order before processing another field.
   procedure Output_Step
     (D : in out State; Data : Byte_Array; Fallback : out Byte_Array;
      Output : in out Byte_Array; Written : in out Natural;
      Start, Pending : out Natural; Status : out Status_Code; Hash_On_Drain : access Boolean := null);

   procedure Drain_Checked (D : in out State; First : Positive; Part : out Byte_Array);

   type Edge_Set is array (0 .. 4095) of Boolean with Pack;
   procedure Decode_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Window_Bytes : Positive;
      Status : out Status_Code;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>);
      Budget : access Zstd_Options := null;
      Coverage : access Edge_Set := null);

   procedure Decode_Frame
     (Input : Byte_Array; Output : in out Heap_Bytes.Holder;
      Limit, Max_Window_Bytes : Natural; Dictionary : Byte_Array; Options : Zstd_Options;
      Written : out Natural; Status : out Status_Code);
   --  Decode one inspected frame into bounded worker storage. The next
   --  block is staged immediately after the validated output prefix.

   function Decode
     (Payload : Byte_Array;
      Status  : out Status_Code;
      Max_Output_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Max_Window_Bytes : Positive := Natural'Last;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>);
      Coverage : access Edge_Set := null) return Byte_Array;
   --  Decode all frames atomically, returning an empty array on any failure.

private
   type Phase is (Signature, Skip_Size, Skip_Data, Descriptor, Frame_Header, Block_Header, Block_Data);
   type State is limited record
      Options : Zstd_Options;
      Frames_Left, Blocks_Left : Natural := Natural'Last;
      CPU_Left : Duration := 0.0;
      Stage : Phase := Signature;
      Need : Natural := 4;
      Isolated : Boolean := False;
      Linear : Boolean := False;
      Seen, Last, Check, Single, Have_Huff : Boolean := False;
      Width, ID_Size, Kind, Size : Natural := 0;
      Remaining, Total, Expected, Skip, Window_Size : Interfaces.Unsigned_64 := 0;
      Owned, Literal_Scratch : Heap_Bytes.Holder;
      Arena_Mode : Boolean := False;
      History : access Byte_Array;
      Filled : Natural := 0;
      Next, Window, Limit : Natural := 0;
      --  End of the preceding contiguous run in the callback history.
      Previous_End : Natural := 0;
      Hash : Zstd_XXH64.State;
      Repeats : Zstd_Dictionaries.Offsets := [1, 4, 8];
      Seq_Prev : Zstd_Dictionaries.Tables;
      Huff_Prev : Zstd_Huffman.Decode_Table;
      Dict : Heap_Bytes.Holder;
      Active : Heap_Bytes.Byte_Array_Access;
      Explicit : Boolean := False;
      Info : Zstd_Dictionaries.Description;
   end record;

   function Needed (D : State) return Natural is (D.Need);
   function History (D : State) return access constant Byte_Array is (D.History);
end Zlib.Zstd_Decoder;
