--  Support level: private internal implementation.
private package Zlib.Deflate64 is
   procedure Decode
     (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array);
      Size : Interfaces.Unsigned_64; Status : out Status_Code);

   function Expand (Data : Byte_Array; Size : Natural; Status : out Status_Code) return Byte_Array;
end Zlib.Deflate64;
