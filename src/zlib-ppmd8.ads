--  Support level: private internal implementation.
private package Zlib.PPMd8 is
   procedure Stream
     (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array);
      Encoding : Boolean; Size : Interfaces.Unsigned_64; Status : out Status_Code;
      Max_Model_Bytes : Natural := 256 * 1_048_576);
   function Compress (Plain : Byte_Array) return Byte_Array;
   function Decompress (Input : Byte_Array; Size : Natural; Status : out Status_Code) return Byte_Array;
end Zlib.PPMd8;
