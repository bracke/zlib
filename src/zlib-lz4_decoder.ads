with Interfaces;
package Zlib.LZ4_Decoder is
   --  Support level: private internal implementation.

   type Hash_State is private;
   procedure Update (State : in out Hash_State; Data : Byte_Array);
   function Digest (State : Hash_State) return Interfaces.Unsigned_32;

   function XXH32
     (Data : Byte_Array;
      Seed : Interfaces.Unsigned_32 := 0) return Interfaces.Unsigned_32;

   procedure Decode_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0);

   procedure Decode_Wide_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Interfaces.Unsigned_64; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0);

   function Decode
     (Input            : Byte_Array;
      Max_Output_Bytes : Natural;
      Status           : out Status_Code;
      Preset : Byte_Array := []; Dictionary_ID : Interfaces.Unsigned_32 := 0) return Byte_Array;

private
   use type Interfaces.Unsigned_32;
   Prime_1 : constant Interfaces.Unsigned_32 := 16#9E37_79B1#;
   Prime_2 : constant Interfaces.Unsigned_32 := 16#85EB_CA77#;
   type Hash_State is record
      V1 : Interfaces.Unsigned_32 := Prime_1 + Prime_2;
      V2 : Interfaces.Unsigned_32 := Prime_2;
      V3 : Interfaces.Unsigned_32 := 0;
      V4 : Interfaces.Unsigned_32 := 0 - Prime_1;
      Tail : Byte_Array (1 .. 16);
      Used : Natural := 0;
      Total : Interfaces.Unsigned_32 := 0;
      Striped : Boolean := False;
   end record;

end Zlib.LZ4_Decoder;
