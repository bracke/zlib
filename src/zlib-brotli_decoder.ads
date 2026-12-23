package Zlib.Brotli_Decoder is
   --  Support level: private internal implementation.
   --  A decoder for complete Brotli streams (RFC 7932): all meta-block kinds,
   --  block switching, context modelling, the static dictionary and its
   --  transforms. Large-window streams are rejected.

   function Decode
     (Input            : Byte_Array;
      Max_Output_Bytes : Natural;
      Status           : out Status_Code) return Byte_Array;

end Zlib.Brotli_Decoder;
