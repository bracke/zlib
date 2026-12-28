with Interfaces;
with Zlib.Heap_Bytes;
with Zlib.Zstd_FSE;
with Zlib.Zstd_Huffman;

package Zlib.Zstd_Dictionaries is
   --  Support level: private internal implementation.

   type Offsets is array (1 .. 3) of Positive;
   type Tables is record
      Literal, Offset, Match : Zstd_FSE.Decode_Table;
      Have : Boolean := False;
   end record;

   type Description is record
      ID : Interfaces.Unsigned_32 := 0;
      Header : Natural := 0;
      Repeats : Offsets := [1, 4, 8];
      Sequences : Tables;
      Literals : Zstd_Huffman.Decode_Table;
   end record;

   procedure Retain (Dictionaries : in out Zstd_Dictionary_Set);
   procedure Release (Dictionaries : in out Zstd_Dictionary_Set);
   procedure Add
     (Dictionaries : in out Zstd_Dictionary_Set; Dictionary : Byte_Array; Status : out Status_Code;
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last);
   procedure Resolve
     (Dictionaries : Zstd_Dictionary_Set; ID : Interfaces.Unsigned_32; Encoding : Boolean;
      Info : out Description; Data : out Heap_Bytes.Byte_Array_Access);

   procedure Parse (Data : Byte_Array; Info : out Description; Status : out Status_Code);
   function Train
     (Samples : Byte_Array; Content_Size : Positive; Status : out Status_Code;
      Sample_Sizes : Zstd_Sample_Sizes := [];
      Max_Memory_Bytes : Interfaces.Unsigned_64 := Interfaces.Unsigned_64'Last;
      Segment_Size : Positive := 256) return Byte_Array;
end Zlib.Zstd_Dictionaries;
