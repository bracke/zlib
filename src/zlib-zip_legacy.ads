--  Support level: private internal implementation.
private package Zlib.ZIP_Legacy is
   function Pack (Plain : Byte_Array; Method : Interfaces.Unsigned_16) return Byte_Array;

   procedure Encode
     (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array);
      Method : Interfaces.Unsigned_16);

   procedure Decode
     (Read : not null access procedure (Data : out Byte_Array; Count : out Natural);
      Write : not null access procedure (Data : Byte_Array);
      Method, Flags : Interfaces.Unsigned_16; Size : Interfaces.Unsigned_64; Status : out Status_Code);

   function Expand
     (Data : Byte_Array; Method, Flags : Interfaces.Unsigned_16; Size : Natural;
      Status : out Status_Code) return Byte_Array;
end Zlib.ZIP_Legacy;
