package Zlib.LZ4_Decoder is
   --  Support level: private internal implementation.

   function Decode
     (Input            : Byte_Array;
      Max_Output_Bytes : Natural;
      Status           : out Status_Code) return Byte_Array;

end Zlib.LZ4_Decoder;
