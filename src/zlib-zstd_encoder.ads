private with Zlib.Zstd_Matches;
private with Zlib.Zstd_Output;
with Zlib.Zstd_Huffman;
with Zlib.Heap_Bytes;
with Zlib.Zstd_Dictionaries;
with Zlib.Zstd_XXH64;

package Zlib.Zstd_Encoder is
   --  Support level: private internal implementation.

   type State is limited private;
   procedure Reserve
     (E : in out State; Window : Positive; Optimize : Boolean := True;
      Two_Pass : Boolean := True; Large_Index : Boolean := True);
   procedure Block_Into
     (E : in out State; Input : Byte_Array; Flush : Flush_Mode;
      Output : out Byte_Array; Written : out Natural; Status : out Status_Code);
   procedure Initialize
     (E : in out State;
      Level : Zstd_Level;
      Dictionary : Byte_Array;
      Status : out Status_Code;
      Options : Zstd_Options := (others => <>));
   procedure Forget_History (E : in out State);
   function Header
     (E : State; Length : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last) return Byte_Array;
   function Encode_Block
     (E : in out State;
      Input : Byte_Array;
      Flush : Flush_Mode;
      Status : out Status_Code) return Byte_Array;
   --  Encode up to 128 KiB and include the checksum on Finish.

   procedure Independent_Block
     (E : in out State; Input : Byte_Array; Status : out Status_Code; Level : Zstd_Level;
      Dictionary, Overlap : Byte_Array; Options : Zstd_Options; Output : out Byte_Array; Written : out Natural);

   --  Append at most Block_Max bytes in total, then encode the staged block.
   procedure Append (E : in out State; Used : Natural; Input : Byte_Array);
   procedure Encode_Buffer
     (E : in out State; Size : Natural; Flush : Flush_Mode;
      Output : out Byte_Array; Written : out Natural; Status : out Status_Code);
   procedure Pump
     (E : in out State; Buffer : out Byte_Array;
      Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Length : Interfaces.Unsigned_64; Status : out Status_Code);

   procedure Encode_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Bytes : Byte_Array);
      Status : out Status_Code;
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>);
      Length : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last);

   function Encode
     (Plain : Byte_Array;
      Status : out Status_Code;
      Level : Zstd_Level := 3;
      Dictionary : Byte_Array := [1 .. 0 => 0];
      Options : Zstd_Options := (others => <>)) return Byte_Array;

private
   Block_Max : constant Natural := Zstd_Matches.Block_Max;
   type Description is record
      Data : Byte_Array (1 .. 512);
      Length : Natural := 0;
   end record;
   type Descriptions is array (1 .. 3) of Description;
   type Entropy is record
      Tables : Descriptions;
      Tree : Zstd_Huffman.Encode_Table;
      Have_Tree : Boolean := False;
   end record;

   type State is limited record
      Options : Zstd_Options;
      Independent : Boolean := False;
      Prepared_Prefix : Boolean := False;
      Cache : Entropy;
      Index : Zstd_Matches.History_Index;
      Buffer, Literal_Scratch : Heap_Bytes.Holder;
      Payload : Zstd_Output.Buffer (6 * Block_Max);
      Prefix, Skip : Natural := 0;
      ID : Interfaces.Unsigned_32 := 0;
      Level : Zstd_Level := 3;
      Hash : Zstd_XXH64.State;
      Repeats : Zstd_Dictionaries.Offsets := [1, 4, 8];
   end record;
end Zlib.Zstd_Encoder;
