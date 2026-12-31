with Interfaces;
package Zlib.Brotli_Decoder is
   --  Support level: private internal implementation.
   --  A decoder for complete Brotli streams (RFC 7932): all meta-block kinds,
   --  block switching, context modelling, the static dictionary and its
   --  transforms. Large-window streams are rejected.

   procedure Decode_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Natural; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code);

   procedure Decode_Wide_Stream
     (Read : not null access procedure (Bytes : out Byte_Array; Count : out Natural);
      Consumer : not null access procedure (Bytes : Byte_Array; Continue : in out Boolean);
      Max_Output_Bytes : Interfaces.Unsigned_64; Decoded_Size : out Interfaces.Unsigned_64; Status : out Status_Code);

   function Decode
     (Input            : Byte_Array;
      Max_Output_Bytes : Natural;
      Status           : out Status_Code) return Byte_Array;

end Zlib.Brotli_Decoder;
